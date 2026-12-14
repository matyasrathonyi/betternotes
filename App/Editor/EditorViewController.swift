import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import UniformTypeIdentifiers
import NibInkFile
import NibSearch

/// The notebook editor: page stack, chrome, tool state and the notebook undo stack.
final class EditorViewController: UIViewController, PageStackDataSource, PageStackDelegate,
                                  UIColorPickerViewControllerDelegate, PagesSidebarDelegate,
                                  UIDocumentPickerDelegate {
    let notebookURL: URL
    private let root: StorageRoot?
    /// The document tab this editor shows; the window's tab list lives in the host.
    let tabID: String
    weak var host: EditorTabsHost?
    /// Where the editor goes once its session is safely closed (Home, another tab, closing the tab).
    private var pendingExit: EditorExit?
    var session: NotebookSession?
    /// Outline and bookmarks (NotebookMarks.swift); the page to show first when opened from a bookmark.
    var marks: NotebookMarks?
    var initialPage: PageID?
    /// A place to show once the notebook is open (`showPlace`, EditorViewController+OpenPlace.swift).
    var pendingPlace: OpenPlace?
    /// Tab switch: the zoom and scroll on `initialPage` the tab was left at.
    var initialSpot: DocumentTab.Spot?
    /// Where `initialPage` was when the notebook was left: the page to show when it no longer exists.
    var initialPageIndex: Int?
    /// Tab switch: the notebook already opening while the editor before this one saved (EditorTabsController).
    var prefetchedOpen: Task<OpenedNotebook, Error>?
    /// Tab switch: the same, already open: `attachPreopened` builds the pages at once.
    var preopened: OpenedNotebook?
    /// Library open (`OpenBeforeSlide`): the notebook opening off the main thread; `attachPreopened` takes it as soon
    /// as its package is open (`Prefetch.claim`), before the cover's first frame.
    var claimable: Prefetch?
    /// The session taken through `claimable`: `open`'s own wait returns the same one later and leaves it alone.
    private weak var claimedSession: NotebookSession?

    let stack = PageStackView()
    lazy var topBar = EditorTopBar(onAddPage: { [weak self] in self?.showAddPagePanel() },
                                           onSidebar: { [weak self] in self?.toggleSidebar() },
                                           onEditingMode: { [weak self] in self?.toggleEditingMode() })
    /// Read Only chosen with Editing Mode (remembered per notebook in read-only-notebooks.json).
    var isViewOnly = false
    /// The notebook is Read Only by the user's choice (More > Read Only, remembered per notebook). The phone
    /// companion's reader (`PhoneCompanion.notebookReader`) offers Edit only when it is not.
    private var isReadOnlyByChoice = false
    var isReadOnlyChoice: Bool { isReadOnlyByChoice }
    private var notebookID: String?
    /// The page last reported to the tab list (so scrolling does not rewrite it every frame).
    private var reportedPage: PageID?
    let sidebar = PagesSidebar()
    var sidebarLeading: NSLayoutConstraint!
    var isSidebarShown = false
    var pendingThumbnails = Set<PageID>()
    var thumbnailTask: Task<Void, Never>?
    /// Where Insert from PDF puts the pages: after this page index, or at the end when nil.
    var pdfInsertAnchor: Int?
    let options = ToolOptionsBar()
    /// Docks the sub-bars at the top, bottom, left or right (Tools/SubBarDock.swift).
    lazy var subBarDock = SubBarDock(host: view, area: stack)
    /// The page number's bottom: over the bottom-docked sub-bar's row, else its usual place.
    var pagePillBottom: (usual: NSLayoutConstraint?, overBar: NSLayoutConstraint?) = (nil, nil)
    /// A navy strip above the first page, page wide, behind the options capsule.
    /// Scrolls with the page.
    /// The strip turns cyan (#50D6F2) while the shapes
    /// sub-bar shows (Shapes mode or a selected shape). The shapes code has no callback, so this watches the bar.
    /// Lasso selection, text boxes and images.
    lazy var objects = ObjectsController(stack: stack, hostView: view, host: .init(
        session: { [weak self] in self?.session },
        tools: { [weak self] in self?.tools ?? ToolState() },
        selectTool: { [weak self] tool in self?.select(tool) },
        present: { [weak self] vc in self?.presentOnTop(vc) },
        showError: { [weak self] message in self?.showError(message) },
        textModeChanged: { [weak self] on in self?.textModeChanged(on) },
        refresh: { [weak self] in self?.refresh() }))
    /// Tape strips: drawing, showing, revealing and erasing them (Tools/TapeController.swift).
    lazy var tape = TapeController(stack: stack, host: .init(
        session: { [weak self] in self?.session },
        tools: { [weak self] in self?.tools ?? ToolState() },
        isReadOnly: { [weak self] in self?.isViewOnly ?? true },
        refresh: { [weak self] in self?.refresh() },
        eraseFills: { [weak self] id, ids in self?.eraseTouchedFills(id, ids) },
        joinErase: { [weak self] id, ids in self?.joinPendingEngineErase(id, tape: ids) ?? false }))
    /// Laser Pointer (Tools/LaserPointer.swift).
    lazy var laser = LaserController(stack: stack, in: view)
    /// Snap to Other Shapes: corners and line ends of the shapes snapped on each page in this window.
    var shapeAnchors: [PageID: [CGPoint]] = [:]
    lazy var undoCapsule = UndoCapsule(onUndo: { [weak self] in self?.undo() },
                                               onRedo: { [weak self] in self?.redo() })
    let pagePill = PageNumberPill()
    /// The page the pill last showed; -1 until the notebook is open.
    var pillPage = -1
    /// Tool Position: constraints for the tool row at the top (default) or the bottom.
    var dockConstraints: (top: [NSLayoutConstraint], bottom: [NSLayoutConstraint]) = ([], [])
    /// Undo and Redo Position: left (default) or right.
    var undoConstraints: (left: [NSLayoutConstraint], right: [NSLayoutConstraint]) = ([], [])
    /// What Settings says the chrome shows (Tools/ChromeLayoutApply.swift).
    var chromeLayout = ChromeLayout()
    /// In-document search (NotebookSearchController.swift): built and installed right after the editor first appears,
    /// or at its first use if that comes sooner (`search`). Its panel and find bar are hidden until used.
    private lazy var searchController = NotebookSearchController(host: .init(
        session: { [weak self] in self?.session },
        outline: { [weak self] in self?.marks?.outline ?? [] },
        packageURL: { [weak self] in self?.stack.assetRoot ?? self?.notebookURL ?? URL(fileURLWithPath: "/") },
        supportDirectory: root?.support ?? URL.applicationSupportDirectory.appending(path: "Nib", directoryHint: .isDirectory),
        showColumn: { [weak self] shown in
            self?.setSidebar(shown: shown)
            self?.topBar.sidebarButton.isSelected = false
        },
        isColumnShown: { [weak self] in self?.isSidebarShown ?? false },
        currentPage: { [weak self] in self?.stack.currentIndex ?? 0 },
        findBarShown: { [weak self] shown in
            if shown { self?.pagePill.hideNow() }
            // iPhone: the find bar takes the bottom row's place (its glass would show the tools through it).
            if PhoneLayout.isOn { self?.topBar.toolRow.isHidden = shown }
        },
        panelShown: { [weak self] shown in
            guard let self else { return }
            // Only Search is highlighted while its panel covers the column.
            topBar.sidebarButton.isSelected = !shown && isSidebarShown
        },
        searchButton: topBar.searchButton), stack: stack)
    private var isSearchInstalled = false

    /// The search controller, installed now if it was not yet.
    var search: NotebookSearchController {
        if !isSearchInstalled {
            isSearchInstalled = true
            // Where viewDidLoad used to add them: above the chrome made there, below what came after.
            searchController.install(in: view, column: sidebar, above: spinner)
            searchController.setChromeStyle(sidebar.overrideUserInterfaceStyle)
        }
        return searchController
    }

    /// The search controller if it is installed (calls that only keep it in step do not build it).
    var installedSearch: NotebookSearchController? { isSearchInstalled ? searchController : nil }

    let spinner = UIActivityIndicatorView(style: .large)
    private var debugHooks: EditorTestHooks?
    /// Last Draw and Hold or straight-line result, for the DEBUG status.
    private var lastSnap = "-"
    /// The last nib.ink export (file or folder), for the DEBUG round trip.
    var lastNibInkExport: URL?
    var lastInkRoundTrip = "-"

    let toolStore = ToolStateStore(key: EditorTestHooks.toolStateKey)
    var tools: ToolState
    /// The open tool popover (pen type, thickness, colour, eraser), kept in step with `tools`.
    weak var toolPopover: PopoverPage?
    /// The notebook's newest date for the tab menu's Last Edit, read off the main thread (`refreshTabMenuDate`).
    var tabMenuLastEdit: Date?
    /// Close was asked for: input is off until it saved, or the user chose Keep Editing.
    var isClosing = false
    /// A close failed and its alert (Try Again, Keep Editing, Discard) waits for an answer; the package is in its closing
    /// state with autosave stopped until one comes.
    private var closeFailureShown = false
    /// `onClose` ran, or the editor was torn down; nothing may close the session again.
    private(set) var didFinish = false
    /// Keep editors: left with its notebook saved and open, out of the window until its tab shows again
    /// (`KeptEditorPool`). No input, not first responder.
    private(set) var isParked = false
    /// Keep editors: the document is gone or replaced; the eviction closes without writing.
    private var evictsWithoutWrite = false
    private var undoObservers: [NSObjectProtocol] = []
    /// The scene this editor lives in, for scene notifications (another window's do not count).
    private weak var hostScene: UIScene?
    var badge = SaveBadge.hidden
    private var progressTask: Task<Void, Never>?
    private var showSaveProgress = false
    /// The closing save's "Saving" waits (`statusChanged`): the task that shows it, and whether it shows.
    private var closingTask: Task<Void, Never>?
    private var closingShown = false
    /// The appearance of the chrome below the tool rows; other slices' views can follow it.
    private(set) var chromeStyle: UIUserInterfaceStyle = .dark
    private weak var styleWindow: UIWindow?
    /// Tab switch: `open()` finished (the pages are laid out at the tab's page), or failed (`isOpening`).
    private(set) var openSettled = false

    init(notebookURL: URL, root: StorageRoot?, tabID: String, host: EditorTabsHost) {
        self.notebookURL = notebookURL
        self.root = root
        self.tabID = tabID
        self.host = host
        let store = ToolStateStore(key: EditorTestHooks.toolStateKey)
        var t = store.load()
        #if !targetEnvironment(macCatalyst)
        // A first launch follows the system's Settings > Apple Pencil > Only Draw with Apple Pencil:
        // with it on, fingers scroll and a resting palm cannot draw (iPadOS handles palms; Nib has no
        // palm filter of its own). Pencil Only in the More panel changes it afterwards.
        if UserDefaults.standard.data(forKey: store.key) == nil {
            t.fingerDraws = !UIPencilInteraction.prefersPencilOnlyDrawing
        }
        #endif
        // iPhone: one finger scrolls and zooms the pages (one hand); the Lasso arms a finger lasso (`toolRowTapped`).
        if PhoneLayout.isOn { t.fingerDraws = false }
        if EditorTestHooks.forceAnyInput { t.fingerDraws = true }
        if EditorTestHooks.forcePencilOnly { t.fingerDraws = false }
        // `-NibStartPenType` (test libraries only): start on that pen.
        if let pen = EditorTestHooks.startPenType { t.select(.pen); t.penType = pen }
        // No ink input (Mac, iPhone, `-NibNoInkInput YES`): the Lasso instead of a drawing tool.
        self.tools = InkInputMode.policy.permitted(t)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var undoManager: UndoManager? { session?.undoManager }
    override var canBecomeFirstResponder: Bool { true }

    @objc private func keyboardWindowBecameKey(_ note: Notification) {
        guard !isParked else { return }
        EditorKeyboardHome.windowBecameKey(note, editor: self)
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        InkMetalWarmup.start() // an editor before the library (a restored tab): its pipelines start building now
        super.viewDidLoad()
        if PointerMenu.isOn { view.adoptsSystemMenus = true } // the Mac: this screen's menus are the app's own (`PointerMenu`)
        if InputStyleMode.isPointerFirst {
            // The Mac: back in this window with nothing focused, the editor takes the keyboard again (`EditorKeyboardHome`).
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardWindowBecameKey(_:)),
                                                   name: UIWindow.didBecomeKeyNotification, object: nil)
        }
        LiveObjects.add("editors", self)
        ImportedPens.shared.follow(self) // Pens added by an import reach this editor's tool state
        OpenTiming.begin()
        FieldPerf.editorLoaded(self)
        TabSwitchClock.mark("load")
        // Held dark for the views of other slices that are not ready for light mode yet; the
        // chrome this file owns follows the window's appearance (`applyChromeStyle`). The top bar
        // starts dark and takes the window's style as it joins it (`EditorTopBar.lightChrome`).
        overrideUserInterfaceStyle = .dark
        topBar.overrideUserInterfaceStyle = .dark

        stack.dataSource = self
        stack.delegate = self
        stack.onCanvasHold = { [weak self] canvas in self?.snapDuringHold(canvas) }
        connectInkEngine()
        stack.topInset = 61
        if PhoneLayout.isOn {
            stack.sideMargin = CGFloat(PhoneChrome.pageSideMargin)
            stack.fitsWidth = true
        }
        topBar.tabBar.onHome = { [weak self] in self?.requestExit(.home) }
        topBar.tabBar.onSelect = { [weak self] id in self?.requestExit(.switchTo(id)) }
        topBar.tabBar.onPress = { [weak self] id in
            guard let self, !isClosing, !didFinish, id != tabID, session != nil else { return }
            host?.editorMayLeave(self, to: id)
        }
        topBar.tabBar.onPressEnded = { [weak self] id in
            guard let self, !isClosing, !didFinish else { return }
            host?.editorStays(self, from: id)
        }
        topBar.tabBar.onClose = { [weak self] id in
            guard let self, !tabRowBusy else { return }
            if id == tabID { requestExit(.closeTab) } else { host?.editorCloseTab(id) }
        }
        topBar.tabBar.menuProvider = { [weak self] in self.map { $0.tabRowBusy ? [] : $0.tabMenuItems() } ?? [] }
        topBar.tabBar.onMenu = { [weak self] anchor in
            guard let self, !tabRowBusy else { return }
            showTabMenu(from: anchor)
        }
        topBar.tabBar.onTearOff = { [weak self] id in
            guard let self, !tabRowBusy else { return }
            if id == tabID { requestExit(.newWindow) } else { host?.editorMoveTabToNewWindow(id) }
        }
        topBar.tabBar.onMove = { [weak self] from, to in
            guard self?.tabRowBusy == false else { return }
            self?.host?.editorMoveTab(from: from, to: to)
            // The rebuilt tab row dropped the view that held focus; without this no key reaches the editor.
            self?.becomeFirstResponder()
        }
        reloadTabs()
        topBar.onTool = { [weak self] item in self?.toolButtonTapped(item) }
        topBar.readerEditButton.addAction(UIAction { [weak self] _ in self?.readerEditTapped() }, for: .primaryActionTriggered)
        topBar.setAction({ [weak self] in
            // The laser hands over to Text (straight from one to the other).
            self?.topBar.activeItem = nil
            self?.objects.toggleTextMode()
        }, for: .text)
        topBar.setAction({ [weak self] in self?.laserTapped() }, for: .laser)
        if PhoneLayout.isOn {
            topBar.onLassoOptions = { [weak self] in
                guard let self, let anchor = topBar.button(for: .lasso) else { return }
                objects.showLassoOptions(from: anchor)
            }
        }
        topBar.onActiveItemChange = { [weak self] item in self?.activeItemChanged(item) }
        topBar.onToolbarCustomization = { [weak self] in self.map(CustomizeToolbarSheet.present(from:)) }
        options.onChange = { [weak self] state in self?.apply(state) }
        options.onPopover = { [weak self] kind, anchor in self?.showToolPopover(kind, from: anchor) }
        options.onPopoverPress = { [weak self] in if let self { MenuWarmup.pressed(self) } }
        stack.blocksTouches = { [weak self] in self?.hasPopoverUp ?? false }
        // Toolbar popovers open under the live sub-bar, never through it.
        for bar in [options, objects.textSubBar, objects.shapeSubBar, objects.stickySubBar] as [UIView] { SubBarClearance.register(bar) }

        sidebar.delegate = self
        sidebar.isHidden = true
        for v in [stack, sidebar, topBar, options, undoCapsule, pagePill, spinner] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        sidebarLeading = sidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -PagesSidebar.width)
        installGestures()
        _ = tape
        _ = laser
        topBar.searchButton.addAction(UIAction { [weak self] _ in self?.search.toggle() }, for: .primaryActionTriggered)
        dockConstraints = (
            top: [stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                  sidebar.bottomAnchor.constraint(equalTo: view.bottomAnchor)],
            bottom: [stack.bottomAnchor.constraint(equalTo: topBar.toolRow.topAnchor),
                     sidebar.bottomAnchor.constraint(equalTo: topBar.toolRow.topAnchor)])
        undoConstraints = (
            left: [undoCapsule.leadingAnchor.constraint(equalTo: stack.safeAreaLayoutGuide.leadingAnchor, constant: 8)],
            right: [undoCapsule.trailingAnchor.constraint(equalTo: stack.safeAreaLayoutGuide.trailingAnchor, constant: -8)])
        NSLayoutConstraint.activate(dockConstraints.top + undoConstraints.left)
        installSubBarDock()
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            sidebarLeading,
            sidebar.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            // iPhone: the pages list covers the window's width, over the pages (`applySidebarLayout`).
            PhoneLayout.isOn ? sidebar.widthAnchor.constraint(equalTo: view.widthAnchor)
                : sidebar.widthAnchor.constraint(equalToConstant: PagesSidebar.width),

            // The sidebar pushes the pages to the right instead of covering them.
            stack.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            undoCapsule.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 8),

            pagePill.leadingAnchor.constraint(equalTo: stack.safeAreaLayoutGuide.leadingAnchor, constant: 16),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        topBar.addPageButton.isEnabled = false
        topBar.sidebarButton.isEnabled = false
        // Long press (or a secondary click) on Add Page: where and with which template.
        topBar.addPageButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            done(self?.addPageMenus(anchor: nil) ?? [])
        }])
        topBar.shareButton.isEnabled = false
        // Built when opened, so the DEBUG round trip item appears after the first Nib Ink export.
        topBar.shareButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            done(self?.shareMenuItems() ?? [])
        }])
        undoCapsule.update(canUndo: false, canRedo: false)
        pagePill.isHidden = true
        applyTools()
        spinner.startAnimating()

        if EditorTestHooks.isEnabled {
            #if DEBUG
            EditorTestHooks.laserSample = { [weak self] mode, pts in self?.laser.showSample(mode, points: pts) }
            EditorTestHooks.squeezeHover = { [weak self] id in
                guard let self else { return }
                // `reverse:<ms>`: a squeeze, and another `ms` later (a close while the open still runs).
                if id.hasPrefix("reverse:") {
                    let ms = Double(id.dropFirst(8)) ?? 60
                    let p = EditorTestHooks.squeezePoint ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY + 40)
                    toggleSqueezePalette(at: p, azimuth: EditorTestHooks.squeezeAzimuth)
                    DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) { [weak self] in
                        self?.toggleSqueezePalette(at: p, azimuth: EditorTestHooks.squeezeAzimuth)
                    }
                    return
                }
                if SqueezePalette.debugStatic(id), squeezePalette == nil { return }
                squeezePalette?.debugHover(id)
            }
            #endif
            debugHooks = EditorTestHooks(in: view, onInject: { [weak self] in self?.injectStroke() },
                                         onRefresh: { [weak self] in self?.refresh() },
                                         onSqueeze: { [weak self] in
                                             guard let self else { return }
                                             toggleSqueezePalette(at: EditorTestHooks.squeezePoint
                                                 ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY + 40),
                                                 azimuth: EditorTestHooks.squeezeAzimuth)
                                         },
                                         onPinch: { [weak self] factor, velocity in
                                             #if DEBUG
                                             self?.stack.debugPinch(to: factor, velocity: velocity)
                                             #endif
                                         })
            #if DEBUG
            debugHooks?.onCommand = { [weak self] text in self?.debugCommand(text) ?? "no editor" }
            #endif
        }

        topBar.saveBadge.onTap = { [weak self] badge, notice in
            // The tab row takes taps while the notebook saves on its way out; the badge's actions wait.
            guard let self, !tabRowBusy else { return }
            showSaveDetails(badge, notice: notice)
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneDidEnterBackground(_:)),
                           name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillEnterForeground(_:)),
                           name: UIScene.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidDisconnect(_:)),
                           name: UIScene.didDisconnectNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillTerminate),
                           name: UIApplication.willTerminateNotification, object: nil)
        installPageFeatures()
        installObjectsHooks() // Hooks: object tools (EditorViewController+Selection.swift)
        installAccessories() // Hooks: accessories and presentation (App/Accessories)
        installAudio() // Hooks: audio recording and playback (App/Audio)
        center.addObserver(self, selector: #selector(preferencesChanged(_:)),
                           name: ChromeLayout.didChange, object: nil)
        applyChromeLayout(ChromeLayout.load())
        if preopened == nil { Task { await open() } }
        OpenTiming.mark("viewDidLoad")
        TabSwitchClock.mark("loaded")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let duration = transitionCoordinator?.transitionDuration {
            OpenTiming.mark("willAppear (transition \(Int(duration * 1000)) ms)")
        }
    }

    /// Tab switch: the chrome takes the window's style before its first frame. Set only in
    /// `viewDidAppear`, the undo capsule and the pen bar showed two frames dark in light mode (and the
    /// page surround dark) on every tab switch.
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        TabSwitchClock.mark("appearing")
        if view.window != nil { applyChromeStyle() }
        // Opened from the library: the notebook opened while the cover was made; its pages are placed now, sized for
        // the window, before the cover's first frame.
        attachPreopened()
        TabSwitchClock.mark("styled")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        OpenTiming.mark("didAppear")
        if let scene = view.window?.windowScene { hostScene = scene }
        if let window = view.window, styleWindow !== window {
            styleWindow = window
            window.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: UIWindow, _) in
                self?.applyChromeStyle()
            }
        }
        applyChromeStyle()
        // Keep editors: a hidden kept editor gets the container's appearance calls too; it stays inert.
        guard !isParked else { return }
        showPendingPlace()
        applyScreenLock()
        becomeFirstResponder()
        // Menus open with their content ready: what they show is prepared at idle (MenuWarmup).
        MenuWarmup.schedule(self)
        // Faster open: search is not built before the first frame; it is built now, before any tap can reach it.
        // While the library slide runs (the editor appears at its start now), only once it lands: no tap reaches it
        // before, and its build (about 36 ms of main thread on the loaded simulator) stays out of the slide's frames.
        // A tab switch holding the old page: only after its cut is on screen (`TabSwitchMotion.afterCut`).
        LibrarySlide.afterLanding { [weak self] in TabSwitchMotion.afterCut { _ = self?.search } }
        installTips() // onboarding L3: this editor presents tips (EditorViewController+Tips.swift)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        tipsEditorDisappeared()
    }

    /// A notebook opened and read ahead of its editor (faster tab switch): what `attach` needs, without waiting.
    struct OpenedNotebook {
        let session: NotebookSession
        let manifest: Manifest
        let url: URL
    }

    static func openAhead(url: URL, root: StorageRoot?) async throws -> OpenedNotebook {
        #if DEBUG
        // `-NibSlowOpenMs <ms>`: opens through this path (iCloud storage, `-NibOpenBeforeSlideOld YES`, tab switches; not
        // the local library's open off the main thread) take that much longer, as an iCloud open that downloads or
        // resolves versions first. For checks of the library slide's hold (`LibrarySlide.holdsForPages`).
        if let ms = UserDefaults.standard.string(forKey: "NibSlowOpenMs").flatMap(Double.init), ms > 0 {
            try? await Task.sleep(for: .milliseconds(ms))
        }
        #endif
        // Keep editors: one writer per notebook (`OpenPackages`). Clean kept editors of it in other windows go (their
        // closes are waited for); one with unsaved work, an orphan or a library job's package refuses this open
        // instead of a second session (`NotebookHeldOpen`), and the open itself is exclusive.
        if KeepEditors.isOn {
            let title = url.deletingPathExtension().lastPathComponent
            if !KeptEditorPool.releaseEverywhere(file: url).isEmpty { throw NotebookHeldOpen(title: title, reason: .unsaved) }
            // An open of it backed out of just now (a library tap, an editor torn down while opening), a library job
            // reading it, or a session closing it (a kept editor let go just now, `ClosingPackages`) ends within
            // moments: waited for, up to 3 s. Held packages that are not closing (an orphan, another window's editor)
            // do not end by themselves: refused at once.
            let until = ContinuousClock.now + .seconds(3)
            var left = OpenPackages.shared.entries(inside: url)
            while !left.isEmpty, ContinuousClock.now < until,
                  ClosingPackages.shared.isClosing(url) || !left.contains(where: { $0.wasHeld || !$0.holders.isEmpty }) {
                _ = await ClosingPackages.shared.waitUntilClosed(url)
                try? await Task.sleep(for: .milliseconds(50))
                left = OpenPackages.shared.entries(inside: url)
            }
            if !left.isEmpty { throw NotebookHeldOpen(title: title, reason: left.contains(where: \.isOrphan) ? .orphan : .busy) }
        }
        let s = try await NotebookSession.open(url: url, root: root, exclusive: KeepEditors.isOn)
        return OpenedNotebook(session: s, manifest: await s.package.manifest, url: await s.package.url)
    }

    func open() async {
        TabSwitchClock.mark("open")
        do {
            let opened: OpenedNotebook
            if let prefetchedOpen {
                self.prefetchedOpen = nil
                opened = try await prefetchedOpen.value
            } else {
                opened = try await Self.openAhead(url: notebookURL, root: root)
            }
            claimable = nil
            // Already taken before the first frame (`attachPreopened`): attached, and closed by this editor's close.
            if let claimed = claimedSession, claimed === opened.session { return }
            guard !didFinish else {
                // Torn down while opening: nobody will use this session.
                _ = await opened.session.close()
                return
            }
            // Opened ahead (library tap) and ready before the cover put the editor in its window: the pages are laid
            // out once the view has its size (`viewIsAppearing`).
            guard viewIfLoaded?.window != nil else {
                preopened = opened
                return
            }
            attach(opened)
        } catch {
            openFailed(error)
        }
    }

    /// Faster tab switch: the notebook was opened while the last one saved; the pages are built in the same pass as
    /// the editor (no wait for a first frame of an empty editor). Waits until the view is in the window.
    func attachPreopened() {
        // Not for the first page views of a launch (hundreds of ms, `PageSlotView.wasBuilt`): they stay out of the
        // cover's first frame, as before.
        if preopened == nil, !didFinish, session == nil, viewIfLoaded?.window != nil, PageSlotView.wasBuilt,
           let p = claimable {
            if let o = p.claim(waits: true) {
                claimable = nil
                claimedSession = o.session
                preopened = o
                // Field log (open, create): taken before the cover's first frame.
                FieldPerf.mark("claimed")
            } else {
                // Still opening after the wait: the pages come when it is open (`open`), after the first frame.
                FieldPerf.mark("claimMissed")
            }
        }
        guard let opened = preopened, viewIfLoaded?.window != nil else { return }
        preopened = nil
        attach(opened)
    }

    private func attach(_ opened: OpenedNotebook) {
        let s = opened.session
        OpenTiming.mark("session")
        TabSwitchClock.mark("session")
        session = s
        objects.attach(s)
        s.onPagesChanged = { [weak self] in
            guard let self else { return }
            // Live slots follow their page ids (PageStackView), so a page list change never
            // leaves a canvas over another page.
            stack.reloadLayout()
            sidebar.reload()
            tape.pageChanged(nil)
            objects.pagesDidChange()
            installedSearch?.pagesChanged()
            pageFeatures.pageGrid?.reload()
            refresh()
        }
        // Weak session too: the session owns this closure, so a strong `s` kept every session (with its pages' drawings
        // and package) alive after its editor left (a tab memory leak).
        s.onPageChanged = { [weak self, weak s] index, reveal in
            guard let self, let s else { return }
            if reveal { stack.reveal(page: index) }
            stack.reloadPage(index)
            tape.pageChanged(s.pages.indices.contains(index) ? s.pages[index].id : nil)
            sidebar.reloadPage(index)
            pageFeatures.pageGrid?.reloadPage(index)
            objects.pagesDidChange()
            installedSearch?.pageLoaded(index)
            refresh()
        }
        s.isPageBusy = { [weak self] id in self?.takesInput(on: id) ?? false }
        s.onError = { [weak self] message in self?.showError(message) }
        s.onStatus = { [weak self] status in self?.statusChanged(status) }
        s.onReadOnlyChanged = { [weak self] in self?.readOnlyChanged() }
        s.onNotice = { [weak self] message in
            self?.topBar.saveBadge.show(notice: "Kept both versions", detail: message)
        }
        if let status = s.status { statusChanged(status) }
        let manifest = opened.manifest
        notebookID = manifest.id
        host?.editor(self, opened: s.title, notebookID: manifest.id)
        if let url = readOnlyListURL, ReadOnlyNotebooks.load(from: url).contains(manifest.id) {
            isReadOnlyByChoice = true
            setViewOnly(true, remember: false)
        } else if PhoneCompanion.notebookReader {
            // The phone companion: a notebook opens to read; Edit brings the tools. Not remembered.
            setViewOnly(true, remember: false)
        }
        updateReaderEdit()
        updateInputState()
        topBar.sidebarButton.isEnabled = true
        topBar.searchButton.isEnabled = true
        topBar.shareButton.isEnabled = true
        stack.assetRoot = opened.url
        showReaderColumnAtOpen()
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange,
                     .NSUndoManagerDidRedoChange] {
            undoObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: s.undoManager, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                })
        }
        spinner.stopAnimating()
        pagePill.isHidden = false
        // The page it opens on, so the first layout loads only that page and its neighbours.
        let start: Int? = initialPage.flatMap { s.index(of: $0) }
            ?? (initialPage != nil ? initialPageIndex.map { min($0, s.pages.count - 1) } : nil)
        stack.firstPage = start
        stack.reloadLayout()
        stack.updateVisible()
        tape.sync()
        let m = NotebookMarks(session: s, manifest: manifest)
        m.host = self
        m.onShowPage = { [weak self] i in self?.sidebarSelect(page: i) }
        m.onChange = { [weak self] in self?.sidebar.marksChanged(); self?.refresh() }
        marks = m
        sidebar.marks = m
        if let i = start, i >= 0 {
            show(page: i)
            // Back at the zoom and scroll it was left at (tab switch, library open), before the first frame shows it.
            // A page that is gone falls back to the page now at its index, at the fitted zoom.
            if let spot = initialSpot, initialPage.flatMap({ s.index(of: $0) }) == i {
                stack.restore(zoom: CGFloat(spot.zoom), x: CGFloat(spot.x), y: CGFloat(spot.y), page: i)
            }
        }
        refresh()
        openSettled = true
        showPendingPlace()
        // The library slide held at its first frame for these pages runs now, with them in its first moving frame.
        LibrarySlide.pagesAttached(self)
        StorageSession.current?.store?.editorSettled()
        TabSwitchClock.mark("pages")
        OpenTiming.mark("pagesBuilt")
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { OpenTiming.mark("pagesCommitted") } }
        becomeFirstResponder()
        if let factor = EditorTestHooks.startZoom {
            view.layoutIfNeeded()
            stack.zoom(factor: factor)
            refresh()
        }
        // Read-only at open shows in the save badge (tap for why and, after a recovery, Keep
        // Recovered Version) instead of an alert.
    }

    private func openFailed(_ error: Error) {
        openSettled = true
        spinner.stopAnimating()
        let message: String
        let held = error as? NotebookHeldOpen
        if case StoreError.notDownloaded? = error as? StoreError {
            message = "This notebook has not downloaded from iCloud yet. Check that this device is online, then try again."
        } else {
            message = error.localizedDescription
        }
        let alert = UIAlertController(title: "Cannot Open Notebook", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: held?.reason == .orphan ? "Cancel" : "OK", style: .default) { [weak self] _ in
            self?.pendingExit = .openFailed
            self?.finish()
        })
        // Keep editors: the way out of an orphan (its session went, its save keeps failing): the user stops that save
        // (its unsaved ink stays in Recovered, `discardAndClose`), and the open runs again.
        if held?.reason == .orphan {
            alert.addAction(UIAlertAction(title: "Stop Saving and Open", style: .destructive) { [weak self] _ in
                guard let self else { return }
                Task {
                    guard await KeptEditorPool.stopOrphans(inside: self.notebookURL).isEmpty else {
                        // Its copy could not be written: nothing was stopped (the user is told), and this open ends.
                        self.pendingExit = .openFailed
                        return self.finish()
                    }
                    self.openSettled = false
                    self.spinner.startAnimating()
                    await self.open()
                }
            })
        }
        present(alert, animated: true)
    }

    /// Whether a scene notification is about this editor's window.
    private func isOwnScene(_ note: Notification) -> Bool {
        guard let scene = note.object as? UIScene else { return false }
        return scene === (hostScene ?? view.window?.windowScene)
    }

    @objc private func sceneDidEnterBackground(_ note: Notification) {
        guard isOwnScene(note), let session, !session.isClosed else { return }
        // Engine ink first: a text edit committed by endEditing reloads the slot from the model,
        // which would drop a pending engine erase (ink re-check N1).
        flushPendingEngineCommit()
        objects.endEditing()
        let task = UIApplication.shared.beginBackgroundTask(withName: "Save notebook")
        Task {
            await session.flush()
            // No presenter while in the background, after the last flush.
            await session.setPresenterRegistered(false)
            self.trimPaperCaches(pdf: false) // off-screen image paper decodes go
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    @objc private func sceneWillEnterForeground(_ note: Notification) {
        guard isOwnScene(note), let session, !session.isClosed else { return }
        Task { await session.setPresenterRegistered(true) }
    }

    /// Mac Catalyst: closing the window disconnects the scene, often without a background
    /// transition first. Save now, blocking briefly, then close the session.
    @objc private func sceneDidDisconnect(_ note: Notification) {
        guard isOwnScene(note), let session, !session.isClosed else { return }
        flushPendingEngineCommit() // before the blocking save, so it includes the last engine change
        objects.endEditing()
        session.flushBlocking(timeout: 2)
        teardown()
    }

    /// Cmd-Q on Mac Catalyst (or the system ending the app): an async task cannot outlive this
    /// call, so the final save blocks for at most 2 s.
    @objc private func appWillTerminate() {
        guard let session, !session.isClosed else { return }
        flushPendingEngineCommit() // a lift or erase from the last moments reaches the final save
        objects.endEditing()
        session.flushBlocking(timeout: 2)
    }

    // MARK: Close

    /// Leaves this notebook: Home, another tab, or closing its tab. Always through the safe close:
    /// the session saves first, and on a failure the editor stays with the Not Saved sheet.
    func requestExit(_ exit: EditorExit) {
        // Faster tab switch: a tab (or Home) tapped while the notebook saves on its way to another tab is where it
        // goes now; it used to be ignored. Tapping this notebook's own tab again reopens it after the save.
        if isClosing, !didFinish, let pending = pendingExit, pending.canRetarget, exit.canRetarget, !TabSwitchProbe.oldLogic {
            guard exit != pending else { return }
            pendingExit = exit
            if case .switchTo(let id) = exit, id != tabID { host?.editorWillLeave(self, to: id) } else { host?.editorWillLeave(self, to: nil) }
            return
        }
        guard !isClosing, !didFinish, !isParked else { return }
        if case .switchTo(let id) = exit, id == tabID { return }
        TabSwitchClock.tapped(exit)
        pendingExit = exit
        if case .switchTo(let id) = exit { host?.editorWillLeave(self, to: id) }
        // Engine ink waiting to be saved lands first: blocking ink, and a text edit committed by
        // endEditing, both reload the pages from the model and would drop a pending engine erase
        // (review re-checks M2 and N1).
        flushPendingEngineCommit()
        objects.endEditing()
        guard session != nil else { return finish() }
        isClosing = true
        updateInputState()
        runClose()
    }

    /// Saves and closes. Never dismisses while work is unsaved: a failure keeps the
    /// editor open with Retry, Keep Editing and Discard.
    private func runClose() {
        closeFailureShown = false
        flushPendingEngineCommit()
        guard let session else { return finish() }
        // A close of this notebook from now (`ClosingPackages`), also while the task below has not reached `close()` yet.
        let tickets = session.beginClosing()
        Task {
            defer { session.endClosing(tickets) }
            // Input was just turned off; let a cancelled stroke's last change reach the session.
            await Task.yield()
            if let wait = EditorTestHooks.slowClose { try? await Task.sleep(for: .seconds(wait)) }
            // Keep editors: the same writes as the close below, at the same moment, and the notebook stays open. Anything
            // left unsaved, a teardown meanwhile, or a host that no longer keeps it: the close below, as before.
            if let exit = pendingExit, host?.keepsEditor(self, on: exit) == true, await session.saveForKeep(),
               !didFinish, let now = pendingExit, host?.keepsEditor(self, on: now) == true {
                return park()
            }
            switch await session.close() {
            case .closed:
                finish()
            case .failed(let report):
                if didFinish {
                    // Torn down meanwhile (nobody can answer): keep saving in the background. The
                    // unsaved ink is in Recovered already; the package keeps itself alive while dirty.
                    await session.cancelClose()
                } else {
                    closeFailureShown = true
                    showCloseFailure(report)
                }
            }
        }
    }

    private func showCloseFailure(_ report: CloseReport) {
        let n = report.unsavedPages.count
        var message = n == 0 ? "Page changes could not be saved" : (n == 1 ? "1 page could not be saved" : "\(n) pages could not be saved")
        if let error = report.lastError { message += ": \(SaveBadge.describe(error))" }
        message += "."
        if !report.salvaged.isEmpty { message += " A copy of the unsaved ink was kept on this device." }
        let alert = UIAlertController(title: "Notebook Not Saved", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in self?.runClose() })
        alert.addAction(UIAlertAction(title: "Keep Editing", style: .cancel) { [weak self] _ in self?.keepEditing() })
        alert.addAction(UIAlertAction(title: "Discard Changes", style: .destructive) { [weak self] _ in
            self?.confirmDiscard(report)
        })
        presentOnTop(alert)
    }

    private func confirmDiscard(_ report: CloseReport) {
        let alert = UIAlertController(
            title: "Discard Unsaved Changes?",
            message: "Your latest changes will not be saved in this notebook. A copy of the unsaved ink stays on this device.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.showCloseFailure(report)
        })
        alert.addAction(UIAlertAction(title: "Discard", style: .destructive) { [weak self] _ in
            guard let self, let session else { return }
            closeFailureShown = false
            Task {
                _ = await session.discardAndClose()
                self.finish()
            }
        })
        presentOnTop(alert)
    }

    private func keepEditing() {
        guard let session else { return }
        closeFailureShown = false
        Task {
            await session.cancelClose()
            isClosing = false
            pendingExit = nil
            host?.editorWillLeave(self, to: nil)
            updateInputState()
            // A tab tap showed the other tab active at once; staying here shows this one again.
            reloadTabs()
        }
    }

    /// The only place that leaves the editor: the host shows the next tab or Home.
    private func finish() {
        guard !didFinish else { return }
        keepTabPictures(for: pendingExit ?? .home)
        didFinish = true
        closeUnattached()
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        // Toward the library: its tile is updated before the slide down starts (`LibraryStore.noteClosed`).
        switch pendingExit ?? .home {
        case .home, .closeTab:
            if let listing = session?.closedListing { (host as? EditorTabsController)?.store.noteClosed(listing) }
        case .switchTo, .newWindow, .openFailed, .replace, .switchKind:
            break
        }
        host?.editor(self, didExit: pendingExit ?? .home, page: currentPageID)
    }

    /// Keep editors: saved on the way out and kept open (`saveForKeep`). Input stays off until `unpark`; the host takes
    /// the editor out of the window.
    private func park() {
        guard !didFinish else { return }
        let exit = pendingExit ?? .home
        isClosing = false
        isParked = true
        pendingExit = nil
        updateInputState()
        if isFirstResponder { resignFirstResponder() }
        // Hidden: no tip is shown or anchored on it (a hidden view gets no viewDidDisappear).
        tipsEditorDisappeared()
        #if DEBUG
        if (undoManager?.groupingLevel ?? 0) > 0 { NSLog("[NibKeep] parked with an open undo group") }
        #endif
        if case .home = exit, let listing = session?.closedListing {
            (host as? EditorTabsController)?.store.noteClosed(listing)
        }
        host?.editor(self, didExit: exit, page: currentPageID)
    }

    /// Keep editors: its tab shows again (no appearance calls: its view was hidden in the window). What
    /// `viewDidAppear` does for a shown editor runs here.
    func unpark() {
        guard isParked, !didFinish else { return }
        isParked = false
        updateInputState()
        reloadTabs()
        guard view.window != nil else { return }
        applyChromeStyle()
        applyScreenLock()
        becomeFirstResponder()
        MenuWarmup.schedule(self)
        installTips()
        showPendingPlace()
    }

    var canStayKept: Bool {
        guard isParked, !isClosing, !didFinish, let session, !session.isClosed else { return false }
        if case .packageMissing? = session.status?.state { return false }
        return FileManager.default.fileExists(atPath: keptFile.path)
    }

    /// Where the package is now (its save status follows moves), else where it was opened.
    var keptFile: URL { session?.status?.url ?? notebookURL }
    var keptStamp: Date? { nil }
    var keptStampFiles: [URL] { [] }

    /// Keep editors: hidden in the window, its ink surfaces act as out of the window (no commit link, no prewarm),
    /// also ones built while hidden (a remote change rebuilding a page).
    func setKeptHidden(_ hidden: Bool) {
        InkSurfaceView.setKeptHidden(root: view, hidden)
    }

    /// Keep editors: the kept editor goes for good. `itemGone`: its package is no longer at its file, so nothing is
    /// written into it (unsaved ink, if a merge left any, goes to Recovered as on Discard); otherwise the teardown's
    /// close, as for an editor today.
    func evictKept(itemGone: Bool) {
        evictsWithoutWrite = itemGone
        teardown()
    }

    /// Keep editors: a save failed while it was kept (a remote merge's), or work waits to be saved. Pinned in the pool
    /// (`KeptEditorPool`): nothing lets it go but the user, through this editor's own close (Not Saved: Try Again, Keep
    /// Editing, Discard), or its window closing (as for a shown editor).
    var keptHasUnsavedWork: Bool {
        guard let session, !session.isClosed, let status = session.status else { return false }
        return status.hasUnsavedChanges || status.needsAttention
    }

    /// The session (holder in `OpenPackages`) of an editor shown now: library operations may run beside it, as before.
    var shownHolder: ObjectIdentifier? {
        guard !isParked, !didFinish, let session, !session.isClosed else { return nil }
        return session.holderID
    }

    /// The kept editor's save failed: the user is told once per failure (`KeptEditorPool.needsAttention`).
    private var attentionAsked = false

    var keptKind: String { DocumentKind.notebook.rawValue }

    /// Saving on the way out: the tab row only takes tab taps (where to go next).
    private var tabRowBusy: Bool { isClosing || didFinish }

    /// The page in the middle of the screen and where the view is on it (zoom and scroll), remembered by the tab.
    var tabPlace: (page: PageID, spot: DocumentTab.Spot?)? {
        guard let session, !session.pages.isEmpty else { return nil }
        let i = min(stack.currentIndex, session.pages.count - 1)
        let spot = stack.spot(page: i).flatMap { v -> DocumentTab.Spot? in
            guard v.zoom.isFinite, v.x.isFinite, v.y.isFinite else { return nil }
            return DocumentTab.Spot(zoom: Double(v.zoom), x: Double(v.x), y: Double(v.y))
        }
        return (session.pages[i].id, spot)
    }

    /// Where this notebook is left, for its next open from the library on this device (`NotebookPlaces`).
    var notebookPlace: (notebookID: String, place: NotebookPlaces.Place)? {
        guard hasShownDocument, let notebookID, let session, let place = tabPlace,
              let i = session.index(of: place.page) else { return nil }
        return (notebookID, NotebookPlaces.Place(page: place.page, index: i, spot: place.spot))
    }

    /// The page in the middle of the screen, remembered by the tab.
    private var currentPageID: PageID? {
        guard let session, !session.pages.isEmpty else { return nil }
        return session.pages[min(stack.currentIndex, session.pages.count - 1)].id
    }

    /// The editor is going away without Close (the cover was dismissed from outside, the window
    /// closed): save and close the session in the background. The task holds the session;
    /// a failed close keeps autosave retrying and the unsaved ink is already copied to Recovered.
    func teardown() {
        guard !didFinish else { return }
        // Before a text edit commits and before ink is blocked: both reload the slots from the model
        // (review re-checks M2 and N1).
        flushPendingEngineCommit()
        objects.endEditing()
        objects.detach()
        keepTabPictures(for: .home)
        didFinish = true
        closeUnattached()
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        stack.isInkBlocked = true
        guard let session else { return }
        if closeFailureShown {
            // Torn down while the failed close's alert waited (nobody can answer it now): back to autosave, as
            // `runClose` does when the editor finished during a failing close. Before the leak fix the package lived
            // on anyway; now it is freed once its retries have saved (or its deinit copies the ink to Recovered).
            closeFailureShown = false
            Task { await session.cancelClose() }
            return
        }
        guard !isClosing else { return }
        if evictsWithoutWrite {
            // Registered as a close from now, as `closeInBackground` is: an open of this notebook waits for it.
            let tickets = session.beginClosing()
            Task {
                _ = await session.discardAndClose()
                session.endClosing(tickets)
            }
            return
        }
        session.closeInBackground()
    }

    /// A notebook opened ahead that this editor never showed (it left before its view joined the window): closed
    /// unchanged, as a dropped prefetch is.
    private func closeUnattached() {
        guard let opened = preopened else { return }
        preopened = nil
        opened.session.closeInBackground()
    }

    /// Tab switch: the notebook opened and its pages were built (see `TabDocumentEditor.hasShownDocument`).
    var hasShownDocument: Bool { openSettled && session != nil }

    /// Tab switch: still opening, or open with pages but none placed on screen yet.
    var isOpening: Bool {
        if didFinish { return false }
        guard openSettled else { return true }
        return session.map { !$0.pages.isEmpty } == true && stack.livePageIDs.isEmpty
    }


    // MARK: Editing Mode

    private var readOnlyListURL: URL? {
        root?.support.appending(path: "read-only-notebooks.json")
    }

    func toggleEditingMode() {
        guard session != nil, !isClosing else { return }
        isReadOnlyByChoice = !isViewOnly
        setViewOnly(!isViewOnly, remember: true)
        updateReaderEdit()
    }

    /// The reader's Edit or Done (`PhoneCompanion.notebookReader`): the tools and undo come and go; nothing is
    /// remembered, the next open reads again.
    func readerEditTapped() {
        guard session != nil, !isClosing, !isReadOnlyByChoice else { return }
        setViewOnly(!isViewOnly, remember: false)
        updateReaderEdit()
    }

    /// The phone companion's More > Read Only: the choice is remembered as before; switched off, the notebook stays
    /// in the reader (Edit brings the tools), switched on, Edit goes.
    func setReadOnlyChoice(_ on: Bool) {
        guard session != nil, !isClosing, on != isReadOnlyByChoice else { return }
        isReadOnlyByChoice = on
        if !isViewOnly { setViewOnly(true, remember: false) }
        if let id = notebookID, let url = readOnlyListURL {
            var list = ReadOnlyNotebooks.load(from: url)
            list.set(id, readOnly: on)
            try? list.save(to: url)
        }
        updateReaderEdit()
    }

    private func updateReaderEdit() {
        topBar.setReaderEditing(!isViewOnly, shown: PhoneCompanion.notebookReader && session != nil && !isReadOnlyByChoice)
    }

    /// Read Only (Editing Mode): canvases take no ink, tools, the options
    /// capsule, undo and Add Page are hidden, objects cannot be selected or edited; scrolling and
    /// zoom still work. Remembered per notebook. The store's own read-only state (newer format,
    /// recovered manifest) is separate and forced; this one is a choice.
    private func setViewOnly(_ on: Bool, remember: Bool) {
        if on {
            objects.endEditing()
            objects.clearSelection()
            if let popover = toolPopover, popover.isShowing { popover.dismiss(animated: false) }
        }
        isViewOnly = on
        session?.setViewOnly(on)
        objects.isSuspended = on
        topBar.setReadOnly(on, animated: true)
        // The options capsule slides behind the tool row and back out (its dock's motion).
        updateOptionsVisibility()
        fadeUndoCapsule(hidden: on)
        stack.pencilScrolls = on
        stack.reloadAllPages()
        sidebar.reload()
        updateInputState()
        refresh()
        if remember, let id = notebookID, let url = readOnlyListURL {
            var list = ReadOnlyNotebooks.load(from: url)
            list.set(id, readOnly: on)
            try? list.save(to: url)
        }
    }

    /// The undo capsule fades with Read Only, on the tool row's
    /// Read Only timing (`NibMotion.toolSelect` on `pageShift`, the same both ways; it was 0.2 s in and 0.24 s out).
    private func fadeUndoCapsule(hidden: Bool) {
        guard view.window != nil, !UIAccessibility.isReduceMotionEnabled, undoCapsule.isHidden != hidden else {
            undoCapsule.isHidden = hidden
            return
        }
        if !hidden { undoCapsule.alpha = 0; undoCapsule.isHidden = false }
        NibMotion.animate(NibMotion.toolSelect, curve: NibMotion.pageShift, animations: {
            self.undoCapsule.alpha = hidden ? 0 : 1
        }, completion: { _ in
            guard self.isViewOnly == hidden else { return }
            self.undoCapsule.isHidden = hidden
            self.undoCapsule.alpha = 1
        })
    }

    // MARK: Save status

    private func statusChanged(_ status: SaveStatus) {
        // Keep editors: a save failing while kept (hidden) is shown to the user, who can open the notebook to see it.
        if isParked, !didFinish, status.needsAttention {
            if !attentionAsked {
                attentionAsked = true
                KeptEditorPool.needsAttention(self) { [weak self] shown in if !shown { self?.attentionAsked = false } }
            }
        } else if !status.needsAttention {
            attentionAsked = false
        }
        switch status.state {
        case .pending, .saving:
            // "Saving" only when unsaved work has waited longer than a normal autosave.
            if progressTask == nil && !showSaveProgress {
                progressTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    guard let self, !Task.isCancelled else { return }
                    progressTask = nil
                    showSaveProgress = true
                    if let s = session?.status { statusChanged(s) }
                }
            }
        default:
            progressTask?.cancel()
            progressTask = nil
            showSaveProgress = false
        }
        badge = SaveBadge.make(status, showProgress: showSaveProgress)
        if case .closing = status.state {
            // Tab switch: the closing save usually takes 60 to 150 ms. Its "Saving" showed at once, in the
            // tapped tab (it is the active one from the tap on) and squeezed its title ("Perf 5... Saving") for those
            // frames. It shows only when the save is slow, as the autosave's does.
            if !closingShown {
                if closingTask == nil {
                    closingTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(700))
                        guard let self, !Task.isCancelled else { return }
                        closingTask = nil
                        closingShown = true
                        if let s = session?.status { statusChanged(s) }
                    }
                }
                badge.text = nil
            }
        } else {
            closingTask?.cancel()
            closingTask = nil
            closingShown = false
        }
        topBar.saveBadge.update(badge)
        updateInputState()
    }

    /// Ink is blocked while closing and while the badge says edits cannot be saved.
    func updateInputState() {
        stack.isInkBlocked = isClosing || didFinish || isParked || badge.blocksEditing || isViewOnly || laser.isActive
            || !InkInputMode.allowsInk
        // Tab switch: while the notebook saves on its way out (a tab switch, Home, closing its tab)
        // the bar keeps its look and only stops taking taps. Dimming the editing tools, Add Page and Editing Mode
        // for those 60 to 150 ms, then showing the next editor's bright ones, flickered on every switch.
        let canEdit = (session?.isEditable ?? false)
        topBar.addPageButton.isEnabled = canEdit
        // Lasso, text and image input end while closing.
        objects.isBlocked = isClosing || didFinish || isParked
        topBar.isEditable = canEdit
        // The tab row keeps taking tab taps while the notebook saves on its way out (the last tapped tab is where it
        // goes); closing, moving and the tab menu wait (`tabRowBusy`). The tool row stops.
        topBar.isUserInteractionEnabled = !didFinish && !isParked
        topBar.toolRow.isUserInteractionEnabled = !isClosing && !didFinish && !isParked
        topBar.tabBar.isEnabled = !didFinish && !isParked && (!isClosing || (pendingExit?.canRetarget == true && !TabSwitchProbe.oldLogic))
        topBar.editingModeButton.isEnabled = session != nil
    }

    private func readOnlyChanged() {
        stack.reloadAllPages()
        sidebar.reload()
        updateInputState()
        refresh()
        if let session, session.isReadOnly, case .readOnly(let reason) = session.status?.state {
            topBar.saveBadge.show(notice: "Read-only", detail: SaveBadge.describe(reason))
        }
    }

    /// The badge was tapped: what happened, and what can be done about it.
    private func showSaveDetails(_ badge: SaveBadge, notice: String?) {
        let detail = badge.text != nil ? badge.detail : notice
        guard let detail else { return }
        let sheet = UIAlertController(title: badge.text ?? "Saved", message: detail, preferredStyle: .actionSheet)
        if badge.canRetry {
            sheet.addAction(UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in
                guard let session = self?.session else { return }
                Task { await session.flush() }
            })
        }
        if badge.canKeepRecovered {
            sheet.addAction(UIAlertAction(title: "Keep Recovered Version", style: .default) { [weak self] _ in
                guard let session = self?.session else { return }
                Task { await session.confirmRecovery() }
            })
        }
        if badge.canSaveCopy {
            sheet.addAction(UIAlertAction(title: "Save a Copy of My Pages", style: .default) { [weak self] _ in
                guard let self, let session else { return }
                Task {
                    let urls = await session.saveCopyOfPages()
                    self.topBar.saveBadge.show(
                        notice: urls.isEmpty ? "Nothing to copy" : "Copy kept",
                        detail: urls.isEmpty ? "There was no ink to copy."
                            : "\(urls.count) page\(urls.count == 1 ? "" : "s") copied to Recovered on this device.")
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "OK", style: .cancel))
        sheet.popoverPresentationController?.sourceView = topBar.saveBadge
        sheet.popoverPresentationController?.sourceRect = topBar.saveBadge.bounds
        presentOnTop(sheet)
    }

    // MARK: Ink

    /// The common path of new ink on a page (Nib's engine): eraser filter, pen gestures, snapping, then the model and
    /// its undo step. `drawing` is the whole page; a new stroke is its last stroke.
    func processInk(_ id: PageID, drawing new: NibDrawing, finished: StrokeTracker.Finished?, canvas: PageCanvasView,
                    changeStart: CFTimeInterval) {
        noteTipInk(id, drawing: new, finished: finished) // returns at once unless a finished stroke feeds a tip
        var drawing = new
        // The eraser filter puts back what the eraser may not touch, in the same step.
        if let s = session, let i = s.index(of: id), let before = s.pages[i].ink,
           let kept = eraserFiltered(before: before, after: drawing) {
            drawing = kept
            stack.setCanvasPreview(drawing, for: id)
        }
        // Strips the same movement took that wait to land.
        let eraser = tools
        let strips = eraser.tool == .eraser ? tape.takeLandingStrips(id) : []
        defer { if !strips.isEmpty { tape.erasedStripsLanded(id) } }
        // A shape's fill goes with its outline (and with the eraser passing over it).
        if eraser.tool == .eraser, let s = session, let i = s.index(of: id), let before = s.pages[i].ink,
           commitEraseWithFills(id, before: before, after: drawing,
                                touched: tape.takeErasedFills(id),
                                tape: strips, eraser: eraser) {
            stack.slot(for: id)?.adoptEngineStrokes(of: drawing)
            scheduleThumbnailRefresh(id)
            refresh()
            return
        }
        // Pen Gestures (with the object tools' detectors): a scribble over ink erases what it
        // covers, scribble included, as one step; a loop around content waits for a tap to select it.
        if finished != nil, tools.tool == .pen || tools.tool == .pencil,
           let erased = PerfLog.measure("penGesture", { objects.penGesture(after: drawing, pageID: id) }) {
            drawing = erased.drawing
            stack.setCanvasPreview(drawing, for: id)
            // A scribbled filled shape: its fill goes in the same undo step as its outline.
            if !erased.fills.isEmpty, let s = session, let i = s.index(of: id), var objects = s.pages[i].objects {
                PageObjectEditing.remove(erased.fills, from: &objects)
                if !s.commitPage(id, ink: drawing, objects: objects, actionName: "Erase") { s.userChanged(id, to: drawing) }
            } else {
                session?.userChanged(id, to: drawing)
            }
            scheduleThumbnailRefresh(id)
            refresh()
            return
        }
        // Draw and Hold, Draw Shape, straight highlighter: the clean stroke replaces the drawn one before
        // the change is recorded, so both are one undo step (undo goes back to before the stroke).
        if let finished, let snap = snapped(drawing, finished, page: id) {
            // Engine strokes first before anything is stored: the snapped Nib Ink
            // outline is the last stroke, after any PencilKit ones, and the fill branch below commits on
            // its own. The fill finds its outline by creation date, not by position.
            drawing = snap.drawing
            stack.setCanvasPreview(drawing, for: id)
            if let fill = snap.fill, commitShapeFill(fill, drawing: drawing, page: id) {
                stack.slot(for: id)?.adoptEngineStrokes(of: drawing)
                scheduleThumbnailRefresh(id)
                refresh()
                return
            }
        }
        stack.slot(for: id)?.adoptEngineStrokes(of: drawing)
        if InkTiming.isEnabled {
            let t = InkTiming.shared
            t.measure("userChanged") { session?.userChanged(id, to: drawing) }
            t.measure("refresh") { scheduleThumbnailRefresh(id); refresh() }
            t.emit(String(format: "didChange total %.2f ms (%d strokes)", (CACurrentMediaTime() - changeStart) * 1000, drawing.count))
            return
        }
        session?.userChanged(id, to: drawing)
        scheduleThumbnailRefresh(id)
        refresh()
    }

    /// `drawing` with its last stroke replaced by the clean shape or straight line it should become,
    /// and the shape's fill (Fill Color) when it is closed; nil to keep the stroke as drawn.
    private func snapped(_ drawing: NibDrawing, _ finished: StrokeTracker.Finished,
                         page: PageID) -> (drawing: NibDrawing, fill: ShapeFill?)? {
        guard let last = drawing.strokes.last else { return nil }
        let start = last.pagePoints.first.map(\.point)
        let end = last.pagePoints.last.map(\.point)
        // Nib Ink: the engine's centre line is smoothed (fast corners come out round), so its shape is
        // recognised from the touch samples, as at the hold (`snapDuringHold`).
        let points: [ShapeSample] = []
        // Draw Shape snaps every stroke (or held ones with Require Hold to Snap); Draw and Hold snaps held
        // strokes of the pen, pencil and highlighter. Both join corners of earlier shapes when asked.
        let straightHighlighter = tools.tool == .highlighter && tools.highlighterStraightLine
        if tools.tool == .drawShape || (tools.tool.drawsInk && tools.drawAndHold && !straightHighlighter) {
            let anchors = tools.snapToOtherShapes ? anchors(on: page) : []
            guard let snap = InkSnapping.snapShape(samples: finished.samples, liftTime: finished.liftTime,
                                                   strokePoints: points,
                                                   requireHold: tools.tool != .drawShape || tools.drawShapeRequiresHold,
                                                   anchors: anchors,
                                                   holdRadius: (stack.slot(for: page)?.canvas.holdRadius) ?? HoldDetector.defaultRadius) else {
                lastSnap = "none"
                return nil
            }
            lastSnap = snap.name
            shapeAnchors[page, default: []] += snap.anchors
            var strokes = drawing
            strokes.removeLast()
            let outlineDate = Date()
            for s in shapeStrokes(along: snap.points, closed: snap.closed, like: last, arrow: snap.arrow) {
                strokes.append(s, createdAt: outlineDate)
            }
            let fill = snap.closed && tools.shapeFillColor
                ? ShapeFill(fitted: snap.fitted, color: tools.preset(for: tools.tool)?.color ?? RGBA(last.color),
                            outlineDate: outlineDate)
                : nil
            return (strokes, fill)
        }
        let plan = InkSnapping.plan(tool: tools.tool, samples: finished.samples, liftTime: finished.liftTime,
                                    strokeStart: start, strokeEnd: end, strokePoints: points,
                                    drawAndHold: tools.drawAndHold,
                                    highlighterStraightLine: tools.highlighterStraightLine)
        guard case let .replace(kind, points) = plan else {
            lastSnap = "none"
            #if DEBUG
            // Why not: sample count, hold at the lift, and what the recogniser saw.
            let f = finished.samples
            let held = HoldDetector.holdDuration(f, now: max(finished.liftTime, f.last?.t ?? 0))
            lastSnap += String(format: "(n%d,p%d,held%.2f,%@,%@)", f.count, points.count, held,
                               ShapeRecognizer.recognize(f).kind.rawValue,
                               ShapeRecognizer.recognize(points).kind.rawValue)
            #endif
            return nil
        }
        lastSnap = kind.rawValue
        var strokes = drawing
        strokes.replace(strokes.count - 1, with: EngineInk.replacement(along: points, like: last), createdAt: Date())
        return (strokes, nil)
    }

    func pageStackDidScroll(_ stack: PageStackView) {
        if let page = currentPageID, page != reportedPage, session?.isClosed == false {
            reportedPage = page
            host?.editor(self, isOnPage: page)
        }
        sidebar.updateCurrent()
        tape.sync()
        objects.layoutChrome()
        installedSearch?.stackDidScroll()
        refresh()
        // The page number shows only while the user moves the pages or jumps to another page (not on
        // layout passes, not when the notebook opens).
        let moved = stack.scroll.isDragging || stack.scroll.isDecelerating || stack.scroll.isTracking
        if session != nil, moved || (pillPage >= 0 && stack.currentIndex != pillPage) { pagePill.flash() }
        if session != nil { pillPage = stack.currentIndex }
    }

    func undo() {
        guard !isParked else { return }
        flushPendingEngineCommit()
        if objects.handleUndo(redo: false) { return refresh() }
        session?.undoManager.undo()
        refresh()
    }

    func redo() {
        guard !isParked else { return }
        flushPendingEngineCommit()
        if objects.handleUndo(redo: true) { return refresh() }
        session?.undoManager.redo()
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if topBar.toolsAtBottom { topBar.toolRowDidLayout() }
        layoutTimeKeeperRow()
    }

    /// The Time Keeper pill beside the sub-bar when both fit, else under it.
    func layoutTimeKeeperRow() {
        guard accessories.isTimeKeeperShown, !chromeLayout.toolsAtBottom else { return }
        let undoLeft = !undoCapsule.isHidden && undoCapsule.frame.midX < view.bounds.midX
        let left = undoLeft ? undoCapsule.frame.maxX + 8 : stack.frame.minX + 12
        if accessories.timeKeeper.placeBeside(options: options, leftLimit: left) { audio.refresh() }
    }

    // MARK: Status

    func refresh() {
        let canUndo = session?.undoManager.canUndo ?? false
        let canRedo = session?.undoManager.canRedo ?? false
        undoCapsule.update(canUndo: canUndo, canRedo: canRedo)
        marks?.pagesChanged()
        marks?.syncRibbons(in: stack)
        let count = session?.pages.count ?? 0
        if count > 0, let session {
            let current = min(stack.currentIndex, count - 1)
            pagePill.update(current: current, count: count, label: marks?.label(for: session.pages[current].id))
        }
        debugHooks?.update(strokes: session?.strokeCount ?? 0, pages: count, page: stack.currentIndex,
                           canUndo: canUndo, canRedo: canRedo, finger: tools.fingerDraws,
                           tool: tools.tool.rawValue, zoom: stack.zoomFactor,
                           snap: lastSnap, inkRoundTrip: lastInkRoundTrip,
                           canvasPinch: stack.selfPinchingCanvases, engine: inkEngineStatus,
                           fitWidth: stack.fitWidthFactor, pinch: stack.lastPinchSummary,
                           offset: stack.scroll.contentOffset, axis: stack.lastScrollAxis,
                           pill: pagePill.text ?? "-", objects: objectsStatus)
    }

    /// Test status: ink-shape fills, shape objects and tape strips on the page on screen.
    private var objectsStatus: String {
        guard debugHooks != nil, let s = session, !s.pages.isEmpty else { return "fills=0;shapes=0;tape=0;hsnap=0" }
        let o = s.pages[min(stack.currentIndex, s.pages.count - 1)].objects
        let shapes = o.map { PageObjectEditing.drawable($0).filter { if case .shape = $0.item { true } else { false } }.count } ?? 0
        return "fills=\(InkFills.fills(in: o).count);shapes=\(shapes);tape=\(TapeEditing.strips(in: o).count)"
            + ";hsnap=\(PageCanvasView.holdSnapCount)"
            // The canvas holds no PencilKit strokes since stage 5e (a plain view): 0 when the page has a live slot.
            + ";cstrokes=\(stack.slot(for: s.pages[min(stack.currentIndex, s.pages.count - 1)].id) == nil ? -1 : 0)"
            // The editor holds the keys (first responder): after a chrome menu closes it must again.
            + ";keys=\(isFirstResponder ? 1 : 0)"
    }

    /// Errors of actions the user just took (export, insert PDF). Save failures go to the badge.
    func showError(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentOnTop(alert)
    }

    /// Presents over whatever is already up (a popover, another alert), so nothing is dropped.
    func presentOnTop(_ controller: UIViewController) {
        guard view.window != nil else { return }
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        // Nib's popovers open with their own quick motion; everything else as UIKit presents it.
        PopoverMotion.present(controller, on: top)
    }

    // MARK: Appearance

    /// Light mode: the top bar (a light system material), the surround, the options capsule,
    /// undo, the page number and the tool popovers turn light.
    /// There is no in-app appearance setting: the window's (system) appearance decides.
    func applyChromeStyle() {
        let style: UIUserInterfaceStyle = view.window?.traitCollection.userInterfaceStyle == .light ? .light : .dark
        chromeStyle = style
        // The bar and a bottom tool row take the window's style (`EditorTopBar.lightChrome`).
        topBar.lightChrome = style == .light
        for v in [options, undoCapsule, pagePill] as [UIView] { v.overrideUserInterfaceStyle = style }
        pageFeatures.pageGrid?.overrideUserInterfaceStyle = style
        applyPagesChromeStyle(style) // Hooks: sidebar, search and panels (EditorViewController+More.swift)
        let surround = EditorPalette.surround.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        view.backgroundColor = surround
        stack.backgroundColor = surround
        // The scroller is drawn for the surround it sits on, not for the dark the editor is held in (a white knob on
        // the light surround was hard to see on the Mac).
        stack.scroll.indicatorStyle = style == .light ? .black : .white
        marks?.syncRibbons(in: stack) // the page bookmark fold's cut shows the surround
    }

    // MARK: Hooks
    /// Pages: open panels and the Add Page placement (EditorViewController+More.swift, AddPagePanel.swift).
    let pageFeatures = PageFeaturesState()
    /// Zoom window, ruler, time keeper (App/Accessories/AccessoriesController.swift).
    lazy var accessories = AccessoriesController(editor: self)
    /// The squeeze palette's anchor and its editor-wide Pencil hover source (SqueezePalette.swift).
    let squeezeAnchor = SqueezeAnchor()
    /// Record, Show Recordings, the Audio tab, Note Replay (App/Audio/AudioEditorController.swift).
    lazy var audio = AudioEditorController(editor: self)
}
