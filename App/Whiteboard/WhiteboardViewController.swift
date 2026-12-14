import UIKit
import NibFormat
import NibStore
import NibEditing
import NibInk
import NibStroke
import NibInkFile

/// Unchecked box to move PencilKit values out of a detached decode task.
nonisolated private struct Sent<T>: @unchecked Sendable { let value: T }

/// The whiteboard editor: the notebook's chrome (its
/// `EditorTopBar`, options capsule and tool popovers, reused, with `+` in place of Add Page), an
/// infinite-feeling canvas with the zoom readout and minimap at the bottom left, the Boards sidebar
/// and the board's More panel.
final class WhiteboardViewController: KindEditorController, UIGestureRecognizerDelegate {
    var package: WhiteboardPackage?
    private(set) var boards: [BoardMeta] = []
    private(set) var current: BoardMeta?
    let boardView = BoardCanvasView()
    lazy var topBar = EditorTopBar(onAddPage: { [weak self] in self?.showAddMenu() },
                                   onSidebar: { [weak self] in self?.toggleSidebar() },
                                   onEditingMode: { [weak self] in self?.toggleReadOnly() })
    let options = ToolOptionsBar()
    private lazy var undoCapsule = UndoCapsule(onUndo: { [weak self] in self?.undo() },
                                               onRedo: { [weak self] in self?.redo() })
    let zoomCapsule = BoardZoomCapsule()
    /// Docks the sub-bars at the top, bottom, left or right (SubBarDock.swift).
    lazy var subBarDock = SubBarDock(host: view, area: boardView)
    private var zoomBottom: (usual: NSLayoutConstraint?, overBar: NSLayoutConstraint?) = (nil, nil)
    let sidebar = BoardsSidebar()
    private var sidebarLeading: NSLayoutConstraint!
    private(set) var isSidebarShown = false
    let spinner = UIActivityIndicatorView(style: .large)
    /// Record in the tool row.
    lazy var kindAudio = KindAudio(host: self, button: topBar.button(for: .record),
                                   notebookID: { [weak self] in await self?.package?.manifest.id },
                                   page: { [weak self] in self?.current.map { PageID($0.id) } })

    /// Search and Laser Pointer on boards (BoardSearch.swift, BoardTools.swift).
    lazy var search = BoardSearchController(board: self)
    lazy var laser = BoardLaser(board: boardView, host: view)
    /// Zoom Window, Ruler and Time Keeper (App/Accessories/BoardAccessories.swift).
    lazy var boardAccessories = BoardAccessories(board: self)

    let toolStore = ToolStateStore()
    var tools: ToolState
    weak var toolPopover: PopoverPage?

    /// The board can be written (package and tiles sound) and Read Only is off.
    private(set) var isWritable = false
    private(set) var isViewOnly = false
    /// Board ink storage (tile files): the only place this editor encodes or decodes them.
    private var inkStore = BoardInkStore()
    /// Bumped on every edit; a save clears `dirty` only if nothing changed meanwhile.
    private var editGeneration: UInt64 = 0
    private var savedGeneration: UInt64 = 0
    /// Edits of this editor, and how many of them the library preview on disk shows (`writePreview`): leaving the
    /// editor with nothing new skips rendering and writing the same preview again.
    private var previewEdits = PreviewEdits()
    private var saveTask: Task<Void, Never>?
    private var saving: Task<Void, any Error>?
    private var loadingBoard = false
    private var shownLimitWarning = false
    var thumbnails: [String: UIImage] = [:]
    private var debugPanelDone = false
    /// `PhoneCompanion.notebookReader`: the board opened in the reader once; switching boards keeps the state.
    private var readerStarted = false
    /// Nib Ink on the board (WhiteboardViewController+Ink.swift): the eraser gesture in progress, the last gesture's
    /// grid (reused by the next while the strokes are the same), and the engine tool's hover look.
    var boardErase: BoardErase?
    var boardEraseCache: StrokeErasing.Session?
    var boardHoverLook: HoverShadow.Look?
    #if DEBUG
    /// UI test hooks (`-NibTestHooks`, BoardTestHooks.swift).
    var testHooks: EditorTestHooks?
    var testSaved = false
    /// The last `board.open` and `board.save` times in ms (`bperf`).
    var testOpenMs: Double = -1
    var testSaveMs: Double = -1
    /// Strokes converted to or from the tagged PencilKit form by the last board open and the last save (`bperf`,
    /// counted in the board's own scope, `EngineInk.countsScope`; both make none).
    var testOpenPk = -1
    var testSavePk = -1
    #endif

    // Objects (BoardObjects.swift): the notebook's object tools against this board.
    lazy var doc: BoardObjectsDocument = {
        let d = BoardObjectsDocument(undoManager: ownUndo)
        d.board = self
        return d
    }()
    lazy var objects = ObjectsController(stack: boardView, hostView: view, host: .init(
        session: { [weak self] in self?.doc },
        tools: { [weak self] in self?.tools ?? ToolState() },
        selectTool: { [weak self] tool in self?.select(tool) },
        present: { [weak self] vc in self?.presentOnTop(vc) },
        showError: { [weak self] message in self?.showError(message) },
        textModeChanged: { [weak self] on in
            self?.topBar.isTextSelected = on
            self?.updateOptionsVisibility()
        },
        refresh: { [weak self] in self?.updateUndoButtons() }))

