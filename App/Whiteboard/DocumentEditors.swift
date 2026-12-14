import UIKit
import NibFormat
import NibStore
import NibEditing
import NibSearch

/// What the window's tab container (`EditorTabsController`) needs of the editor of its active tab.
/// The notebook editor, the whiteboard editor and the text document editor all are one.
@MainActor
protocol TabDocumentEditor: UIViewController {
    var tabID: String { get }
    /// Notebooks: the page to show first. Whiteboards: the board (its id). Text documents: unused.
    var initialPage: PageID? { get set }
    func teardown()
    func requestExit(_ exit: EditorExit)
    func reloadTabs()
    func packageMoved()
    /// Tab switch: the document is still opening (nothing of it can be shown yet).
    var isOpening: Bool { get }
    /// Tab switch: the document was on screen, so its view is worth holding while the next tab opens. An editor that
    /// never showed its page (left while still opening, as at a launch that restores one tab and opens another) is not.
    var hasShownDocument: Bool { get }
    /// Shows a place in the document (a search hit): its page and its match. Called before the document is open too;
    /// the editor keeps it until it can show it. Editors without places ignore it.
    func showPlace(_ place: OpenPlace)

    // Keep editors (`-NibKeepEditors YES`, `KeptEditorPool`).
    /// The window's tab container showing this editor (a kept editor moves to the next one after Home).
    var host: EditorTabsHost? { get set }
    /// Left with its document saved and open; hidden, taking no input.
    var isParked: Bool { get }
    /// Parked, not closing or closed, and its document still where it was: it may show its tab again.
    var canStayKept: Bool { get }
    /// The document's file now (it follows moves the editor saw).
    var keptFile: URL { get }
    /// Kind editors: the files' newest date when parked. A different date on return means the file changed while its
    /// remote handling was stopped: the editor is rebuilt instead (`KeptEditorPool.take`). Nil: not checked (notebooks
    /// keep merging while hidden).
    var keptStamp: Date? { get }
    /// The files `keptStamp` is read from.
    var keptStampFiles: [URL] { get }
    /// Its tab shows again (its view is visible again).
    func unpark()
    /// Its view is hidden in the window (true) or shown again: ink surfaces pause as out of the window.
    func setKeptHidden(_ hidden: Bool)
    /// Goes for good: `itemGone` closes without writing, else the teardown's save and close. Kind editors never write
    /// here (they are saved and stopped while kept).
    func evictKept(itemGone: Bool)
    /// Work that is not saved (a save after a remote merge failed while hidden): the pool never lets it go on its own
    /// (`KeptEditorPool`, pinned); the user sees it and saves or discards it in the editor. Kind editors: never (saved
    /// when left, stopped since).
    var keptHasUnsavedWork: Bool { get }
    /// `DocumentKind` raw value of what it edits.
    var keptKind: String { get }
}

extension TabDocumentEditor {
    func showPlace(_ place: OpenPlace) {}
    var isOpening: Bool { false }
    var hasShownDocument: Bool { true }
}

extension EditorViewController: TabDocumentEditor {}

/// Picks the editor for a package from its kind (FORMAT.md section 9).
@MainActor
enum DocumentEditors {
    static func make(url: URL, root: StorageRoot?, tabID: String, host: EditorTabsHost) -> any TabDocumentEditor {
        LaunchPrewarm.editorLoading()
        return switch DocumentKind.of(package: url) {
        case .whiteboard: WhiteboardViewController(url: url, root: root, tabID: tabID, host: host)
        case .textDocument: TextDocumentViewController(url: url, root: root, tabID: tabID, host: host)
        case .studySet: StudySetViewController(url: url, root: root, tabID: tabID, host: host)
        case .markdown: MarkdownNoteViewController(url: url, root: root, tabID: tabID, host: host)
        default: EditorViewController(notebookURL: url, root: root, tabID: tabID, host: host)
        }
    }
}

