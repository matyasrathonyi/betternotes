import UIKit
import SwiftUI
import NibFormat

/// Add Lock (or Remove Lock) for the notebook open in the editor. Locking
/// rewrites every file of the package under one coordinated write, which must not race the live
/// session's autosave, file presenter and lazily opened PDFs. So the flow is: the usual lock sheet
/// (password or Face ID, or the first-time setup), then the editor saves and closes through its
/// safe exit, the package is locked, its key stays in memory because the tab is still there, and
/// the notebook opens again at the same page. A failed save stops before anything is locked.
@MainActor
enum OpenNotebookLock {
    /// The editor that asked, so `LibraryStore.lock` can close it (only that one; a notebook shown
    /// in another window's editor is still refused with a message).
    private static weak var editor: EditorViewController?
    /// Set when the flow closed the sheet and the editor itself; the sheet then must not call its
    /// own dismiss (it would act on the reopened editor's presentation).
    private static var closedLive = false

    /// True once after `closeEditor` ran: the caller skips its sheet's dismiss.
    static func takeClosedLive() -> Bool {
        defer { closedLive = false }
        return closedLive
    }

    /// The More panel's row (one hook line in `EditorViewController+More.swift`). Nil when the
    /// editor is not in a library window (no store).
    static func row(_ editor: EditorViewController) -> PanelRow? {
        guard let (store, seam) = context(editor), let item = item(editor, store: store, seam: seam) else { return nil }
        let locked = item.info?.locked == true
        return PanelRow(id: locked ? "removeLock" : "addLock", title: locked ? "Remove Lock" : "Lock",
                        image: NibIcon.image(locked ? "lock.open" : "lock"),
                        isEnabled: !editor.isClosing) { [weak editor] in
            guard let editor else { return }
            start(editor, removing: locked)
        }
    }

    /// Settings > Editor > This Notebook's lock row, for the editor's notebook. Nil when the editor is not in a
    /// library window (no store).
    static func settingsControl(_ editor: EditorViewController) -> NotebookLockControl? {
        guard let (store, seam) = context(editor), let item = item(editor, store: store, seam: seam) else { return nil }
        let locked = item.info?.locked == true
        return NotebookLockControl(locked: locked, isEnabled: !editor.isClosing) { [weak editor] in
            guard let editor else { return }
            // The lock sheet goes over the editor, as from the old More menu, not stacked on the Settings sheet:
            // there it took Settings' height and the keyboard pushed its Set Up bar above the sheet's visible top,
            // where taps miss it (on the Mac). Settings closes first; locking closes the editor anyway.
            guard let settings = editor.presentedViewController, !settings.isBeingDismissed else {
                start(editor, removing: locked)
                return
            }
            settings.dismiss(animated: true) { [weak editor] in
                guard let editor, !editor.isClosing else { return }
                start(editor, removing: locked)
            }
        }
    }

    /// Opens the lock sheet over the editor.
    static func start(_ editor: EditorViewController, removing: Bool) {
        guard let (store, seam) = context(editor), let item = item(editor, store: store, seam: seam) else { return }
        self.editor = editor
        if removing {
            // The library's Remove Lock prompt, presented over the editor (the library window's
            // own unlock sheet sits under the editor's cover).
            let request = UnlockRequest(
                target: .notebook(item.url), title: "Remove Lock",
                message: "Enter your password to remove the lock from \u{201C}\(item.title)\u{201D}. It will be stored unencrypted on this device again.",
                actionTitle: "Remove Lock") { _ in
                    Task {
                        let message = await store.removeLock(item)
                        _ = takeClosedLive()  // the unlock sheet dismissed itself already
                        if let message { store.errorMessage = message }
                    }
                }
            let sheet = UIHostingController(rootView: UnlockSheet(store: store, request: request))
            sheet.modalPresentationStyle = .formSheet
            top(of: editor).present(sheet, animated: true)
            return
        }
        let sheet = UIHostingController(rootView: DocumentLockSheet(store: store, item: item))
        sheet.modalPresentationStyle = .formSheet
        sheet.sizingOptions = [.preferredContentSize]
        top(of: editor).present(sheet, animated: true)
    }

    /// Closes the editor showing `url` through its safe exit (it saves first). Returns false when
    /// no registered editor shows it or the save failed (the editor then stays with its sheet).
    static func closeEditor(showing url: URL, in seam: EditorSeam) async -> Bool {
        guard let editor, editor.notebookURL.standardizedFileURL == url.standardizedFileURL,
              editor.view.window != nil else { return false }
        // The lock sheet goes first, fully (an editor cover closing under a sheet that is still
        // animating left the reopened editor dimmed).
        if let presented = editor.presentedViewController {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                presented.dismiss(animated: true) { done.resume() }
            }
        }
        closedLive = true
        // Keep editors: this close must really close (the files are converted next).
        let tabs = editor.host as? EditorTabsController
        tabs?.closesNextExit = true
        editor.requestExit(.home)
        let deadline = ContinuousClock.now + .seconds(20)
        while seam.showsEditor && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !seam.showsEditor else {
            // Its save failed and it stays (Keep Editing): its later exits keep it again as usual.
            tabs?.closesNextExit = false
            self.editor = nil
            return false
        }
        // The full-screen cover must be gone before the notebook opens again: flipping the cover
        // back on during its dismissal kept the old, closed editor on screen (chrome disabled).
        weak var closed = editor
        self.editor = nil
        let gone = ContinuousClock.now + .seconds(5)
        while closed?.view.window != nil && ContinuousClock.now < gone {
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(150))
        return true
    }

    // MARK: Helpers

    private static func context(_ editor: EditorViewController) -> (LibraryStore, EditorSeam)? {
        guard let host = editor.host as? EditorTabsController else { return nil }
        return (host.store, host.seam)
    }

    private static func item(_ editor: EditorViewController, store: LibraryStore, seam: EditorSeam) -> LibraryItem? {
        guard let tab = seam.tabs.tab(editor.tabID), let item = store.item(for: tab), item.isNotebook else { return nil }
        return item
    }

    private static func top(of vc: UIViewController) -> UIViewController {
        var top = vc
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