    override init(url: URL, root: StorageRoot?, tabID: String, host: EditorTabsHost) {
        var t = ToolStateStore().load()
        // iPhone: one finger pans and zooms the board; the Lasso arms a finger lasso (`toolRowTapped`).
        if PhoneLayout.isOn { t.fingerDraws = false }
        if EditorTestHooks.forceAnyInput { t.fingerDraws = true }
        // A board opens on the selection tool with no
        // sub-bar; the pen and its bar come with the Writing button. Not saved until a tool is picked.
        t.select(.lasso)
        tools = t
        super.init(url: url, root: root, tabID: tabID, host: host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var activeTabBar: DocumentTabBar { topBar.tabBar }
    override var currentPageID: PageID? { current.map { PageID($0.id) } }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        if PointerMenu.isOn { view.adoptsSystemMenus = true } // the Mac: this screen's menus are the app's own (`PointerMenu`)
        ImportedPens.shared.follow(self) // pens added by an import reach this board's tool state
        // The top bar starts dark and follows the appearance from `applyLightChrome` (a light
        // material in light mode), as do the floating capsules, sidebar and panels.
        topBar.overrideUserInterfaceStyle = .dark
        view.backgroundColor = .white
        wireTabBar(topBar.tabBar)
        reloadTabs()
        configureChrome()

        boardView.fingerDraws = tools.fingerDraws
        connectBoardInk()
        boardView.blocksTouches = { [weak self] in self?.hasPopoverUp ?? false }
        boardView.onViewportChanged = { [weak self] in self?.viewportChanged() }
        boardView.onReachedLimit = { [weak self] in self?.showLimitWarning() }
        boardView.assetRoot = url

        sidebar.isHidden = true
        sidebar.delegate = self
        SubBarClearance.register(options) // toolbar popovers open under the sub-bar
        for v in [boardView, sidebar, topBar, options, undoCapsule, zoomCapsule, spinner] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        sidebarLeading = sidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -BoardsSidebar.width)
        // iPhone (`PhoneChrome`): the board runs the window's width and down under the bottom tool row; the
        // boards list covers the window instead of pushing the board.
        let phone = PhoneLayout.isOn
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            sidebarLeading,
            sidebar.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            phone ? sidebar.widthAnchor.constraint(equalTo: view.widthAnchor)
                : sidebar.widthAnchor.constraint(equalToConstant: BoardsSidebar.width),

            boardView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            phone ? boardView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
                : boardView.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            boardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            boardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            undoCapsule.leadingAnchor.constraint(equalTo: boardView.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            undoCapsule.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),

            // The capsule's left edge 16 pt in, its bottom 25 pt above the screen's.
            zoomCapsule.leadingAnchor.constraint(equalTo: boardView.leadingAnchor, constant: 16),

            spinner.centerXAnchor.constraint(equalTo: boardView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: boardView.centerYAnchor),
        ])
        if phone {
            // The tool row docks at the bottom (over the board, under nothing else); the list stops on its top edge.
            topBar.setToolsAtBottom(true, in: view)
            sidebar.bottomAnchor.constraint(equalTo: topBar.toolRow.topAnchor).isActive = true
        } else {
            sidebar.bottomAnchor.constraint(equalTo: view.bottomAnchor).isActive = true
        }
        installSubBarDock()
        zoomCapsule.onZoomIn = { [weak self] in self?.zoomStep(1.25) }
        zoomCapsule.onZoomOut = { [weak self] in self?.zoomStep(0.8) }
        zoomCapsule.onFit = { [weak self] in self?.zoomToFit() }
        zoomCapsule.onActualSize = { [weak self] in self?.boardView.zoom(to: 1) }
        zoomCapsule.minimap.onPan = { [weak self] p in self?.minimapPan(to: p) }
        zoomCapsule.minimap.onDoubleTap = { [weak self] in self?.zoomToFit() }
        zoomCapsule.minimap.provider = self
        installObjectTools()
        objects.attach(doc)
        installBoardTools()
        boardAccessories.install()

        setInputEnabled(false)
        spinner.startAnimating()
        applyTools()
        Task { await open() }
        #if DEBUG
        installTestHooks()
        #endif
    }

    /// Keep editors: a whiteboard changed on another device while kept is rebuilt on return (it merges nothing itself).
    override var keptStampFiles: [URL] { [url] }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !isParked { becomeFirstResponder() }
        NotificationCenter.default.addObserver(self, selector: #selector(willResignActive),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        showPendingPlace()
    }

    /// The sub-bars dock like the notebook's; the zoom capsule keeps clear of a bottom bar.
    private func installSubBarDock() {
        let dock = subBarDock
        // iPhone: the sub-bars dock above the bottom tool row, as the notebook viewer's.
        dock.toolsAtBottom = topBar.toolsAtBottom
        dock.bottomAnchor = { [weak self] in
            guard let self, topBar.toolsAtBottom else { return nil }
            return topBar.toolRow.topAnchor
        }
        dock.topExtras = { [weak self] bar in
            guard let self else { return [] }
            return [bar.leadingAnchor.constraint(greaterThanOrEqualTo: undoCapsule.trailingAnchor, constant: 8)]
        }
        dock.chipSource = { [weak self] in
            guard let self else { return nil }
            return topBar.selectedItem.flatMap { topBar.button(for: $0) }
        }
        dock.onEdgeChange = { [weak self] _ in self?.placeZoomCapsule() }
        dock.add(options)
        dock.apply()
        placeZoomCapsule()
    }

    private func placeZoomCapsule() {
        NSLayoutConstraint.deactivate([zoomBottom.usual, zoomBottom.overBar].compactMap { $0 })
        // The capsule's bottom 25 pt above the screen's. iPhone: 16 pt above the bottom tool row.
        let usual = topBar.toolsAtBottom
            ? zoomCapsule.bottomAnchor.constraint(equalTo: topBar.toolRow.topAnchor, constant: -16)
            : zoomCapsule.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -25)
        let overBar = zoomCapsule.bottomAnchor.constraint(equalTo: subBarDock.bottomRow.topAnchor, constant: -8)
        zoomBottom = (usual, overBar)
        (subBarDock.edge == .bottom ? overBar : usual).isActive = true
    }

    /// The Time Keeper pill beside the sub-bar when both fit, else under it.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // iPhone: the bottom row is laid out by this view, so it asks again when the view resizes.
        if topBar.toolsAtBottom { topBar.toolRowDidLayout() }
        guard boardAccessories.isTimeKeeperShown, !topBar.toolsAtBottom else { return }
        let undoLeft = !undoCapsule.isHidden && undoCapsule.frame.midX < view.bounds.midX
        let left = undoLeft ? undoCapsule.frame.maxX + 8 : boardView.frame.minX + 12
        boardAccessories.timeKeeper.placeBeside(options: options, leftLimit: left)
    }

    @objc private func willResignActive() {
        guard !didFinish else { return }
        Task { try? await saveNow() }
    }

    override func applyLightChrome(_ light: Bool) {
        topBar.lightChrome = light
    }

    private func configureChrome() {
        // The whiteboard's `+` takes Add Page's place.
        var c = topBar.addPageButton.configuration ?? .plain()
        c.image = NibIcon.image("plus.circle", configuration: UIImage.SymbolConfiguration(pointSize: 19))
        topBar.addPageButton.configuration = c
        topBar.addPageButton.accessibilityLabel = "Add"
        topBar.addPageButton.accessibilityIdentifier = "whiteboard.add"
        topBar.addPageButton.toolTip = "Add"
        topBar.moreButton.showsMenuAsPrimaryAction = false
        topBar.moreButton.menu = nil
        topBar.moreButton.addAction(UIAction { [weak self] _ in self?.showMorePanel() }, for: .primaryActionTriggered)
        // The phone companion's reader (`PhoneCompanion.notebookReader`): Edit brings the tools and undo, Done reads.
        topBar.readerEditButton.addAction(UIAction { [weak self] _ in self?.toggleReadOnly() }, for: .primaryActionTriggered)
        // The narrow bar (as the notebook's): Search, Share and `+` may leave a 320 pt bar for rows at the top
        // of the board's More panel (`BoardPanelPages.barRows`).
        topBar.foldsPageActions = true
        topBar.shareButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            done(self?.shareMenuItems() ?? [])
        }])
        topBar.onTool = { [weak self] item in guard let self else { return }; if !options.toggleIfReselected(item, tool: tools.tool, objectToolActive: topBar.activeItem != nil || objects.mode == .text) { toolRowTapped(item) } } // reselect hides the sub-bar
        topBar.setAction({ [weak self] in self?.kindAudio.recordTapped() }, for: .record)
        if PhoneLayout.isOn {
            // iPhone: Lasso Options is a row of More Tools (a second tap on the Lasso puts the lasso away).
            topBar.onLassoOptions = { [weak self] in
                guard let self, let anchor = topBar.button(for: .lasso) else { return }
                objects.showLassoOptions(from: anchor)
            }
        }
        kindAudio.install()
        installRecordings()  // recordings list in the sidebar's second segment
        options.onChange = { [weak self] state in self?.apply(state) }
        options.onPopover = { [weak self] kind, anchor in self?.showToolPopover(kind, from: anchor) }
        // Toolbar Customization on boards, the notebook's sheet; the board's
        // tool row follows its visible tools, order and accessories. Tool Position and Undo Position
        // stay notebook-only (the board's capsules are laid out for a top row).
        topBar.onToolbarCustomization = { [weak self] in self.map(CustomizeToolbarSheet.present(from:)) }
        applyBoardChromeLayout(ChromeLayout.load())
        NotificationCenter.default.addObserver(self, selector: #selector(boardPreferencesChanged(_:)),
                                               name: EditorPreferences.didChange, object: nil)
    }

    @objc private func boardPreferencesChanged(_ note: Notification) {
        let new = (note.userInfo?[EditorPreferences.newKey] as? EditorPreferences) ?? EditorPreferences.current
        applyBoardChromeLayout(ChromeLayout(new))
    }

    private func applyBoardChromeLayout(_ stored: ChromeLayout) {
        // iPhone: the notebook viewer's one bottom row (`PhoneChrome`), whatever Settings say.
        let layout = PhoneLayout.isOn ? PhoneChrome.row(stored) : stored
        topBar.layout = layout
        options.writingTools = layout.writingTools
    }

    // MARK: Open and boards

    private func open() async {
        do {
            // iCloud mode: download, then keep every version from another device before the open (as notebooks do).
            try await CloudVersions.prepareForOpen(url, root: root)
            let pkg = try await WhiteboardPackage.open(url, root: root)
            package = pkg
            boards = await pkg.boardList
            let title = await pkg.manifest.title
            let id = await pkg.manifest.id
            doc.notebookID = id
            host?.editor(self, opened: title, notebookID: id)
            // A board's Open in New Window starts this window at that board.
            let start = initialPage ?? PageWindowHint.take(for: url)
            let first = boards.first { $0.id == start?.rawValue } ?? boards.first
            guard let first else { throw StoreError.manifestUnreadable(url.lastPathComponent) }
            sidebar.reload()
            await show(board: first)
        } catch {
            spinner.stopAnimating()
            showOpenFailure(error)
        }
    }

    private func showOpenFailure(_ error: any Error) {
        let alert = UIAlertController(title: "Whiteboard Not Opened",
                                      message: SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error))),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            guard let self else { return }
            host?.editor(self, didExit: .openFailed, page: nil)
        })
        presentOnTop(alert)
    }

    /// Saves the board on screen, then loads `meta` and shows it where it was left. PencilKit conversions in here count
    /// for the board (`EngineInk.countsScope`, stage 5f tests).
    func show(board meta: BoardMeta) async {
        await EngineInk.$countsScope.withValue(true) { await showBoard(meta) }
    }

    private func showBoard(_ meta: BoardMeta) async {
        guard let package, !loadingBoard else { return }
        loadingBoard = true
        defer { loadingBoard = false }
        if current != nil {
            if let id = current?.id {
                let edits = previewEdits.mark
                let image = renderThumbnail()
                thumbnails[id] = image
                // Leaving the first board with edits its library preview does not show yet: the closing editor
                // writes the preview only while the first board is on screen. Before the save, as a close does.
                if id == boards.first?.id { await writeFirstBoardPreview(image, edits: edits) }
            }
            do { try await saveNow() } catch { showError("The board could not be saved."); return }
            await saveViewport()
        }
        objects.endEditing()
        objects.clearSelection()
        if let old = boardView.pageID { objects.slotWillRecycle(old) }
        setInputEnabled(false)
        spinner.startAnimating()
        do {
            let start = ContinuousClock.now
            #if DEBUG
            let pk0 = EngineInk.scopedConversions.load(ordering: .relaxed)
            #endif
            // Tiles are decoded by the package's check (`BoardInkStore.validator`): a tile that does not decode is
            // `damaged`, and the board says why it is read-only.
            let content = try await package.loadBoard(meta.id, inkValidator: BoardInkStore.validator())
            let tileSize = CGFloat(content.meta.tileSize)
            // Decoded off the main thread; the tiles nearest the saved view come first.
            // Each tile is decoded once: the drawing and the store's memory of the tiles come from the same read.
            let tiles = content.ink, decoded = content.inkDecoded, seed = !content.hadConflictCopies, size = Double(tileSize)
            let joined = await Task.detached(priority: .userInitiated) {
                Sent(value: BoardInkStore.open(tiles, decoded: decoded, seed: seed, tileSize: size))
            }.value.value
            // Asked before anything reaches the screen: from here to the viewport
            // below nothing waits, so the surface's first frame is drawn at the board's own camera. With this await
            // between the strokes and the viewport, a frame could come at the content origin first, and the
            // highlighter layer once kept that picture (both highlighter strokes missing after a same-launch reopen).
            let packageReadOnly = await package.isReadOnly
            inkStore = joined.store
            current = content.meta
            boardView.setExtent(content.meta.extent)
            boardView.background = content.meta.background
            boardView.setBoardDrawing(joined.drawing)
            boardView.setItems(content.objects.sorted(by: BoardObjectsOrder.lessThan))
            boardView.pageID = PageID(content.meta.id)
            // The document and the ink layer hold the same model.
            doc.reset(ink: boardView.ink.model)
            ownUndo.removeAllActions()
            editGeneration = 0
            savedGeneration = content.hadConflictCopies ? UInt64.max : 0
            if content.hadConflictCopies { editGeneration = 1; savedGeneration = 0; previewEdits.edited() }
            #if DEBUG
            // `-NibBoardOpenLateWait` (reopen test, `bhl`): a wait where the read-only check once was,
            // between the strokes and the viewport, held long enough that a frame always comes in it.
            if ProcessInfo.processInfo.arguments.contains("-NibBoardOpenLateWait") {
                _ = await package.isReadOnly
                try? await Task.sleep(for: .milliseconds(100))
            }
            #endif
            isWritable = content.isWritable && joined.failed.isEmpty && !packageReadOnly
            view.layoutIfNeeded()
            if let vp = content.meta.viewport {
                boardView.show(origin: CGPoint(x: vp.x, y: vp.y), zoom: CGFloat(vp.zoom))
            } else if boards.count == 1, current?.viewport == nil, !boardView.contentBounds.isNull {
                zoomToFit(animated: false)
            } else {
                boardView.center(on: .zero, zoom: 1)
            }
            #if DEBUG
            testOpenMs = LibraryPerf.milliseconds(since: start)
            testOpenPk = EngineInk.scopedConversions.load(ordering: .relaxed) - pk0
            #endif
            LibraryPerf.report("board.open", ms: LibraryPerf.milliseconds(since: start),
                               detail: "tiles=\(content.ink.count) strokes=\(joined.drawing.count) objects=\(content.objects.count)")
            spinner.stopAnimating()
            // A board opens with nothing to undo or redo. The capsule kept its buttons'
            // default enabled state until the first edit (and the viewport set-up above is not an edit).
            ownUndo.removeAllActions()
            updateUndoButtons()
            // The phone companion opens a board as a reader, as a notebook (`PhoneCompanion.notebookReader`): pan,
            // zoom, search, Share and More; Edit brings the tools and undo. Not remembered: the next open reads again.
            if PhoneCompanion.notebookReader, isWritable, !readerStarted {
                readerStarted = true
                isViewOnly = true
                topBar.setReadOnly(true, animated: false)
            }
            updateReaderEdit()
            setInputEnabled(true)
            sidebar.reload()
            search.boardShown()
            host?.editor(self, isOnPage: PageID(meta.id))
            showPendingPlace()
            zoomCapsule.update(zoom: boardView.zoom)
            zoomCapsule.minimap.setNeedsContent()
            if !isWritable { showReadOnlyReason(content, failedTiles: joined.failed.count) }
            maybeShowTemplatesTip()
            #if DEBUG
            if !debugPanelDone {
                debugPanelDone = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.runDebugPanel() }
            }
            #endif
        } catch {
            spinner.stopAnimating()
            showError("This board could not be opened: \(SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error)))).")
        }
    }

    private func showReadOnlyReason(_ content: BoardContent, failedTiles: Int = 0) {
        guard !content.damaged.isEmpty || failedTiles > 0 else { return }
        showError("Part of this board could not be read, so it opens read-only. Nothing on it was changed.")
    }

    override func setInputEnabled(_ on: Bool) {
        let canEdit = on && isWritable && !isViewOnly && !isClosing
        // The laser points without writing: ink and objects stop, the tool row stays live.
        let editable = canEdit && !laser.isActive
        boardView.inkEnabled = editable
        objects.isBlocked = isClosing || didFinish
        objects.isSuspended = !editable
        doc.objectsChanged()
        topBar.isEditable = canEdit
        topBar.addPageButton.isEnabled = on && isWritable && !isViewOnly
        topBar.tabBar.isEnabled = !isClosing
        undoCapsule.isHidden = !canEdit
        updateOptionsVisibility()
    }

    // MARK: Saving

    func markEdited() {
        editGeneration &+= 1
        previewEdits.edited()
        zoomCapsule.minimap.setNeedsContent()
        search.boardEdited()
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            try? await self.saveNow()
        }
    }

    /// Writes the board's changed tiles. Serialised: a second call waits for the first.
    override func saveNow() async throws {
        try await EngineInk.$countsScope.withValue(true) { try await saveBoardNow() }
    }

    private func saveBoardNow() async throws {
        if let running = saving { try? await running.value }
        guard let package, let board = current, isWritable, editGeneration != savedGeneration else { return }
        let generation = editGeneration
        let start = ContinuousClock.now
        #if DEBUG
        let pk0 = EngineInk.scopedConversions.load(ordering: .relaxed)
        #endif
        // The committed ink, not the canvas: a dragged selection's strokes are lifted off the canvas.
        let drawing = doc.committedInk.transformed(using: CGAffineTransform(translationX: -boardView.extent, y: -boardView.extent))
        let tileSize = CGFloat(board.tileSize)
        let ink = inkStore.write(drawing, tileSize: Double(tileSize))
        let encoded = inkStore.lastEncoded
        var objects: [BoardTile: [PageItem]] = [:]
        for item in boardView.items {
            guard let f = BoardItems.frame(item) else { continue }
            objects[BoardTile(containing: Double(f.midX), Double(f.midY), tileSize: board.tileSize), default: []].append(item)
        }
        let task = Task { () throws -> Void in
            let report = try await package.saveBoard(board.id, ink: ink, objects: objects)
            #if DEBUG
            await MainActor.run {
                self.testSaveMs = LibraryPerf.milliseconds(since: start)
                self.testSavePk = EngineInk.scopedConversions.load(ordering: .relaxed) - pk0
            }
            #endif
            LibraryPerf.report("board.save", ms: LibraryPerf.milliseconds(since: start),
                               detail: "encoded=\(encoded) written=\(report.written.count) removed=\(report.removed.count) conflicts=\(report.conflicts.count)")
        }
        saving = task
        defer { saving = nil }
        do {
            try await task.value
            if editGeneration == generation { savedGeneration = generation } else { savedGeneration = min(savedGeneration, generation) }
            saveBadge.update(.hidden)
        } catch {
            saveBadge.update(SaveBadge(text: "Not saved", tone: .error, detail: SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error)))))
            throw error
        }
    }

    /// Mac: the window closed (`KindEditorController`): the board's changed tiles, written before another window can
    /// open it. A save already running is ahead of this one on the package.
    override func saveBlocking(timeout: TimeInterval) -> Bool {
        guard let package, let board = current, isWritable, editGeneration != savedGeneration else { return true }
        saveTask?.cancel()
        let generation = editGeneration
        let drawing = doc.committedInk.transformed(using: CGAffineTransform(translationX: -boardView.extent, y: -boardView.extent))
        let ink = inkStore.write(drawing, tileSize: Double(board.tileSize))
        var tiles: [BoardTile: [PageItem]] = [:]
        for item in boardView.items {
            guard let f = BoardItems.frame(item) else { continue }
            tiles[BoardTile(containing: Double(f.midX), Double(f.midY), tileSize: board.tileSize), default: []].append(item)
        }
        let objects = tiles
        let saved = SaveFlag()
        let finished = SaveFlag.wait(timeout: timeout) {
            if (try? await package.saveBoard(board.id, ink: ink, objects: objects)) != nil { saved.set() }
        }
        guard finished, saved.isSet else { return false }
        savedGeneration = generation
        return true
    }

    private func saveViewport() async {
        guard let package, var meta = current, isWritable else { return }
        let vp = boardView.viewport
        meta.viewport = BoardViewport(x: (vp.x * 10).rounded() / 10, y: (vp.y * 10).rounded() / 10,
                                      zoom: (vp.zoom * 1000).rounded() / 1000)
        guard meta.viewport != current?.viewport else { return }
        try? await package.updateMeta(meta)
        current = meta
    }

    override func writePreview() async {
        await saveViewport()
        // The library card shows the first board.
        guard let board = boards.first, current?.id == board.id else { return }
        await writeFirstBoardPreview(nil, edits: previewEdits.mark)
    }

    /// Writes the first board's library preview unless the file already shows the board (`PreviewEdits`).
    /// `image`: the board just rendered at the preview's size, or nil to render it here; `edits`: the edit count
    /// read when it was rendered.
    private func writeFirstBoardPreview(_ image: UIImage?, edits: UInt64) async {
        guard let package, let board = boards.first else { return }
        let root = await package.url
        let folder = root.appending(path: BoardPaths.folder(board.id))
        let content = [folder.appending(path: BoardPaths.inkFolder), folder.appending(path: BoardPaths.objectsFolder)]
        let thumb = root.appending(path: Page.thumbnailPath(for: PageID(board.id)))
        guard previewEdits.needsWrite(existing: thumb, content: content) else { return }
        if let png = (image ?? renderThumbnail()).pngData(), (try? await package.writeThumbnail(png, board: board.id)) != nil {
            previewEdits.wrote(edits)
        }
    }

    /// The library preview: the board's content fitted in 4:3.
    func renderThumbnail(size: CGSize = CGSize(width: 512, height: 384)) -> UIImage {
        var r = boardView.contentBounds
        if r.isNull { r = CGRect(x: -512, y: -384, width: 1024, height: 768) }
        r = r.insetBy(dx: -40, dy: -40)
        let aspect = size.width / size.height
        if r.width / r.height > aspect {
            let h = r.width / aspect
            r = CGRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h)
        } else {
            let w = r.height * aspect
            r = CGRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height)
        }
        return boardView.render(r, scale: size.width / r.width)
    }

    override func setDocumentTitle(_ title: String) async throws {
        try await package?.setTitle(title)
    }

    override var canRename: Bool { isWritable }

    override func packageDidMove(to url: URL) {
        Task { await package?.didMove(to: url) }
        boardView.assetRoot = url
    }

    override func extraTabMenuItems() -> [UIMenuElement] { [] }

    // MARK: Undo

    func undo() { EngineInk.$countsScope.withValue(true) { undoBoard() } }
    func redo() { EngineInk.$countsScope.withValue(true) { redoBoard() } }

    private func undoBoard() {
        dropEraseInProgress()
        if objects.handleUndo(redo: false) { return updateUndoButtons() }
        ownUndo.undo()
        updateUndoButtons()
    }

    private func redoBoard() {
        dropEraseInProgress()
        if objects.handleUndo(redo: true) { return updateUndoButtons() }
        ownUndo.redo()
        updateUndoButtons()
    }

    func updateUndoButtons() {
        undoCapsule.update(canUndo: ownUndo.canUndo, canRedo: ownUndo.canRedo)
        #if DEBUG
        refreshTestStatus()
        #endif
    }

    // MARK: Tools (the notebook's ToolState, popovers and options capsule)

    func toolRowTapped(_ item: EditorToolbar.Item) {
        if item == .lasso, PhoneLayout.isOn {
            // iPhone: fingers pan until the Lasso is tapped; then one finger draws a lasso, until the next tap (which
            // also puts a selection down). Lasso Options are in More Tools.
            objects.leaveTextMode()
            let armed = tools.tool == .lasso && objects.mode == .lasso && topBar.activeItem == nil && tools.fingerDraws
            if armed { objects.clearSelection() } else { select(.lasso) }
            var t = tools
            t.fingerDraws = !armed
            return apply(t)
        }
        if item == .lasso, tools.tool == .lasso, objects.mode == .lasso, topBar.activeItem == nil,
           let anchor = topBar.button(for: .lasso) {
            return objects.showLassoOptions(from: anchor)
        }
        objects.leaveTextMode()
        switch item {
        case .lasso: select(.lasso)
        case .writing:
            topBar.activeItem = nil
            var t = tools
            t.selectWriting()
            apply(t)
        case .eraser: select(.eraser)
        default: break
        }
    }

    func select(_ tool: ToolState.Tool) {
        topBar.activeItem = nil
        var t = tools
        t.select(tool)
        apply(t)
    }

    func apply(_ state: ToolState) {
        // No ink input (`InkInputMode`): a drawing tool becomes the Lasso; the saved tools stay as stored.
        let permitted = InkInputMode.policy.permitted(state.normalized())
        let toolChanged = permitted.tool != tools.tool
        tools = permitted
        toolStore.save(InkInputMode.allowsInk ? tools : InkInputMode.policy.toSave(tools, stored: toolStore.load()))
        applyTools()
        if let popover = toolPopover, popover.isShowing {
            if toolChanged { popover.dismiss(animated: false) } else { (popover as? any ToolStatePage)?.update(tools) }
        }
    }

    func applyTools() {
        topBar.phoneLassoArmed = tools.fingerDraws
        topBar.update(tool: tools.tool)
        options.update(tools)
        boardView.fingerDraws = tools.fingerDraws
        // The tool draws with Nib Ink.
        applyBoardInkTool()
        objects.toolDidChange(tools.tool)
        updateOptionsVisibility()
    }

    func updateOptionsVisibility() {
        options.isHidden = tools.tool == .lasso || objects.mode == .text || isViewOnly || !isWritable || laser.isActive
    }

    func showToolPopover(_ kind: ToolPopoverController.Kind, from anchor: UIView) {
        if PopoverToggle.closesInstead(from: anchor) {
            toolPopover = nil
            options.popoverAnchorID = nil
            return
        }
        if let open = toolPopover, open.isShowing {
            toolPopover = nil
            open.dismiss(animated: false)
            return
        }
        let page: PopoverPage
        if kind == .color {
            let colors = ToolColorPage(state: tools)
            colors.onChange = { [weak self] state in self?.apply(state) }
            page = colors
        } else {
            let popover = ToolPopoverController(kind: kind, state: tools)
            popover.onChange = { [weak self] state in self?.apply(state) }
            popover.onClearPage = { [weak self] in self?.clearBoard() }
            page = popover
        }
        options.popoverAnchorID = anchor.accessibilityIdentifier
        page.onClose = { [weak self] in self?.options.popoverAnchorID = nil }
        toolPopover = page
        presentOnTop(PopoverPage.popover(page, from: anchor, style: chromeStyle))
    }

    /// Eraser > Clear Page on a board: ink and objects go in one undo step.
    func clearBoard() {
        guard isWritable, !isViewOnly else { return }
        objects.endEditing()
        objects.clearSelection()
        doc.apply(ink: NibDrawing(), items: [], actionName: "Clear Board")
    }

    // MARK: Read Only

    func toggleReadOnly() {
        isViewOnly.toggle()
        topBar.setReadOnly(isViewOnly, animated: true)
        objects.endEditing()
        objects.clearSelection()
        setInputEnabled(true)
        updateReaderEdit()
    }

    /// The reader's Edit or Done (`PhoneCompanion.notebookReader`): "Edit" while reading, "Done" while editing.
    private func updateReaderEdit() {
        topBar.setReaderEditing(!isViewOnly, shown: PhoneCompanion.notebookReader && isWritable && current != nil)
    }

    // MARK: Zoom and minimap

    private func viewportChanged() {
        zoomCapsule.update(zoom: boardView.zoom)
        zoomCapsule.minimap.setNeedsLayout()
        objects.layoutChrome()
    }

    private func zoomStep(_ factor: CGFloat) { boardView.zoom(to: boardView.restingZoom * factor) }

    // MARK: Mac menu bar (MacMenu): the zoom capsule's commands, and Undo and Redo

    override func canRunDocumentCommand(_ command: MacMenuBar.Command) -> Bool {
        [.zoomIn, .zoomOut, .actualSize, .zoomToFit].contains(command)
            || (command == .toggleSidebar && topBar.sidebarButton.isEnabled)
    }

    override func documentMenuTitle(for command: MacMenuBar.Command) -> String? {
        command == .toggleSidebar ? (isSidebarShown ? "Hide Sidebar" : "Show Sidebar") : nil
    }

    override func runDocumentCommand(_ command: MacMenuBar.Command) {
        switch command {
        case .zoomIn: zoomStep(1.25)
        case .zoomOut: zoomStep(0.8)
        case .actualSize: boardView.zoom(to: 1)
        case .zoomToFit: zoomToFit()
        case .toggleSidebar: toggleSidebar()
        default: break
        }
    }

    @objc(undo:) func undoFromMenu(_ sender: Any?) { undo() }
    @objc(redo:) func redoFromMenu(_ sender: Any?) { redo() }

    /// Edit > Undo and Redo on the Mac (the iPad keeps what it had: nothing here answered them).
    func canUndoFromMenu(_ action: Selector) -> Bool? {
        let mac = InputStyleMode.isPointerFirst
        switch action {
        case #selector(undoFromMenu(_:)): return mac && undoCapsule.undoButton.isEnabled && !isViewOnly
        case #selector(redoFromMenu(_:)): return mac && undoCapsule.redoButton.isEnabled && !isViewOnly
        default: return nil
        }
    }

    func zoomToFit(animated: Bool = true) {
        boardView.fit(boardView.contentBounds, animated: animated)
    }

    private func minimapPan(to p: CGPoint) {
        boardView.center(on: p, zoom: boardView.zoom)
    }

    private func showLimitWarning() {
        guard !shownLimitWarning else { return }
        shownLimitWarning = true
        let alert = UIAlertController(title: "Board Limits",
                                      message: "You have reached the edge of this board. Add a new board in the sidebar for more space.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentOnTop(alert)
    }

    // MARK: Sidebar

    func toggleSidebar() { setSidebar(shown: !isSidebarShown) }

    func setSidebar(shown: Bool) {
        isSidebarShown = shown
        if !shown { search.sidebarClosed() }
        // iPhone: the list is the window's width, so it slides in from that far out.
        let hidden = PhoneLayout.isOn ? max(view.bounds.width, BoardsSidebar.width) : BoardsSidebar.width
        if shown {
            if sidebar.isHidden, PhoneLayout.isOn {
                sidebarLeading.constant = -hidden
                view.layoutIfNeeded()
                // The cover goes over the board's floating capsules (undo, zoom, a sub-bar), up to the tool row.
                view.bringSubviewToFront(sidebar)
            }
            sidebar.isHidden = false
            sidebar.reload()
        }
        topBar.sidebarButton.isSelected = shown
        sidebarLeading.constant = shown ? 0 : -hidden
        NibMotion.animate(NibMotion.sidebar, animations: { self.view.layoutIfNeeded() }) { _ in
            if !self.isSidebarShown { self.sidebar.isHidden = true }
        }
    }

    func addBoard() {
        guard let package, isWritable else { return }
        Task {
            do {
                try await saveNow()
                let meta = try await package.addBoard(after: current?.id)
                boards = await package.boardList
                await show(board: meta)
                // iPhone: the list covers the board; the new board shows at once, as a pick does.
                if PhoneLayout.isOn, isSidebarShown { setSidebar(shown: false) }
            } catch {
                showError("The board could not be added.")
            }
        }
    }

    func duplicateBoard(_ id: String) {
        guard let package, isWritable else { return }
        Task {
            do {
                if id == current?.id { try await saveNow() }
                _ = try await package.duplicateBoard(id)
                boards = await package.boardList
                sidebar.reload()
            } catch {
                showError("The board could not be duplicated.")
            }
        }
    }

    /// Board Move to...: the board list after another file changed the package.
    func reloadBoardList() async {
        if let package { boards = await package.boardList }
        sidebar.reload()
    }

    func deleteBoard(_ id: String) {
        guard let package, isWritable, boards.count > 1 else { return }
        let alert = UIAlertController(title: "Delete Board?", message: "The board is removed from this whiteboard.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            Task {
                let wasCurrent = id == self.current?.id
                if wasCurrent { try? await self.saveNow() }
                do { try await package.deleteBoard(id) } catch { self.showError("The board could not be deleted."); return }
                self.boards = await package.boardList
                if wasCurrent, let next = self.boards.first {
                    self.current = nil
                    await self.show(board: next)
                }
                self.sidebar.reload()
            }
        })
        presentOnTop(alert)
    }

    func renameBoard(_ id: String) {
        guard let package, isWritable, let meta = boards.first(where: { $0.id == id }) else { return }
        let alert = UIAlertController(title: "Rename Board", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.text = meta.title
            f.clearButtonMode = .whileEditing
            f.accessibilityIdentifier = "board.rename.field"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let ok = UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            let name = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !name.isEmpty else { return }
            Task {
                var m = await package.boards[id] ?? meta
                m.title = name
                try? await package.updateMeta(m)
                self.boards = await package.boardList
                if self.current?.id == id { self.current?.title = name }
                self.sidebar.reload()
            }
        }
        alert.addAction(ok)
        alert.preferredAction = ok
        presentOnTop(alert)
    }

    /// Background Pattern and Background Color.
    func setBackground(_ bg: BoardBackground) {
        guard let package, var meta = current, isWritable else { return }
        meta.background = bg
        current = meta
        boardView.background = bg
        zoomCapsule.minimap.setNeedsContent()
        // The preview shows the background (board.json, which `PreviewEdits` does not date: the viewport is saved there
        // on every close): the first board's preview is written with the change.
        previewEdits.edited()
        let edits = previewEdits.mark
        let first = meta.id == boards.first?.id
        Task {
            try? await package.updateMeta(meta)
            if first { await writeFirstBoardPreview(nil, edits: edits) }
            boards = await package.boardList
            sidebar.reload()
        }
    }

    // MARK: First-run tip

    /// Settings > Troubleshooting > Restore Lessons clears it.
    static let templatesTipKey = "whiteboardTemplatesTipShown"

    private func maybeShowTemplatesTip() {
        let key = Self.templatesTipKey
        guard isWritable, !UserDefaults.standard.bool(forKey: key), !EditorTestHooks.isEnabled else { return }
        UserDefaults.standard.set(true, forKey: key)
        showTemplatesTip()
    }
}

/// Objects sort by `(z, id)` (FORMAT.md section 4).
enum BoardObjectsOrder {
    static func lessThan(_ a: PageItem, _ b: PageItem) -> Bool {
        let ha = PageObjectEditing.header(of: a), hb = PageObjectEditing.header(of: b)
        return (ha?.z ?? "", ha?.id ?? "") < (hb?.z ?? "", hb?.id ?? "")
    }
}