/// The tab plumbing whiteboards and text documents share with the notebook editor: the tab row's
/// callbacks, the safe exit (save first; on a failure stay with Try Again / Keep Editing / Discard),
/// teardown and Rename.
class KindEditorController: UIViewController, TabDocumentEditor, MacMenuCommandHandling {
    let url: URL
    let root: StorageRoot?
    let tabID: String
    weak var host: EditorTabsHost?
    var initialPage: PageID?
    /// A place to show once the document is open (`showPlace`, `showPendingPlace`).
    var pendingPlace: OpenPlace?
    private var pendingExit: EditorExit?
    /// Closing, switching away or teardown has begun (set before the editor's text gives up the keyboard).
    var isExiting: Bool { pendingExit != nil || isClosing || didFinish }
    private(set) var isClosing = false
    private(set) var didFinish = false
    /// Keep editors: saved on the way out and kept open, hidden (`KeptEditorPool`).
    private(set) var isParked = false
    /// Keep editors: evicted; the teardown and any pending save write nothing.
    private(set) var evictsWithoutWrite = false
    private(set) var keptStamp: Date?
    let saveBadge = SaveBadgeView()
    lazy var tabBar = DocumentTabBar(saveBadge: saveBadge)
    let ownUndo = UndoManager()

    init(url: URL, root: StorageRoot?, tabID: String, host: EditorTabsHost) {
        self.url = url
        self.root = root
        self.tabID = tabID
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var undoManager: UndoManager? { ownUndo }

    func showPlace(_ place: OpenPlace) {
        pendingPlace = place
        showPendingPlace()
    }

    /// Kinds with places: shows `pendingPlace` and clears it once the document is open, shown and not closing; called
    /// again when it opens, appears or comes back (`unpark`).
    @objc dynamic func showPendingPlace() {}

    /// The Mac's File > Export (Shift-Command-E) while this editor is open (`LibraryView` sends it up the
    /// responder chain): the document's export, as its Share button offers it.
    @objc func nibExportDocument(_ sender: Any?) { exportFromMenu() }
    @objc dynamic func exportFromMenu() {}
    /// The Mac's File > Print (Command-P) while this editor is open (`LibraryView` sends it up the responder chain):
    /// the document's Print, as its Share button offers it.
    @objc func nibPrintDocument(_ sender: Any?) { printFromMenu() }
    @objc dynamic func printFromMenu() {}
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.applyLightChrome(self.traitCollection.userInterfaceStyle == .light)
        }
        if MacWindows.isOn {
            NotificationCenter.default.addObserver(self, selector: #selector(sceneDidDisconnect(_:)),
                                                   name: UIScene.didDisconnectNotification, object: nil)
        }
        if InputStyleMode.isPointerFirst {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardWindowBecameKey(_:)),
                                                   name: UIWindow.didBecomeKeyNotification, object: nil)
        }
    }

    /// The Mac: the editor holds the keyboard once it shows, so the menu bar's editor items are live without a click
    /// into the document (`EditorKeyboardHome`).
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !isParked { EditorKeyboardHome.claim(self) }
    }

    @objc private func keyboardWindowBecameKey(_ note: Notification) {
        guard !isParked else { return }
        EditorKeyboardHome.windowBecameKey(note, editor: self)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        applyLightChrome(traitCollection.userInterfaceStyle == .light)
        if let scene = view.window?.windowScene { ownScene = scene }
    }

    // MARK: Mac: the window closes

    /// The window's scene (a disconnecting window has already let its views go).
    private weak var ownScene: UIScene?

    /// Mac: the window closed. Its documents are released at once (`LibraryStore.windowClosed`), so another window
    /// may open this one next: its edits are written now, blocking for at most 2 s while the package writes off the
    /// main thread, as the notebook editor does (`EditorViewController.sceneDidDisconnect`). Before, the save came
    /// later from SwiftUI's teardown, and the pending one waited 1 to 1.5 s. Once written, nothing of this editor
    /// writes again.
    @objc private func sceneDidDisconnect(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === ownScene, !didFinish, !isClosing else { return }
        view.endEditing(true)
        if saveBlocking(timeout: 2) {
            didFinish = true
            setInputEnabled(false)
        }
    }

    /// Subclass hook: writes unsaved edits now, the document taken on the main thread and written off it, waiting
    /// at most `timeout`. True when nothing is left unsaved.
    func saveBlocking(timeout: TimeInterval) -> Bool { true }

    /// The tab and tool rows lighten in light mode.
    /// Subclasses recolour their rows; called on appearing and when the appearance changes.
    func applyLightChrome(_ light: Bool) {}

    /// Wires a tab row (the one in `EditorTopBar` or the text document's own).
    func wireTabBar(_ bar: DocumentTabBar) {
        bar.onHome = { [weak self] in self?.requestExit(.home) }
        bar.onSelect = { [weak self] id in self?.requestExit(.switchTo(id)) }
        bar.onClose = { [weak self] id in
            guard let self else { return }
            if id == tabID { requestExit(.closeTab) } else { host?.editorCloseTab(id) }
        }
        bar.menuProvider = { [weak self] in self?.tabMenuItems() ?? [] }
        bar.onMove = { [weak self] from, to in
            self?.host?.editorMoveTab(from: from, to: to)
            self?.becomeFirstResponder()
        }
    }

    var activeTabBar: DocumentTabBar { tabBar }

    func reloadTabs() {
        guard let host else { return }
        let tabs = host.tabs
        activeTabBar.memory = host.tabRow
        activeTabBar.update(tabs: tabs.tabs, activeID: tabID)
    }

    // MARK: Subclass hooks

    /// Saves everything; throws when it could not.
    func saveNow() async throws {}
    /// Writes the library preview after the last save (best effort).
    func writePreview() async {}
    /// Where the tab should reopen (whiteboards: the board).
    var currentPageID: PageID? { nil }
    /// The package's document title changed (Rename).
    func setDocumentTitle(_ title: String) async throws {}
    var canRename: Bool { true }
    /// Called when the package moved (rename, Move).
    func packageDidMove(to url: URL) {}
    func extraTabMenuItems() -> [UIMenuElement] { [] }
    /// Input on or off while closing.
    func setInputEnabled(_ on: Bool) {}

    // MARK: Mac menu bar (MacMenu)

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        MacMenu.canPerform(action, handler: self) ?? super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        MacMenu.validate(command, handler: self)
    }

    /// The tab commands every document kind has; subclasses add theirs (`canRunDocumentCommand`).
    func canRunMenuCommand(_ command: MacMenuBar.Command) -> Bool {
        if isParked { return false }
        if let tab = MacMenu.canRunTab(command, host: host, tabID: tabID, enabled: !isClosing && !didFinish) { return tab }
        return !isClosing && canRunDocumentCommand(command)
    }

    func runMenuCommand(_ command: MacMenuBar.Command) {
        if MacMenu.canRunTab(command, host: host, tabID: tabID, enabled: true) != nil {
            if let exit = MacMenu.tabExit(command, host: host, tabID: tabID) { requestExit(exit) }
            return
        }
        runDocumentCommand(command)
    }

    func menuIsChecked(_ command: MacMenuBar.Command) -> Bool {
        MacMenu.isCurrentTab(command, host: host, tabID: tabID) || documentMenuIsChecked(command)
    }

    func menuTitle(for command: MacMenuBar.Command) -> String? {
        MacMenu.closeTitle(command) ?? MacMenu.tabTitle(command, host: host) ?? documentMenuTitle(for: command)
    }

    /// Subclass hooks: the menu commands of this kind of document (zoom, Format).
    func canRunDocumentCommand(_ command: MacMenuBar.Command) -> Bool { false }
    func runDocumentCommand(_ command: MacMenuBar.Command) {}
    func documentMenuTitle(for command: MacMenuBar.Command) -> String? { nil }
    /// A check in front of a document command (the text document's editing mode).
    func documentMenuIsChecked(_ command: MacMenuBar.Command) -> Bool { false }

    // MARK: Exit

    func requestExit(_ exit: EditorExit) {
        guard !isClosing, !didFinish, !isParked else { return }
        if case .switchTo(let id) = exit, id == tabID { return }
        pendingExit = exit
        view.endEditing(true)
        isClosing = true
        setInputEnabled(false)
        runClose()
    }

    private func runClose() {
        Task {
            await Task.yield()
            do {
                // The preview first. The library caches a cover under the save's modified
                // date, so a preview written after the save stayed stale ("0 Cards") until the next save.
                await writePreview()
                try await saveNow()
                await willCloseAfterSave(pendingExit ?? .home)
                // Keep editors: saved as a close saves; the editor stays open, out of the window.
                if !didFinish, let exit = pendingExit, host?.keepsEditor(self, on: exit) == true { return park() }
                finish()
            } catch {
                if didFinish { return }
                showCloseFailure(error)
            }
        }
    }

    private func showCloseFailure(_ error: any Error) {
        let message = "Changes could not be saved: \(SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error))))."
        let alert = UIAlertController(title: "Not Saved", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in self?.runClose() })
        alert.addAction(UIAlertAction(title: "Keep Editing", style: .cancel) { [weak self] _ in
            guard let self else { return }
            isClosing = false
            pendingExit = nil
            setInputEnabled(true)
            exitAbandoned()
            // A tab tap showed the other tab active at once; staying here shows this one again.
            reloadTabs()
        })
        alert.addAction(UIAlertAction(title: "Discard Changes", style: .destructive) { [weak self] _ in
            self?.finish()
        })
        presentOnTop(alert)
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        host?.editor(self, didExit: pendingExit ?? .home, page: currentPageID)
    }

    /// Subclass hook: the close saved everything and the tab is still there (a Markdown note takes its name from its
    /// first line here, `MarkdownNoteViewController.autoName`).
    func willCloseAfterSave(_ exit: EditorExit) async {}

    /// A close that could not save was abandoned ("Keep Editing"): the editor goes on as before it.
    func exitAbandoned() {}

    /// Keep editors: saved as a close saves, then stopped as in the background (no presenter, no remote reads, no
    /// pending save) and kept, hidden. Its input stays off.
    private func park() {
        let exit = pendingExit ?? .home
        isClosing = false
        isParked = true
        pendingExit = nil
        view.endEditing(true)
        if isFirstResponder { resignFirstResponder() }
        #if DEBUG
        if ownUndo.groupingLevel > 0 { NSLog("[NibKeep] parked with an open undo group") }
        #endif
        keptSuspend()
        keptStamp = keptStampFiles.isEmpty ? nil : PreviewEdits.newest(keptStampFiles)
        host?.editor(self, didExit: exit, page: currentPageID)
    }

    /// Keep editors: its tab shows again. Remote handling resumes as on a return from the background.
    func unpark() {
        guard isParked, !didFinish else { return }
        isParked = false
        keptStamp = nil
        keptResume()
        setInputEnabled(true)
        reloadTabs()
        applyLightChrome(traitCollection.userInterfaceStyle == .light)
        if view.window != nil { EditorKeyboardHome.claim(self) }
        showPendingPlace()
    }

    var canStayKept: Bool {
        isParked && !isClosing && !didFinish && !evictsWithoutWrite && !keptGone
            && FileManager.default.fileExists(atPath: keptFile.path)
    }

    var keptFile: URL { url }
    var keptStampFiles: [URL] { [] }
    func setKeptHidden(_ hidden: Bool) {}

    var keptHasUnsavedWork: Bool { false }

    /// Kept kind editors were saved when left and stopped since: nothing of theirs is written again.
    func evictKept(itemGone: Bool) {
        evictsWithoutWrite = true
        keptCancelWork()
        teardown()
    }

    // Keep editors: subclass hooks.
    /// Stop remote handling and pending saves, as in the background.
    func keptSuspend() {}
    /// Start remote handling again and read what changed meanwhile, as on a return from the background.
    func keptResume() {}
    /// Evicted: cancel every pending save and read.
    func keptCancelWork() {}
    /// The document went away while kept (Markdown: deleted or moved outside).
    var keptGone: Bool { false }

    /// The kind `DocumentEditors.make` picked this editor for.
    var keptKind: String {
        let kind: DocumentKind = switch self {
        case is WhiteboardViewController: .whiteboard
        case is TextDocumentViewController: .textDocument
        case is StudySetViewController: .studySet
        case is MarkdownNoteViewController: .markdown
        default: .other("unknown")
        }
        return kind.rawValue
    }

    func teardown() {
        guard !didFinish else { return }
        didFinish = true
        setInputEnabled(false)
        guard !isClosing, !evictsWithoutWrite else { return }
        Task { [self] in
            await writePreview()
            try? await saveNow()
        }
    }

    func packageMoved() {
        guard let tab = host?.tabs.tab(tabID) else { return }
        let docs = url.deletingLastPathComponent()
        _ = docs
        // The tab's path is the library's; the package follows the move on the next library reload.
        if let store = (host as? EditorTabsController)?.store {
            packageDidMove(to: store.url(of: tab))
        }
    }

    // MARK: Tab menu

    func tabMenuItems() -> [UIMenuElement] {
        let tab = host?.tabs.tab(tabID)
        let location = TabInfo.location(folderPath: tab?.folderPath ?? "")
        var lastEdit = "Unknown"
        if let date = NotebookInfoReader.newestDate(in: url) {
            lastEdit = date.formatted(.relative(presentation: .named))
        }
        func info(_ title: String, _ value: String, _ id: String) -> UIAction {
            let action = UIAction(title: title, subtitle: value, attributes: .disabled) { _ in }
            action.accessibilityIdentifier = id
            return action
        }
        let infos = UIMenu(options: .displayInline, children: [
            info("Location", location, "tabMenu.location"),
            info("Last Edit", lastEdit, "tabMenu.lastEdit"),
        ])
        let rename = UIAction(title: "Rename", image: NibIcon.image("character.cursor.ibeam"),
                              attributes: canRename && !isClosing ? [] : .disabled) { [weak self] _ in self?.promptRename() }
        rename.accessibilityIdentifier = "tabMenu.rename"
        let move = UIAction(title: "Move to a Different Folder", image: NibIcon.image("move"),
                            attributes: isClosing ? .disabled : []) { [weak self] _ in
            guard let self else { return }
            host?.editorMoveNotebook(self)
        }
        move.accessibilityIdentifier = "tabMenu.move"
        let tags = UIAction(title: "Tags\u{2026}", image: NibIcon.image("number"), attributes: isClosing ? .disabled : []) { [weak self] _ in
            guard let self else { return }
            host?.editorEditTags(self)
        }
        tags.accessibilityIdentifier = "tabMenu.tags"
        let others = (host?.tabs.count ?? 1) > 1
        let closeOthers = UIAction(title: "Close Other Tabs", image: NibIcon.image("xmark.square"),
                                   attributes: others ? .destructive : [.destructive, .disabled]) { [weak self] _ in
            self?.host?.editorCloseOtherTabs()
        }
        closeOthers.accessibilityIdentifier = "tabMenu.closeOthers"
        return [UIMenu(title: tab?.title ?? "", options: .displayInline, children: [infos]),
                UIMenu(options: .displayInline, children: [rename] + extraTabMenuItems() + [move, tags, closeOthers])]
    }

    private func promptRename() {
        let alert = UIAlertController(title: "Rename", message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] field in
            field.text = self.flatMap { $0.host?.tabs.tab($0.tabID)?.title }
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
            field.returnKeyType = .done
            field.accessibilityIdentifier = "rename.field"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let save = UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            let name = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !name.isEmpty else { return }
            Task {
                do {
                    try await self.setDocumentTitle(name)
                } catch {
                    self.showError("The title could not be changed.")
                    return
                }
                if let message = await self.host?.editorRenamed(self, to: name) { self.showError(message) }
            }
        }
        alert.addAction(save)
        alert.preferredAction = save
        presentOnTop(alert)
    }

    // MARK: Presenting

    func presentOnTop(_ controller: UIViewController) {
        guard view.window != nil else { return }
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        // Nib's popovers open with their own quick motion; everything else as UIKit presents it.
        PopoverMotion.present(controller, on: top)
    }

    func showError(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentOnTop(alert)
    }

    /// The window's appearance.
    var chromeStyle: UIUserInterfaceStyle {
        view.window?.traitCollection.userInterfaceStyle == .light ? .light : .dark
    }
}

/// A save that must finish before a Mac window goes (`KindEditorController.saveBlocking`): `wait` runs the write off
/// the main thread and blocks for it at most `timeout`; `isSet` tells whether it succeeded.
nonisolated final class SaveFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }

    /// True when `write` finished within `timeout`.
    static func wait(timeout: TimeInterval, _ write: @escaping @Sendable () async -> Void) -> Bool {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await write()
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success
    }
}
