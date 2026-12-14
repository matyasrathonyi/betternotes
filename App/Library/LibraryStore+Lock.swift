import CryptoKit
import SwiftUI
import NibFormat
import NibStore
import NibEditing

/// Document lock in the library: lock and remove lock, the unlock gate in
/// front of everything that reads a locked notebook, and relocking. A locked notebook stays
/// unlocked (its key in memory) while a tab in some window shows it, and locks again when its
/// last tab closes or the app restarts.
extension LibraryStore {
    var lockedNotebooks: [LibraryItem] { items.filter { $0.isNotebook && $0.info?.locked == true } }

    /// Runs `action` at once when the notebook is not locked or already unlocked; otherwise asks for
    /// Face ID or the password in `seam`'s window first.
    func withUnlocked(_ url: URL, title: String, in seam: EditorSeam, message: String,
                      actionTitle: String = "Unlock", _ action: @escaping () -> Void) {
        guard PackageFiles.needsUnlock(url) else { return action() }
        seam.unlockRequest = UnlockRequest(target: .notebook(url), title: "\u{201C}\(title)\u{201D} Is Locked",
                                           message: message, actionTitle: actionTitle) { _ in action() }
    }

    func withUnlocked(_ items: [LibraryItem], in seam: EditorSeam, message: String, _ action: @escaping () -> Void) {
        guard let first = items.first(where: { PackageFiles.needsUnlock($0.url) }) else { return action() }
        withUnlocked(first.url, title: first.title, in: seam, message: message) { [weak self] in
            self?.withUnlocked(items, in: seam, message: message, action)
        }
    }

    /// Notebooks with a tab in some window, by lock id: their keys stay in memory.
    private var lockIDsInTabs: Set<String> {
        var ids = Set<String>()
        for seam in liveSeams {
            for tab in seam.tabs.tabs {
                if let info = LockInfo.read(package: url(of: tab)) { ids.insert(info.lockID) }
            }
        }
        return ids
    }

    /// Locks again every unlocked notebook that no tab shows.
    func relockUnused() {
        let keep = lockIDsInTabs
        for id in PackageKeyRing.shared.unlockedIDs where !keep.contains(id) {
            PackageKeyRing.shared.remove(id)
        }
    }

    /// Restored tabs of locked notebooks are dropped at launch: their keys are gone with the last
    /// session, and a locked notebook never reopens without Face ID or the password.
    func dropLockedTabs(_ tabs: inout DocumentTabs) {
        tabs.removeAll { PackageFiles.needsUnlock(url(of: $0)) }
    }

    private func isOpenInATab(_ item: LibraryItem) -> Bool {
        owner(notebookID: item.notebookID, path: item.entry.relativePath, except: nil) != nil
    }

    /// A window whose editor shows this notebook right now (the one live session). A tab that is
    /// not active has no session, so it does not stop a lock.
    private func liveEditorSeam(for item: LibraryItem) -> EditorSeam? {
        liveSeams.first { seam in
            guard seam.showsEditor, let active = seam.tabs.active,
                  let tab = seam.tabs.tab(notebookID: item.notebookID, path: item.entry.relativePath) else { return false }
            return active.id == tab.id
        }
    }

    /// A notebook open in the editor that asked (More > Add Lock) is saved and closed
    /// first, then opened again once the files are converted. Returns the window to reopen it in,
    /// or an error message.
    private func closeLiveEditor(_ item: LibraryItem, verb: String) async -> (EditorSeam?, String?) {
        guard let seam = liveEditorSeam(for: item) else { return (nil, nil) }
        guard await OpenNotebookLock.closeEditor(showing: item.url, in: seam) else {
            return (nil, "\u{201C}\(item.title)\u{201D} is open in another window or could not be saved. Close it there, then \(verb).")
        }
        return (seam, nil)
    }

    /// Encrypts the notebook. Returns an error message, nil on success.
    func lock(_ item: LibraryItem, libraryKey: SymmetricKey) async -> String? {
        guard item.isNotebook, let master = DocumentLockCenter.shared.master else { return "Set up a password first." }
        guard await releaseKept([item], hold: false) != nil else { return keptRefusal }
        let (reopen, refusal) = await closeLiveEditor(item, verb: "lock it")
        if let refusal { return refusal }
        // The files are converted next: no package of it may stay open, a shown editor's neither, and it stays held
        // until the conversion ends (the hold ends before the reopen: defers run last first).
        guard let hold = await releaseKept([item], allowShown: false) else { return keptRefusal }
        defer { if let reopen { open(url: item.url, in: reopen) } }
        defer { hold.end() }
        let url = item.url
        do {
            if root.mode == .iCloud { try await CloudDownload.ensureDownloaded(url) }
            let info = try await DocumentLock.lock(url, libraryKey: libraryKey, master: master)
            let support = root.support
            let root = self.root
            await Task.detached(priority: .userInitiated) {
                DocumentLock.protectDerivedData(
                    notebookID: info.notebookID, package: url, root: root,
                    searchIndexFolders: [support.appending(path: "SearchIndex", directoryHint: .isDirectory)],
                    contentCaches: [support.appending(path: "Handwriting", directoryHint: .isDirectory)])
            }.value
            PackageKeyRing.shared.remove(info.lockID)
            // A tab still shows it (the editor that asked, or a tab not open now): it stays
            // unlocked for this session, as a notebook unlocked to open does.
            if isOpenInATab(item) { _ = try? DocumentLock.unlock(url, libraryKey: libraryKey) }
            await searchEngine.clearMemory()
            LibraryCoverCache.shared.forget(notebookID: info.notebookID)
            await reload()
            return nil
        } catch {
            await reload()
            return DocumentLockCenter.message(for: error)
        }
    }

    /// Decrypts the notebook (it must be unlocked). Returns an error message, nil on success.
    func removeLock(_ item: LibraryItem) async -> String? {
        guard await releaseKept([item], hold: false) != nil else { return keptRefusal }
        let (reopen, refusal) = await closeLiveEditor(item, verb: "remove the lock")
        if let refusal { return refusal }
        guard let hold = await releaseKept([item], allowShown: false) else { return keptRefusal }
        defer { if let reopen { open(url: item.url, in: reopen) } }
        defer { hold.end() }
        do {
            if root.mode == .iCloud { try await CloudDownload.ensureDownloaded(item.url) }
            try await DocumentLock.removeLock(item.url)
            await reload()
            return nil
        } catch {
            await reload()
            return DocumentLockCenter.message(for: error)
        }
    }

    /// After a password or recovery key change: every notebook locked with this device's library
    /// key gets the new wraps in its lock.json. Returns how many could not be updated.
    @discardableResult
    func rewrapLockedNotebooks() async -> Int {
        guard let master = DocumentLockCenter.shared.master else { return 0 }
        var failed = 0
        for item in lockedNotebooks {
            do { try await DocumentLock.rewrap(item.url, master: master) } catch { failed += 1 }
        }
        return failed
    }
}
