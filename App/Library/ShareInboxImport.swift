import Foundation
import NibFormat
import NibShareInbox
import NibStore
import UIKit

/// Shares from Betternotes' share extension (Share/). The extension leaves each finished share in the App
/// Group's share inbox (`ShareInbox`); when Betternotes is active and its library has loaded, each one is imported into
/// the folder chosen in the sheet (the top level when that folder is gone) and deleted:
/// - files through `importFiles`: each PDF its own notebook, images together one notebook with a page per image,
///   Markdown and Word files text documents (the same paths and caps as Import and "Open in");
/// - text and a link: Markdown (`ShareRecord.markdown`) added to the end of the note chosen in the sheet,
///   or a new Markdown note in the library's Inbox folder, titled by the page or the text (`addSharedMarkdown`).
/// "Added to your library" (or "Added n items") confirms it over whatever is open; nothing opens by itself.
/// The app also keeps the sheet's folder and note lists current. Mac builds have no extension and do neither; test libraries
/// (`-NibStorageRoot`) leave the inbox alone unless DEBUG `-NibShareInbox` is passed, so a test run never takes a
/// share meant for the real library.
@MainActor
final class ShareInboxImporter {
    static let shared = ShareInboxImporter()

    private var running = false
    /// A share saved while an import ran: one more pass afterwards.
    private var again = false
    private var publishedFolders: [String]?
    private var publishedNotes: [ShareNoteChoice]?
    private weak var store: LibraryStore?
    private var observing = false

    static var isOn: Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        return DebugIsolation.suffix.isEmpty || ProcessInfo.processInfo.arguments.contains("-NibShareInbox")
        #endif
    }

    /// Imports every finished share, oldest first. Runs once at a time; a share is deleted once nothing is left in it
    /// to import (or after its last try, `ShareInbox.finish`).
    func importPending(_ store: LibraryStore) async {
        guard Self.isOn, store.hasLoaded, let inbox = ShareInbox.shared else { return }
        self.store = store
        startObserving()
        guard !running else { again = true; return }
        running = true
        defer {
            running = false
            if again { again = false; Task { await importPending(store) } }
        }
        let shares = await Task.detached(priority: .userInitiated) {
            inbox.removeAbandonedDrafts()
            return inbox.pending()
        }.value
        guard !shares.isEmpty else { return }
        var made: [URL] = []
        for share in shares {
            let (items, done) = await importShare(share, store: store, inbox: inbox)
            made += items
            // A share with something left (a file that failed) stays for the next activation (up to
            // `ShareInbox.maxAttempts` tries, counted while the disk takes the counter); what it made is off its list.
            await Task.detached(priority: .utility) { inbox.finish(share, done: done) }.value
        }
        await store.reload(animated: true)
        store.prewarmCovers(made)
        if !made.isEmpty {
            CaptureToast.show(made.count == 1 ? "Added to your library" : "Added \(made.count) items to your library")
        }
    }

    /// The extension's "saved" signal: import now when Betternotes is in front (it stays active beside the source app
    /// on an iPad); otherwise the next activation does it.
    private func startObserving() {
        guard !observing else { return }
        observing = true
        ShareSavedSignal.observe {
            Task { @MainActor in
                guard UIApplication.shared.applicationState == .active, let store = ShareInboxImporter.shared.store else { return }
                await ShareInboxImporter.shared.importPending(store)
            }
        }
    }

    /// The library's folders for the sheet's "Save to" list, written when they change.
    func publishFolders(_ store: LibraryStore) {
        guard Self.isOn, store.hasLoaded, let inbox = ShareInbox.shared else { return }
        let folders = store.folders.map(\.entry.relativePath)
        guard folders != publishedFolders else { return }
        publishedFolders = folders
        Task.detached(priority: .utility) { try? inbox.writeFolders(folders) }
    }

    /// Imports one share: files one unit at a time (each PDF, Markdown or Word file alone, the images together as one
    /// notebook, as `importFiles` makes them), each unit taken off the share's list right after it is in the library,
    /// so a failed file or a kill mid-share never imports the rest twice. Returns what was made and whether nothing is
    /// left to import.
    private func importShare(_ share: PendingShare, store: LibraryStore, inbox: ShareInbox) async -> (made: [URL], done: Bool) {
        guard let record = share.record else { return ([], true) }
        let folder = store.folders.contains { $0.entry.relativePath == record.folder } ? record.folder : ""
        if !record.files.isEmpty {
            // One unit at a time, each off the share as soon as it is in (a failed file or a kill mid-share never
            // imports the rest twice).
            return await inbox.importFiles(of: share, isImage: { LibraryStore.importKind(of: $0) == .image }) { unit in
                await store.importFiles(unit, in: folder, reloading: false)
            }
        }
        guard record.isText else { return ([], true) }
        guard let url = await store.addSharedMarkdown(record) else { return ([], false) }
        // Gone at once, not after the whole pass: a kill in between would add the same text to the note again.
        await Task.detached(priority: .userInitiated) { inbox.remove(share) }.value
        return ([url], true)
    }

    /// The library's Markdown notes for the sheet's "Add to" list, most recently changed first, written when they
    /// change.
    func publishNotes(_ store: LibraryStore) {
        guard Self.isOn, store.hasLoaded, let inbox = ShareInbox.shared else { return }
        let notes = store.items.filter(\.entry.isMarkdown)
            .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
            .prefix(ShareInbox.maxNoteChoices)
            .map { ShareNoteChoice(path: $0.entry.relativePath, title: $0.title) }
            .filter(\.isPickable)
        guard notes != publishedNotes else { return }
        publishedNotes = notes
        Task.detached(priority: .utility) { try? inbox.writeNotes(notes) }
    }
}

extension LibraryStore {
    /// The top-level folder new notes from the share sheet go into (made when missing).
    static let inboxFolderName = "Inbox"

    /// Text or a link from the share sheet as Markdown: added to the end of the note chosen in the sheet
    /// when that note is still in the library and takes it (`MarkdownNotes.append`); otherwise (no note chosen, or the
    /// note is gone, moved or not text) a new note in the Inbox folder, so a share is never dropped. Returns the note.
    func addSharedMarkdown(_ record: ShareRecord) async -> URL? {
        let markdown = record.markdown
        if let path = record.appendTarget, items.contains(where: { $0.entry.isMarkdown && $0.entry.relativePath == path }) {
            let url = itemURL(path)
            if (try? await MarkdownNotes.append(markdown, to: url, io: io)) != nil { return url }
        }
        let inbox = await inboxFolder()
        do {
            _ = await gathered()
            return try await MarkdownNotes.create(in: folderURL(inbox), title: record.resolvedTitle, text: markdown + "\n", io: io)
        } catch {
            report(error)
            return nil
        }
    }

    /// The library path of the top-level Inbox folder (any capitalisation), made when there is none; the top level
    /// when it cannot be made.
    func inboxFolder() async -> String {
        func find() -> String? {
            children(of: "").first {
                $0.isFolder && $0.entry.relativePath.caseInsensitiveCompare(Self.inboxFolderName) == .orderedSame
            }?.entry.relativePath
        }
        if let path = find() { return path }
        // Something else named Inbox (a file) is there: the top level, rather than one more "Inbox 2" per share.
        if FileManager.default.fileExists(atPath: folderURL(Self.inboxFolderName).path) { return "" }
        await createFolder(name: Self.inboxFolderName, color: LibraryPalette.defaultFolder, in: "", animated: false)
        return find() ?? ""
    }
}
