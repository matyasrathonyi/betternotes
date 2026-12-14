import UIKit
import os
import NibFormat
import NibEditing
import NibStore

/// Keep editors (`-NibKeepEditors YES`, off by default; rules in `KeptEditorPolicy`).
///
/// A tab switch or Home saves the editor being left exactly as its close saves, at the same moment, then keeps the
/// editor with its document open instead of closing it. Its view stays in the window, hidden (a switch back only shows
/// it again: moving a whole editor out of the window and back cost most of a switch). A kept editor:
/// - takes no input: not first responder, tab row and menus off, hidden views get no pointer, focus or accessibility;
/// - pauses its ink surfaces as if out of the window (no commit link, no prewarm);
/// - notebooks: keeps its session open and idle, merging remote changes as an open idle notebook does;
/// - whiteboards, text documents, notes: stopped as in the background (no presenter, no remote reads, no pending save);
///   on return, a file changed meanwhile means a new editor, else remote handling resumes as after the background.
/// Library operations that write a document or move the library first release the kept editors they touch, then run
/// only when no other package of those files is open in this app but the shown editors' (`LibraryStore.releaseKept`,
/// `OpenPackages`, `OperationGate`). A kept notebook whose save fails stays (pinned, see `KeptEditorPool`).
enum KeepEditors {
    static let isOn = UserDefaults.standard.bool(forKey: String(KeptEditorPolicy.argument.dropFirst()))

    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    static var limit: Int { KeptEditorPolicy.limit(isPhone: isPhone) }

    static var memoryIsLow: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        KeptEditorPolicy.isLow(available: UInt64(os_proc_available_memory()))
        #endif
    }

    static func log(_ text: @autoclosure () -> String) {
        #if DEBUG
        NSLog("[NibKeep] %@", text())
        #endif
    }
}

/// Keep editors: a library operation found notebooks it must not run beside (`LibraryStore.releaseKept`): nothing was
/// changed. Each group names its notebooks.
struct KeptNotebookBusy: LocalizedError {
    /// Kept with work that could not be saved (pinned): the user opens them to save or discard.
    var unsaved: [String] = []
    /// Orphans: their session went (window closed) and their save keeps failing; opening one offers Stop Saving.
    var orphans: [String] = []
    /// Open elsewhere (another window's editor, a notebook opening, a library job's own package).
    var busy: [String] = []

    var isEmpty: Bool { unsaved.isEmpty && orphans.isEmpty && busy.isEmpty }

    static func names(_ titles: [String]) -> String {
        titles.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
    }

    var errorDescription: String? {
        var parts: [String] = []
        if !unsaved.isEmpty {
            parts.append("\(Self.names(unsaved)) could not be saved and \(unsaved.count == 1 ? "stays" : "stay") open in \(unsaved.count == 1 ? "its tab" : "their tabs"). Open \(unsaved.count == 1 ? "it" : "them") to save or discard the changes.")
        }
        if !orphans.isEmpty {
            parts.append("\(Self.names(orphans)) could not be saved after \(orphans.count == 1 ? "its" : "their") window closed. Open \(orphans.count == 1 ? "it" : "them") to stop that save.")
        }
        if !busy.isEmpty {
            parts.append("\(Self.names(busy)) \(busy.count == 1 ? "is" : "are") open or saving.")
        }
        if parts.isEmpty { parts.append("A notebook is open or saving.") }
        return parts.joined(separator: " ") + " Nothing was changed."
    }
}

/// Keep editors: why an editor's open of a notebook was refused (`EditorViewController.openAhead`): a second session
/// would write beside a package already open on it in this app.
struct NotebookHeldOpen: LocalizedError {
    enum Reason { case unsaved, orphan, busy }
    let title: String
    let reason: Reason

