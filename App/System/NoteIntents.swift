import AppIntents
import Foundation
import NibShareInbox
import NibStore

/// Shortcuts for Markdown notes: Append to Note adds text to the end of a note without opening
/// Betternotes; Open Note opens one. Notes are offered from the library that is open in Betternotes, or, when it is not
/// running, from the list the app keeps for the share sheet (`ShareInbox.notes`, the 200 most recently changed).
struct AppendToNoteIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Append to Note"
    nonisolated static let description = IntentDescription("Adds text to the end of a Markdown note in Betternotes.")
    nonisolated static let openAppWhenRun = false

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Note")
    var note: MarkdownNoteEntity

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Append \(\.$text) to \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult {
        try await QuickCapture.append(text, toNote: note.id)
        return .result()
    }
}

struct OpenNoteIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Open Note"
    nonisolated static let description = IntentDescription("Opens a Markdown note in Betternotes.")
    nonisolated static let openAppWhenRun = true

    @Parameter(title: "Note")
    var note: MarkdownNoteEntity

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Open \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult {
        // Only a Markdown note inside the library (no `..`, no absolute path): the id can come from anywhere.
        guard let path = ShareRecord(appendTo: note.id).appendTarget else {
            throw QuickCapture.Failure(message: "Betternotes can only open a Markdown note in your library.")
        }
        SystemRequests.shared.pending = .open(path: path)
        return .result()
    }
}

/// A Markdown note in the library, identified by its library path (`Reading/Links.md`).
nonisolated struct MarkdownNoteEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Note"
    static let defaultQuery = MarkdownNoteQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation {
        let folder = (id as NSString).deletingLastPathComponent
        return folder.isEmpty ? DisplayRepresentation(title: "\(title)")
            : DisplayRepresentation(title: "\(title)", subtitle: "\(folder.split(separator: "/").joined(separator: " / "))")
    }
}

nonisolated struct MarkdownNoteQuery: EntityStringQuery {
    /// The open library's notes, most recently changed first; else the share sheet's list.
    @MainActor private func all() -> [MarkdownNoteEntity] {
        if let store = StorageSession.current?.store, store.hasLoaded {
            // Only notes Append to Note and Open Note accept: a picked note always resolves.
            return store.items.filter(\.entry.isMarkdown)
                .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
                .map { ShareNoteChoice(path: $0.entry.relativePath, title: $0.title) }
                .filter(\.isPickable)
                .map { MarkdownNoteEntity(id: $0.path, title: $0.title) }
        }
        return (ShareInbox.shared?.notes() ?? []).map { MarkdownNoteEntity(id: $0.path, title: $0.title) }
    }

    func entities(for identifiers: [String]) async throws -> [MarkdownNoteEntity] {
        let list = await all()
        // A note Shortcuts kept from earlier that the list no longer shows (renamed, or past the 200) still resolves by
        // its path; Append to Note then finds out whether it is there.
        return identifiers.filter { ShareRecord(appendTo: $0).appendTarget != nil }.map { id in
            list.first { $0.id == id }
                ?? MarkdownNoteEntity(id: id, title: LibraryEntry.displayName(of: (id as NSString).lastPathComponent))
        }
    }

    func entities(matching string: String) async throws -> [MarkdownNoteEntity] {
        let list = await all()
        return list.filter { $0.title.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [MarkdownNoteEntity] {
        Array(await all().prefix(50))
    }
}

/// What the note intents do in the app.
@MainActor
enum QuickCapture {
    nonisolated struct Failure: Error, CustomLocalizedStringResourceConvertible {
        let message: String
        var localizedStringResource: LocalizedStringResource { "\(message)" }
    }

    /// Adds `text` to the end of the note at library path `path`. With the library open in Betternotes it is written
    /// at once (`MarkdownNotes.append`, the share sheet's coordinated write). Otherwise it goes to the share inbox like
    /// a share with that note chosen, and Betternotes adds it the next time it comes to the front (a note that is gone
    /// by then gets a new note in Inbox instead, as a share does).
    static func append(_ text: String, toNote path: String) async throws {
        let block = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !block.isEmpty else { return }
        guard let target = ShareRecord(appendTo: path).appendTarget else {
            throw Failure(message: "Betternotes can only add text to a Markdown note.")
        }
        // A library that is still loading (Betternotes just started) gets up to 5 s before the text is queued instead.
        if let store = StorageSession.current?.store, !store.hasLoaded {
            for _ in 0..<50 where !store.hasLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        }
        if let store = StorageSession.current?.store, store.hasLoaded {
            guard store.items.contains(where: { $0.entry.isMarkdown && $0.entry.relativePath == target }) else {
                throw Failure(message: "That note is no longer in your library.")
            }
            do {
                try await MarkdownNotes.append(block, to: store.itemURL(target), io: store.io)
            } catch MarkdownNotes.AppendError.notText {
                throw Failure(message: "That note is not plain text, so Betternotes does not change it.")
            } catch MarkdownNotes.AppendError.missing {
                throw Failure(message: "That note is no longer in your library.")
            }
            store.scheduleReload()
            return
        }
        #if targetEnvironment(macCatalyst)
        // The Mac has no share inbox import: nothing would ever pick it up.
        throw Failure(message: "Open Betternotes, then try again.")
        #else
        // A test library (`-NibStorageRoot`) never queues into the real library's inbox.
        guard ShareInboxImporter.isOn, let inbox = ShareInbox.shared else {
            throw Failure(message: "Open Betternotes, then try again.")
        }
        let draft = try inbox.begin()
        do {
            try draft.commit(ShareRecord(text: block, appendTo: target))
        } catch {
            draft.discard()
            throw error
        }
        ShareSavedSignal.post()
        #endif
    }
}

extension LibraryStore {
    /// New Quick Note: an empty Markdown note in the Inbox folder, named by the time (`Quick Note 2026-12-10 0412`).
    func createQuickMarkdownNote(now: Date = Date()) async -> URL? {
        let folder = await inboxFolder()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        do {
            _ = await gathered()
            let url = try await MarkdownNotes.create(in: folderURL(folder), title: "Quick Note \(f.string(from: now))", io: io)
            await made(url, id: NotebookSummary.markdownID(url), title: LibraryEntry.displayName(of: url.lastPathComponent))
            return url
        } catch {
            report(error)
            return nil
        }
    }
}
