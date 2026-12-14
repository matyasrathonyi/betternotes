import SwiftUI
import UIKit
import NibFormat
import NibStore
import NibEditing

/// A study set in a tab. The notebook's dark blue tab and tool rows in the shared skeleton:
/// the Cards sidebar button at the left, Add Card, Study, Share and More at the right,
/// undo under the row at the left; the cards below
/// (`StudySetEditorView`). Saves a second after each change, on leaving and on close.
final class StudySetViewController: KindEditorController {
    private var package: StudySetPackage?
    private(set) lazy var model = StudySetModel(undo: ownUndo)
    private let tabRow = UIView()
    private let toolRow = UIView()
    private lazy var undoCapsule = UndoCapsule(onUndo: { [weak self] in self?.undoTapped() },
                                               onRedo: { [weak self] in self?.redoTapped() })
    private let spinner = UIActivityIndicatorView(style: .large)
    private var hosting: UIHostingController<AnyView>?
    private var savedGeneration: UInt64 = 0
    private var saveTask: Task<Void, Never>?
    private(set) var addButton: UIButton!
    private(set) var studyButton: UIButton!
    private(set) var shareButton: UIButton!
    private(set) var moreButton: UIButton!
    private lazy var tabRowTop = tabRow.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
    /// The undo capsule moves right of the Cards sidebar while it shows (280 pt), as in a notebook.
    private lazy var undoLeading = undoCapsule.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12)

    /// Posted with the package URL when cards were added to a set from outside its editor (lasso >
    /// Create Card), so an open editor shows them.
    static let didChangeOnDisk = Notification.Name("NibStudySetDidChangeOnDisk")

    override func viewDidLoad() {
        super.viewDidLoad()
        if PointerMenu.isOn { view.adoptsSystemMenus = true } // the Mac: this screen's menus are the app's own (`PointerMenu`)
        view.backgroundColor = EditorPalette.surround
        wireTabBar(tabBar)
        buildChrome()
        model.onSidebarChange = { [weak self] shown in
            guard let self else { return }
            undoLeading.constant = shown ? 292 : 12
            NibMotion.animate(NibMotion.sidebar) { self.view.layoutIfNeeded() }
        }
        model.onChange = { [weak self] in
            self?.scheduleSave()
            self?.updateUndo()
        }
        let editor = StudySetEditorView(model: model, actions: StudySetActions(
            editSide: { [weak self] id, back in self?.editSide(id, back: back) },
            study: { [weak self] mode in self?.study(mode) },
            goToSource: { [weak self] card in self?.goToSource(card) },
            addCard: { [weak self] in self?.addCardTapped() }))
        let host = UIHostingController(rootView: AnyView(editor))
        host.view.backgroundColor = .clear
        addChild(host)
        hosting = host
        for v in [host.view!, undoCapsule, spinner] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        host.didMove(toParent: self)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            undoLeading,
            undoCapsule.topAnchor.constraint(equalTo: toolRow.bottomAnchor, constant: 12),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        spinner.startAnimating()
        reloadTabs()
        updateUndo()
        NotificationCenter.default.addObserver(self, selector: #selector(diskChanged(_:)), name: Self.didChangeOnDisk, object: nil)
        Task { await open() }
    }

    @objc private func diskChanged(_ note: Notification) {
        guard (note.object as? URL)?.standardizedFileURL == url.standardizedFileURL else { return }
        refreshFromDisk()
    }

    /// Keep editors: a study set changed elsewhere while kept is rebuilt on return.
    override var keptStampFiles: [URL] { [url] }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        NotificationCenter.default.addObserver(self, selector: #selector(willResignActive),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        showPendingPlace()
    }

    @objc private func willResignActive() { Task { try? await saveNow() } }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets.top
        var top = safe
        if let window = view.window, let scene = window.windowScene, window.bounds.size == scene.screen.bounds.size,
           let bar = scene.statusBarManager, !bar.isStatusBarHidden, bar.statusBarFrame.height > 0,
           // iPhone: the top safe area holds the Dynamic Island or notch; the rows stay under all of it.
           !PhoneLayout.isOn {
            top = min(safe, EditorTopBar.fullScreenTabRowTop)
        }
        if MacTitleBar.isOn { top = 0 } // Mac: the tab row is the title bar row (`MacTitleBar`)
        if tabRowTop.constant != top { tabRowTop.constant = top }
    }

    // MARK: Chrome

    private func buildChrome() {
        tabRow.backgroundColor = EditorPalette.tabRow
        toolRow.backgroundColor = EditorPalette.toolRow
        tabBar.activeColor = EditorPalette.tabActive
        for v in [tabRow, toolRow] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabRow.addSubview(tabBar)
        addButton = ChromeButton.make(symbol: "plus.rectangle.on.rectangle", id: "studyset.tool.add", label: "Add Card", pointSize: 18) { [weak self] in
            self?.addCardTapped()
        }
        studyButton = ChromeButton.make(symbol: "studyset", id: "studyset.tool.study", label: "Study", pointSize: 18) { [weak self] in
            self?.study(.due)
        }
        // A tap opens the editor's Share and Export and More panels (15 pt rows
        // under the button, the toolbar left visible); the compact system menus covered the toolbar and
        // their own buttons at 11 pt. A long press keeps the native menus with the same items.
        shareButton = ChromeButton.make(symbol: "square.and.arrow.up", id: "share", label: "Share", pointSize: 18) { [weak self] in
            self?.showSharePanel()
        }
        shareButton.menu = UIMenu(children: [
            UIAction(title: "Export as CSV", image: NibIcon.image("tablecells")) { [weak self] _ in self?.export(.csv) },
            UIAction(title: "Export in Betternotes Format", image: NibIcon.image("notebook")) { [weak self] _ in self?.export(.nib) },
        ])
        moreButton = ChromeButton.make(symbol: "ellipsis.circle", id: "more", label: "More", pointSize: 18) { [weak self] in
            self?.showMorePanel()
        }
        moreButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in done(self?.moreItems() ?? []) }])
        let sidebar = ChromeButton.make(symbol: "sidebar", id: "studyset.tool.sidebar", label: "Cards", pointSize: 16) { [weak self] in
            guard let self else { return }
            withAnimation(NibMotion.curve(NibMotion.sidebar)) { self.model.showsSidebar.toggle() }
        }
        let right = UIStackView(arrangedSubviews: [addButton, studyButton, shareButton, moreButton])
        right.spacing = 8
        right.setCustomSpacing(16, after: studyButton)
        for b in [sidebar, addButton!, studyButton!, shareButton!, moreButton!] { ChromeButton.size(b, 36, 36) }
        for v in [sidebar, right] {
            v.translatesAutoresizingMaskIntoConstraints = false
            toolRow.addSubview(v)
        }
        NSLayoutConstraint.activate([
            tabRowTop,
            tabRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabRow.heightAnchor.constraint(equalToConstant: MacTitleBar.tabRowHeight),
            tabBar.leadingAnchor.constraint(equalTo: tabRow.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: tabRow.trailingAnchor),
            tabBar.topAnchor.constraint(equalTo: tabRow.topAnchor),
            tabBar.bottomAnchor.constraint(equalTo: tabRow.bottomAnchor),
            toolRow.topAnchor.constraint(equalTo: tabRow.bottomAnchor),
            toolRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolRow.heightAnchor.constraint(equalToConstant: 44),
            sidebar.leadingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.leadingAnchor, constant: 4),
            sidebar.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            right.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
        ])
        let statusFill = UIView()
        statusFill.backgroundColor = EditorPalette.tabRow
        statusFill.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(statusFill, at: 0)
        NSLayoutConstraint.activate([statusFill.topAnchor.constraint(equalTo: view.topAnchor),
                                     statusFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                                     statusFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                                     statusFill.bottomAnchor.constraint(equalTo: tabRow.topAnchor)])
    }

    /// The panels take the study set's own appearance (the editor passes its chrome style).
    private var panelStyle: UIUserInterfaceStyle { traitCollection.userInterfaceStyle == .light ? .light : .dark }

    /// `Share and Export` with an `Export` card, as the notebook editor's.
    func showSharePanel() {
        guard let shareButton, !PopoverToggle.closesInstead(from: shareButton) else { return }
        let rows = [
            PanelRow(id: "studyset.export.csv", title: "Export as CSV", image: NibIcon.image("tablecells")) { [weak self] in
                self?.export(.csv)
            },
            PanelRow(id: "studyset.export.nib", title: "Export in Betternotes Format", image: NibIcon.image("notebook")) { [weak self] in
                self?.export(.nib)
            },
        ]
        let page = PanelPage(title: "Share and Export", sections: [PanelSection(header: "Export", rows: rows)],
                             size: EditorViewController.sharePanelSize, fitsContent: true)
        PanelController.present(page, from: shareButton, in: self, style: panelStyle)
    }

    /// More: the native menu's sections as a panel. At the window's trailing edge it has no arrow, as
    /// the notebook's More panel.
    func showMorePanel() {
        guard let moreButton, !PopoverToggle.closesInstead(from: moreButton) else { return }
        PanelController.present(morePanelPage(), from: moreButton, in: self, style: panelStyle, arrowless: true)
    }

    private func morePanelPage() -> PanelPage {
        let set = model.set
        let back = set.startWith == .back
        let canReset = set.cards.contains { $0.review != nil } && model.isWritable
        let practice = PanelRow(id: "studyset.more.practice", title: "Practice All",
                                image: NibIcon.image("arrow.trianglehead.2.clockwise"),
                                isEnabled: model.studyableCount > 0) { [weak self] in self?.study(.all) }
        let front = PanelRow(id: "studyset.more.front", title: "Front First", accessory: .checkmark(!back)) { [weak self] in
            self?.model.setOptions(startWith: .front)
        }
        let backRow = PanelRow(id: "studyset.more.back", title: "Back First", accessory: .checkmark(back)) { [weak self] in
            self?.model.setOptions(startWith: .back)
        }
        let shuffle = PanelRow(id: "studyset.more.shuffle", title: "Shuffle", image: NibIcon.native("shuffle"),
                               accessory: .toggle(set.shuffle, { [weak self] on in self?.model.setOptions(shuffle: on) }),
                               keepsOpen: true)
        let reset = PanelRow(id: "studyset.more.reset", title: "Reset Progress", image: NibIcon.image("arrow.counterclockwise"),
                             isDestructive: true, isEnabled: canReset) { [weak self] in self?.confirmReset() }
        var page = PanelPage(title: "", sections: [
            PanelSection(header: "Study", rows: [practice]),
            PanelSection(header: "Start With", rows: [front, backRow]),
            PanelSection(rows: [shuffle]),
            PanelSection(rows: [reset]),
        ], size: CGSize(width: 320, height: 600), fitsContent: true)
        page.hidesBar = true
        page.topGap = 12
        page.bottomGap = 12
        return page
    }

    private func moreItems() -> [UIMenuElement] {
        let set = model.set
        let front = UIAction(title: "Front First", state: set.startWith == .back ? .off : .on) { [weak self] _ in
            self?.model.setOptions(startWith: .front)
        }
        let back = UIAction(title: "Back First", state: set.startWith == .back ? .on : .off) { [weak self] _ in
            self?.model.setOptions(startWith: .back)
        }
        let shuffle = UIAction(title: "Shuffle", image: NibIcon.native("shuffle"), state: set.shuffle ? .on : .off) { [weak self] _ in
            self?.model.setOptions(shuffle: !(self?.model.set.shuffle ?? false))
        }
        let practice = UIAction(title: "Practice All", image: NibIcon.image("arrow.trianglehead.2.clockwise"),
                                attributes: model.studyableCount == 0 ? .disabled : []) { [weak self] _ in self?.study(.all) }
        let reset = UIAction(title: "Reset Progress", image: NibIcon.image("arrow.counterclockwise"),
                             attributes: set.cards.contains { $0.review != nil } && model.isWritable ? .destructive : [.destructive, .disabled]) { [weak self] _ in
            self?.confirmReset()
        }
        reset.accessibilityIdentifier = "studyset.more.reset"
        return [UIMenu(title: "Study", options: .displayInline, children: [practice]),
                UIMenu(title: "Start With", options: .displayInline, children: [front, back]),
                UIMenu(options: .displayInline, children: [shuffle]),
                UIMenu(options: .displayInline, children: [reset])]
    }

    private func confirmReset() {
        let alert = UIAlertController(title: "Reset Progress?", message: "Every card in this set will be Not Studied again.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { [weak self] _ in self?.model.resetProgress() })
        presentOnTop(alert)
    }

    private func updateUndo() {
        undoCapsule.undoButton.isEnabled = ownUndo.canUndo
        undoCapsule.redoButton.isEnabled = ownUndo.canRedo
        addButton?.isEnabled = model.isWritable
        studyButton?.isEnabled = model.studyableCount > 0
    }

    private func undoTapped() {
        ownUndo.undo()
        updateUndo()
    }

    private func redoTapped() {
        ownUndo.redo()
        updateUndo()
    }

    // MARK: Open and save

    private func open() async {
        do {
            // iCloud mode: download, then keep every version from another device before the open (as notebooks do).
            try await CloudVersions.prepareForOpen(url, root: root)
            let pkg = try await StudySetPackage.open(url, root: root)
            package = pkg
            model.package = pkg
            let manifest = await pkg.manifest
            let writable = await !pkg.isReadOnly
            model.loaded(await pkg.set, title: manifest.title, writable: writable)
            host?.editor(self, opened: manifest.title, notebookID: manifest.id)
            spinner.stopAnimating()
            updateUndo()
            showPendingPlace()
            if !writable { showError("This study set opens read-only. Nothing in it was changed.") }
            #if DEBUG
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.runDebugPanel() }
            #endif
        } catch {
            spinner.stopAnimating()
            let alert = UIAlertController(title: "Study Set Not Opened",
                                          message: SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error))),
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
                guard let self else { return }
                host?.editor(self, didExit: .openFailed, page: nil)
            })
            presentOnTop(alert)
        }
    }

    override func saveNow() async throws {
        guard let package, model.isWritable, model.editGeneration != savedGeneration else { return }
        let generation = model.editGeneration
        let set = model.set
        do {
            if let written = try await package.save(set), written != set, model.editGeneration == generation {
                // Another writer's cards merged in.
                model.adopt(written)
            }
            savedGeneration = generation
            saveBadge.update(.hidden)
        } catch {
            saveBadge.update(SaveBadge(text: "Not saved", tone: .error,
                                       detail: SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error)))))
            throw error
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1000))
            guard !Task.isCancelled else { return }
            // The preview before the save, which is what makes the library re-read it.
            await self?.writePreview()
            try? await self?.saveNow()
        }
    }

    /// Cards added from a notebook while this set is open: save ours (which merges theirs in) or read
    /// the file again.
    private func refreshFromDisk() {
        Task {
            guard let package else { return }
            if model.editGeneration != savedGeneration {
                try? await saveNow()
            } else if let fresh = try? await package.refresh() {
                model.adopt(fresh)
            }
        }
    }

    override func writePreview() async {
        guard let package else { return }
        let png = StudySetCover.png(title: model.title, set: model.set, pictures: model.pictures)
        try? await package.writeThumbnail(png)
    }

    override func setDocumentTitle(_ title: String) async throws {
        guard model.isWritable else { return }
        try await package?.setTitle(title)
        model.title = title
        await writePreview()
    }

    override var canRename: Bool { model.isWritable }
    override func packageDidMove(to url: URL) { Task { await package?.didMove(to: url) } }
    override func setInputEnabled(_ on: Bool) { hosting?.view.isUserInteractionEnabled = on }

    // MARK: Actions

    /// The new card joins the set only when the editor's check saves it; X discards it
    /// (it was added first, so cancelling left an empty card behind).
    private func addCardTapped() {
        guard model.isWritable else { return }
        let card = StudyCard()
        presentEditor(CardSideEditorController(model: model, card: card, number: model.set.cards.count + 1, back: false) { [weak self] saved in
            self?.model.addCard(saved)
        })
    }

    func editSide(_ id: String, back: Bool) {
        guard model.isWritable, let index = model.set.cards.firstIndex(where: { $0.id == id }) else { return }
        presentEditor(CardSideEditorController(model: model, card: model.set.cards[index], number: index + 1, back: back) { [weak self] card in
            self?.model.replace(card)
        })
    }

    private func presentEditor(_ editor: CardSideEditorController) {
        let nav = UINavigationController(rootViewController: editor)
        nav.modalPresentationStyle = .formSheet
        nav.preferredContentSize = CGSize(width: 760, height: 660)
        presentOnTop(nav)
    }

    func study(_ mode: StudySessionQueue.Mode, debug: String? = nil) {
        guard model.studyableCount > 0 else { return }
        let session = UIHostingController(rootView: AnyView(EmptyView()))
        session.rootView = AnyView(StudySessionView(model: model, mode: mode, debugAction: debug) { [weak session, weak self] in
            session?.dismiss(animated: true)
            Task { await self?.writePreview(); try? await self?.saveNow() }
        })
        session.modalPresentationStyle = .fullScreen
        session.view.backgroundColor = EditorPalette.surround
        presentOnTop(session)
    }

    private func goToSource(_ card: StudyCard) {
        guard let source = card.source, let tabs = host as? EditorTabsController else { return }
        let store = tabs.store
        guard let item = store.items.first(where: { $0.notebookID == source.notebookID }) else {
            showError("The notebook \u{201C}\(source.title ?? "Notebook")\u{201D} is no longer in the library.")
            return
        }
        Task {
            try? await saveNow()
            store.open(url: item.url, in: tabs.seam, page: source.pageID)
        }
    }

    private func export(_ format: StudySetExport.Format) {
        Task {
            try? await saveNow()
            StudySetExport.export(url: url, title: model.title, set: model.set, format: format, from: shareButton) { [weak self] message in
                self?.showError(message)
            }
        }
    }

    #if DEBUG
    /// `-NibStudyPanel study|practice|finish|caughtUp|front|back|backInk|more`: a state for screenshot scenes.
    func runDebugPanel() {
        guard let panel = DebugBoards.arg("-NibStudyPanel") else { return }
        switch panel {
        case "study": study(.due)
        case "practice": study(.all)
        case "flip", "finish": study(.all, debug: panel)
        case "caughtUp":
            for card in model.set.cards { model.answer(card.id, .knewIt, lowersEase: true) }
            study(.due)
        case "front", "back", "backInk":
            guard let first = model.set.cards.first else { return }
            editSide(first.id, back: panel != "front")
            if panel == "backInk" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    guard let self, let nav = presentedViewController as? UINavigationController,
                          let editor = nav.viewControllers.first as? CardSideEditorController else { return }
                    editor.debugScribble()
                }
            }
        case "new":
            addCardTapped()
        default: break
        }
    }
    #endif
}