    var errorDescription: String? {
        let name = "\u{201C}\(title)\u{201D}"
        return switch reason {
        case .unsaved:
            "\(name) has changes that could not be saved and is open in one of your tabs. Open that tab to save or discard them."
        case .orphan:
            "\(name) could not be saved after its window closed, and the app keeps trying. Stop that save to open it? \(KeptEditorPool.stopSavingTerms)"
        case .busy:
            "\(name) is open or being read elsewhere in this app. Try again in a moment."
        }
    }
}

/// The window's tab container, which holds the kept editors' hidden views while it is up.
@MainActor
protocol KeptEditorHost: AnyObject {
    /// The pool lets `editor` go: its view and controller leave the container.
    func keptEditorLeaves(_ editor: any TabDocumentEditor)
    /// The sessions (`OpenPackages` holders) of the editors shown now (not kept ones): library operations may run
    /// beside them, as they did before Keep editors.
    var shownHolders: Set<ObjectIdentifier> { get }
}

/// One window's kept editors (on its `EditorSeam`: the tab container is made again for each presentation, so Home
/// would lose them there).
///
/// Pinned: a kept notebook with work that is not saved (`keptHasUnsavedWork`: a save after a remote merge failed while
/// it was hidden). Nothing lets it go on its own: no limit, cap, memory warning, background trim, tab change or library
/// operation. The user is told when its save fails (`needsAttention`); a library operation on it is refused naming it;
/// its tab cannot close while it is pinned (the tab comes back, and the user is told). The way out is the editor's own
/// close (Not Saved: Try Again, Keep Editing, Discard). Only its window closing takes it, as it takes a shown editor
/// (save, then autosave keeps retrying; its unsaved ink in Recovered; an open of it then offers Stop Saving).
final class KeptEditorPool {
    private struct Kept {
        let editor: any TabDocumentEditor
        let entry: KeptEditorPolicy.Entry
        /// The tab when it was left (title for messages, and the tab to bring back while pinned).
        let tab: DocumentTab
        /// When it was left, across all windows (the cap across windows evicts the oldest).
        let order: UInt64
        var isPinned: Bool { editor.keptHasUnsavedWork }
    }

    /// Most recently left first.
    private var kept: [Kept] = []
    /// Pinned editors whose tab names another document now, told once.
    private var toldStale: Set<ObjectIdentifier> = []
    /// Removed in deinit (nonisolated; `NotificationCenter.removeObserver` may be called from any thread).
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    /// The window closed or its library went away: nothing is kept any more.
    private var isClosed = false
    weak var host: KeptEditorHost?
    /// The window's scene: its disconnect (window closed, iPad scene discarded) closes the pool.
    weak var scene: UIScene?
    /// The window's tabs (set by `EditorSeam`): a pinned editor's closed tab comes back through it.
    var restoreTab: ((DocumentTab) -> Void)?

    private static let pools = NSHashTable<KeptEditorPool>.weakObjects()
    private static var nextOrder: UInt64 = 0

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.evictAll("memory warning") }
        })
        observers.append(center.addObserver(forName: UIScene.didDisconnectNotification, object: nil,
                                            queue: .main) { [weak self] note in
            let gone = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let scene = self.scene, gone == ObjectIdentifier(scene) else { return }
                self.close("scene disconnected")
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The closes run with the app in the background: the system is asked for the time to finish them.
                let closing = self.trim(to: KeptEditorPolicy.keptInBackground, "background")
                guard !closing.isEmpty else { return }
                let task = UIApplication.shared.beginBackgroundTask(withName: "Close kept notebooks")
                Task {
                    for file in closing { _ = await ClosingPackages.shared.waitUntilClosed(file) }
                    UIApplication.shared.endBackgroundTask(task)
                }
            }
        })
        Self.pools.add(self)
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    var count: Int { kept.count }
    var isEmpty: Bool { kept.isEmpty }

    func contains(_ tabID: String) -> Bool { kept.contains { $0.entry.tabID == tabID } }

    func holds(_ editor: any TabDocumentEditor) -> Bool { kept.contains { $0.editor === editor } }

    /// Keeps a parked editor (its view hidden by the container, or out of any window after Home). Not kept (evicted at
    /// once): not parked, the window closed, or memory is low.
    func keep(_ editor: any TabDocumentEditor, tab: DocumentTab) {
        if let i = kept.firstIndex(where: { $0.entry.tabID == tab.id }), kept[i].editor !== editor {
            // A pinned one is never replaced: the new editor (saved, clean) goes instead.
            if kept[i].isPinned { return release(editor) }
            evict(kept.remove(at: i), "replaced")
        } else if let i = kept.firstIndex(where: { $0.editor === editor }) {
            kept.remove(at: i)
        }
        guard editor.canStayKept, !isClosed else {
            KeepEditors.log("not kept \(tab.id): \(isClosed ? "window closed" : "not parked")")
            return release(editor)
        }
        if KeepEditors.memoryIsLow {
            evictAll("memory low")
            KeepEditors.log("not kept (memory low): \(tab.id)")
            return release(editor)
        }
        let kind = editor.keptKind
        let entry = KeptEditorPolicy.Entry(tabID: tab.id, path: tab.path, notebookID: tab.notebookID, kind: kind,
                                           weight: KeptEditorPolicy.weight(kind: kind))
        Self.nextOrder &+= 1
        kept.insert(Kept(editor: editor, entry: entry, tab: tab, order: Self.nextOrder), at: 0)
        KeepEditors.log("kept \(kind) \(tab.id) (\(kept.count))")
        KeptEditorProbe.note(kept: true)
        applyLimit()
        Self.applyGlobalCap()
    }

    /// The kept editor of `tab`, taken out of the pool, when it may show `tab` again: the same document (path, id,
    /// kind of `url` now), the same page, still parked with its file in place, and (kind editors) the file unchanged
    /// since it was left. One that may not is evicted and the tab gets a new editor. A pinned one is always taken while
    /// it names the same document (its page aside): it is the only place its unsaved work can be saved.
    func take(_ tab: DocumentTab, url: URL) -> (any TabDocumentEditor)? {
        guard let i = kept.firstIndex(where: { $0.entry.tabID == tab.id }) else { return nil }
        let k = kept[i]
        let e = k.editor
        let now = KeptEditorPolicy.Tab(id: tab.id, path: tab.path, notebookID: tab.notebookID,
                                       kind: DocumentKind.of(package: url).rawValue)
        let same = KeptEditorPolicy.matches(k.entry, now)
        if k.isPinned, e.isParked {
            // The same notebook also after a rename or move elsewhere (the tab's path follows, its id stays).
            guard same || Self.sameNotebook(k, tab) else {
                // Its tab names another document now: it stays pinned, the tab opens anew.
                return nil
            }
            kept.remove(at: i)
            KeepEditors.log("took pinned \(tab.id)")
            KeptEditorProbe.note(took: true)
            return e
        }
        kept.remove(at: i)
        guard same, k.tab.page == tab.page else {
            evict(k, "changed under its tab")
            return nil
        }
        guard e.canStayKept else {
            evict(k, "document gone or editor closed")
            return nil
        }
        if let stamp = e.keptStamp, PreviewEdits.newest(e.keptStampFiles) != stamp {
            evict(k, "file changed while kept")
            return nil
        }
        KeepEditors.log("took \(k.entry.kind) \(tab.id)")
        KeptEditorProbe.note(took: true)
        return e
    }

    /// The window's tabs changed: editors whose tab closed or now names another document go. A pinned one stays, and
    /// its tab comes back (the user is told why).
    func tabsChanged(_ tabs: DocumentTabs) {
        guard KeepEditors.isOn, !kept.isEmpty else { return }
        let now = tabs.tabs.map { KeptEditorPolicy.Tab(id: $0.id, path: $0.path, notebookID: $0.notebookID) }
        for id in KeptEditorPolicy.stale(kept.map(\.entry), tabs: now) {
            guard let k = kept.first(where: { $0.entry.tabID == id }) else { continue }
            if k.isPinned {
                let tab = tabs.tab(id)
                // Renamed or moved elsewhere: the same notebook, still reachable through its tab.
                if let tab, Self.sameNotebook(k, tab) { continue }
                keepTabOpen(k, closed: tab == nil)
            } else {
                evict(tabID: id, "tab changed")
            }
        }
    }

    /// The tab names the pinned editor's notebook (by its id: a rename or move elsewhere changes the tab's path).
    private static func sameNotebook(_ k: Kept, _ tab: DocumentTab) -> Bool {
        guard let id = k.entry.notebookID else { return false }
        return tab.notebookID == id
    }

    /// The tabs of pinned editors: the library keeps them when it reconciles (also when their notebook went away
    /// elsewhere: the editor is the only place its unsaved work is).
    var pinnedTabIDs: Set<String> { Set(kept.filter(\.isPinned).map(\.entry.tabID)) }

    /// A pinned editor's tab closed (or names another document now): its tab comes back, after this change, and the
    /// user is told (once per editor and reason). Nothing of its work is dropped.
    private func keepTabOpen(_ k: Kept, closed: Bool) {
        let tab = k.tab
        let id = ObjectIdentifier(k.editor)
        let told = toldStale.contains(id)
        guard closed || !told else { return }
        toldStale.insert(id)
        Task { @MainActor [weak self] in
            guard let self, self.holds(k.editor) else { return }
            if closed { self.restoreTab?(tab) }
            guard !told else { return }
            Self.tell(title: "Notebook Not Saved",
                      message: "\u{201C}\(tab.title)\u{201D} could not be saved, so its tab stays open. Open it to save or discard the changes.")
        }
    }

    /// A library operation (rename, move, trash, lock, convert, bookmarks, storage switch) needs the files inside
    /// `items` (documents or folders; nil: every kept editor). Kind editors and clean notebooks go at once, notebooks
    /// through their teardown's close, registered in `ClosingPackages` (the caller waits for those). Pinned notebooks
    /// stay: their titles come back, and the operation is refused.
    func releaseForOperation(items: [URL]?, _ reason: String = "library operation") -> [Pinned] {
        let keys = items?.map(ClosingPackages.key)
        var pinned: [Pinned] = []
        for k in kept {
            let file = ClosingPackages.key(k.editor.keptFile)
            guard keys.map({ $0.contains { OpenPackages.isInside(file, item: $0) } }) ?? true else { continue }
            if k.isPinned { pinned.append(Pinned(title: k.tab.title, key: file)) } else { evict(tabID: k.entry.tabID, reason) }
        }
        return pinned
    }

    /// A pinned kept notebook an operation found: its tab's title and its file (`ClosingPackages.key`).
    struct Pinned {
        let title: String
        let key: String
    }

    /// `releaseForOperation` in every window for one document or folder (an export, an editor's open of the notebook).
    /// Returns the titles of the pinned ones (they stay).
    @discardableResult
    static func releaseEverywhere(file url: URL) -> [String] {
        guard KeepEditors.isOn else { return [] }
        return pools.allObjects.flatMap { $0.releaseForOperation(items: [url]).map(\.title) }
    }

    /// The sessions of the editors shown now, in every window (`KeptEditorHost.shownHolders`).
    static var shownHolders: Set<ObjectIdentifier> {
        pools.allObjects.reduce(into: Set<ObjectIdentifier>()) { $0.formUnion($1.host?.shownHolders ?? []) }
    }

    /// Releases the kept editors of the item at `url` (a document, or a folder: everything in it), at once, pinned ones
    /// aside. Notebooks close through their teardown, registered as closes (`ClosingPackages`): the returned files are
    /// the ones a caller that writes or moves them waits for (`waitUntilClosed`). Kind editors write nothing.
    @discardableResult
    func evict(item url: URL, _ reason: String = "released") -> [URL] {
        let item = ClosingPackages.key(url)
        var closing: [URL] = []
        KeepEditors.log("release item \(item): " + kept.map { "\(ClosingPackages.key($0.editor.keptFile))\($0.isPinned ? " pinned" : "")" }.joined(separator: ", "))
        for k in kept where !k.isPinned && OpenPackages.isInside(ClosingPackages.key(k.editor.keptFile), item: item) {
            if k.entry.kind == DocumentKind.notebook.rawValue { closing.append(k.editor.keptFile) }
            evict(tabID: k.entry.tabID, reason)
        }
        return closing
    }

    /// Releases every kept editor but the pinned ones; returns the notebook files closing (see `evict(item:)`).
    @discardableResult
    func releaseAll(_ reason: String) -> [URL] {
        let files = kept.filter { !$0.isPinned && $0.entry.kind == DocumentKind.notebook.rawValue }.map(\.editor.keptFile)
        evictAll(reason)
        return files
    }

    /// The titles of the pinned editors (work not saved).
    var pinnedTitles: [String] { kept.filter(\.isPinned).map(\.tab.title) }

    /// The window closed (or its library went away): everything goes, pinned editors too (as a shown editor goes with
    /// its window: its save, then autosave keeps retrying, its unsaved ink in Recovered), and nothing is kept from now.
    func close(_ reason: String) {
        isClosed = true
        let all = kept
        kept = []
        for k in all { evict(k, reason) }
    }

    /// Every kept editor but the pinned ones goes.
    func evictAll(_ reason: String) {
        for k in kept where !k.isPinned { evict(tabID: k.entry.tabID, reason) }
    }

    /// Keeps only the `n` most recently left (pinned ones stay, and do not count). Returns the notebook files closing.
    @discardableResult
    private func trim(to n: Int, _ reason: String) -> [URL] {
        let free = kept.filter { !$0.isPinned }
        var closing: [URL] = []
        for k in free.dropFirst(n) {
            if k.entry.kind == DocumentKind.notebook.rawValue { closing.append(k.editor.keptFile) }
            evict(tabID: k.entry.tabID, reason)
        }
        return closing
    }

    /// The window's limit, pinned editors aside.
    private func applyLimit() {
        let free = kept.filter { !$0.isPinned }
        for id in KeptEditorPolicy.overLimit(free.map(\.entry), limit: KeepEditors.limit) { evict(tabID: id, "over limit") }
    }

    /// All windows together keep at most `KeptEditorPolicy.globalLimit`; the least recently left go first. Pinned
    /// editors stay, and do not count.
    private static func applyGlobalCap() {
        let all = pools.allObjects.flatMap { pool in pool.kept.filter { !$0.isPinned }.map { (pool, $0) } }
            .sorted { $0.1.order > $1.1.order }
        let over = Set(KeptEditorPolicy.overLimit(all.map(\.1.entry),
                                                  limit: KeptEditorPolicy.globalLimit(isPhone: KeepEditors.isPhone)))
        for (pool, k) in all where over.contains(k.entry.tabID) { pool.evict(tabID: k.entry.tabID, "over the limit of all windows") }
    }

    private func evict(tabID: String, _ reason: String) {
        guard let i = kept.firstIndex(where: { $0.entry.tabID == tabID }) else { return }
        evict(kept.remove(at: i), reason)
    }

    /// Closes the kept editor through its teardown. A notebook writes only while its package is still at its file
    /// (`keptFile` follows moves); kind editors never write here (saved when left, stopped since).
    private func evict(_ k: Kept, _ reason: String) {
        let gone = !FileManager.default.fileExists(atPath: k.editor.keptFile.path)
        KeepEditors.log("evicted \(k.entry.kind) \(k.entry.tabID): \(reason)\(gone ? ", file gone" : "")")
        KeptEditorProbe.note(evicted: reason)
        host?.keptEditorLeaves(k.editor)
        k.editor.evictKept(itemGone: gone)
    }

    /// An editor that is not kept after all: closed as an eviction would.
    private func release(_ editor: any TabDocumentEditor) {
        host?.keptEditorLeaves(editor)
        editor.evictKept(itemGone: !FileManager.default.fileExists(atPath: editor.keptFile.path))
    }

    // MARK: The user sees it

    /// A kept notebook's save failed while it was hidden (`EditorViewController.statusChanged`): it is pinned from now
    /// (`keptHasUnsavedWork`), and the user is told, with the way to it.
    /// `shown`: whether the alert got on screen (false: the caller asks again at the next failure).
    static func needsAttention(_ editor: any TabDocumentEditor, shown: @escaping (Bool) -> Void) {
        guard let pool = pools.allObjects.first(where: { $0.holds(editor) }),
              let k = pool.kept.first(where: { $0.editor === editor }) else { return shown(false) }
        tell(title: "Notebook Not Saved",
             message: "\u{201C}\(k.tab.title)\u{201D} could not be saved. Its tab stays open; open it to save or discard the changes.",
             shown: shown)
    }

    /// What Stop Saving does, said before the user chooses it (`NotebookPackage.stopSaving`).
    nonisolated static let stopSavingTerms = "Stop Saving first writes a copy of its unsaved ink to Recovered on this device, and stops "
        + "only if that copy could be written. Page changes that were not saved (pages added, deleted or moved) are dropped."

    /// The way out of an orphan (`OpenPackages.orphans`): the user chose Stop Saving (`NotebookPackage.stopSaving`).
    /// Returns the titles whose copy could not be written: those stay open and keep trying. The user is told the outcome.
    @discardableResult
    static func stopOrphans(inside url: URL) async -> [String] {
        var failed: [String] = [], dropped: [String] = []
        var copies = 0
        for package in OpenPackages.shared.orphans(inside: url) {
            let title = await package.url.deletingPathExtension().lastPathComponent
            switch await package.stopSaving() {
            case .notCopied: failed.append(title)
            case .stopped(let urls, let droppedPageChanges):
                copies += urls.count
                if droppedPageChanges { dropped.append(title) }
            }
        }
        var parts: [String] = []
        if !failed.isEmpty {
            parts.append("The copy of \(KeptNotebookBusy.names(failed)) could not be written (the device may be full, or "
                         + "a locked notebook may need unlocking first), so nothing was stopped and the app keeps trying to save.")
        }
        if copies > 0 { parts.append("\(copies == 1 ? "1 page" : "\(copies) pages") of unsaved ink went to Recovered on this device.") }
        if !dropped.isEmpty { parts.append("Unsaved page changes of \(KeptNotebookBusy.names(dropped)) were dropped.") }
        if !parts.isEmpty { tell(title: failed.isEmpty ? "Saving Stopped" : "Notebook Not Saved", message: parts.joined(separator: " ")) }
        return failed
    }

    /// The Apple Account change waits for orphans inside `url` (`StorageSetup.identityChanged`): the user is asked
    /// whether to stop their saves (`stopOrphans`), which lets the change go on. `done` runs when the alert is answered
    /// (true, either answer) or could not be shown (false).
    static func offerStopSaving(_ titles: [String], inside url: URL, done: @escaping (Bool) -> Void) {
        let one = titles.count == 1
        let message = "\(KeptNotebookBusy.names(titles)) could not be saved after \(one ? "its" : "their") window closed, and "
            + "the app keeps trying. The iCloud change waits for \(one ? "it" : "them"). Stop that save? " + stopSavingTerms
        let alert = UIAlertController(title: "Notebook Not Saved", message: message, preferredStyle: .alert)
        // `done(true)`: answered (either way); `done(false)`: never on screen.
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel) { _ in done(true) })
        alert.addAction(UIAlertAction(title: "Stop Saving", style: .destructive) { _ in
            Task {
                await stopOrphans(inside: url)
                done(true)
            }
        })
        present(alert, shown: { shown in if !shown { done(false) } })
    }

    /// An alert on top of the active window (the library or an editor). `shown` says whether it is on screen.
    /// `dismissed`: its OK was tapped.
    static func tell(title: String, message: String, shown: ((Bool) -> Void)? = nil, dismissed: (() -> Void)? = nil) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in dismissed?() })
        present(alert, shown: shown)
    }

    /// Presents on top of the active window, waiting while a presentation or dismissal runs (an alert presented then
    /// is refused by UIKit without a word): tried again every 0.3 s for up to 15 s. `shown`: whether it got on screen.
    private static func present(_ alert: UIAlertController, attempt: Int = 0, shown: ((Bool) -> Void)? = nil) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.filter { $0.activationState == .foregroundActive }.flatMap(\.windows).first { $0.isKeyWindow }
            ?? scenes.flatMap(\.windows).first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        let busy = top.map { $0.isBeingPresented || $0.isBeingDismissed || $0.transitionCoordinator != nil
            || $0.viewIfLoaded?.window == nil } ?? true
        guard let top, !busy else {
            guard attempt < 50 else { shown?(false); return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                present(alert, attempt: attempt + 1, shown: shown)
            }
            return
        }
        var answered = false
        top.present(alert, animated: true) {
            answered = true
            shown?(alert.presentingViewController != nil)
        }
        // A presentation UIKit refused never calls back: not shown, after 2 s.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if !answered, alert.presentingViewController == nil {
                answered = true
                shown?(false)
            }
        }
    }
}

/// UI tests (`-NibKeepProbe`, DEBUG): what the pools did, as the value of the element `debug.keptEditors`
/// ("kept=3;took=2;evicted=1;reasons=tab changed;held=1").
@MainActor
enum KeptEditorProbe {
    #if DEBUG
    static let isOn = ProcessInfo.processInfo.arguments.contains("-NibKeepProbe")
    #else
    static let isOn = false
    #endif
    private static var kept = 0, took = 0, evicted = 0
    private static var reasons: [String] = []
    private static let element: UIView = {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        v.isUserInteractionEnabled = false
        v.isAccessibilityElement = true
        v.accessibilityIdentifier = "debug.keptEditors"
        v.alpha = 0.02
        return v
    }()

    /// `release`: what the button `debug.releaseLastTab` does (a kind switch's `EditorSeam.releaseItem` of the window's
    /// last tab).
    static func attach(to view: UIView, release: @escaping () -> Void) {
        guard isOn else { return }
        view.addSubview(element)
        let button = UIButton(type: .system, primaryAction: UIAction { _ in release() })
        // Below the status bar, which takes the touches at the top edge (XCUITest found no hit point there).
        button.frame = CGRect(x: 0, y: 200, width: 12, height: 12)
        button.alpha = 0.02
        button.accessibilityIdentifier = "debug.releaseLastTab"
        view.addSubview(button)
        releaseButton = button
        releaseAction = release
        publish()
    }

    private static weak var releaseButton: UIButton?
    private static var releaseAction: (() -> Void)?
    /// `-NibKeepProbeRelease`: the release runs by itself once, 0.5 s after the first kept editor (XCUITest's taps never
    /// reached the near-transparent probe button).
    private static let releasesOnce = ProcessInfo.processInfo.arguments.contains("-NibKeepProbeRelease")
    private static var released = false

    static func keepOnTop() {
        guard isOn else { return }
        element.superview?.bringSubviewToFront(element)
        if let b = releaseButton { b.superview?.bringSubviewToFront(b) }
    }

    static func note(kept: Bool = false, took: Bool = false, evicted reason: String? = nil) {
        guard isOn else { return }
        if kept, releasesOnce, !released {
            released = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                releaseAction?()
            }
        }
        if kept { self.kept += 1 }
        if took { self.took += 1 }
        if let reason { evicted += 1; reasons.append(reason) }
        publish()
    }

    private static func publish() {
        element.accessibilityValue = "kept=\(kept);took=\(took);evicted=\(evicted);reasons=\(reasons.joined(separator: ","))"
    }
}
