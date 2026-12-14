import AppIntents
import Foundation

/// Shortcuts and Siri: New Notebook, New Folder, Search Library, Open Notebook. Each opens
/// Nib and hands the request to the active window (`SystemRequests`), so it runs the same code as
/// the library's own buttons. Notebooks are offered from the library that is open in Nib; before
/// a window has shown the library the list is empty.
nonisolated struct NewNotebookIntent: AppIntent {
    static let title: LocalizedStringResource = "New Notebook"
    static let description = IntentDescription("Opens the New Notebook sheet in Betternotes.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        SystemRequests.shared.pending = .action(.newNotebook)
        return .result()
    }
}

nonisolated struct NewFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "New Folder"
    static let description = IntentDescription("Opens the New Folder sheet in Betternotes.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        SystemRequests.shared.pending = .action(.newFolder)
        return .result()
    }
}

nonisolated struct SearchLibraryIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Library"
    static let description = IntentDescription("Opens search in your Betternotes library.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        SystemRequests.shared.pending = .action(.search)
        return .result()
    }
}

struct OpenNotebookIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Open Notebook"
    nonisolated static let description = IntentDescription("Opens a notebook in Betternotes.")
    nonisolated static let openAppWhenRun = true

    @Parameter(title: "Notebook")
    var notebook: NotebookEntity

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Open \(\.$notebook)") }

    @MainActor func perform() async throws -> some IntentResult {
        SystemRequests.shared.pending = .open(path: notebook.id)
        return .result()
    }
}

/// A notebook in the library, identified by its library path.
nonisolated struct NotebookEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Notebook"
    static let defaultQuery = NotebookQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

nonisolated struct NotebookQuery: EntityStringQuery {
    @MainActor private func all() -> [NotebookEntity] {
        guard let store = StorageSession.current?.store else { return [] }
        return store.items.filter(\.isNotebook).map { NotebookEntity(id: $0.entry.relativePath, title: $0.title) }
    }

    func entities(for identifiers: [String]) async throws -> [NotebookEntity] {
        let list = await all()
        return list.filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [NotebookEntity] {
        let list = await all()
        return list.filter { $0.title.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [NotebookEntity] {
        Array(try await entities(matching: "").prefix(50))
    }
}

nonisolated struct NibShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewNotebookIntent(), phrases: ["New notebook in \(.applicationName)",
                                                           "Create a \(.applicationName) notebook"],
                    shortTitle: "New Notebook", systemImageName: "book.closed")
        AppShortcut(intent: NewFolderIntent(), phrases: ["New folder in \(.applicationName)"],
                    shortTitle: "New Folder", systemImageName: "folder.badge.plus")
        AppShortcut(intent: SearchLibraryIntent(), phrases: ["Search \(.applicationName)"],
                    shortTitle: "Search Library", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenNotebookIntent(), phrases: ["Open a notebook in \(.applicationName)"],
                    shortTitle: "Open Notebook", systemImageName: "book")
        // Markdown notes (NewQuickNoteIntent.swift and NoteIntents.swift).
        AppShortcut(intent: NewQuickNoteIntent(), phrases: ["New quick note in \(.applicationName)",
                                                            "Quick note in \(.applicationName)"],
                    shortTitle: "New Quick Note", systemImageName: "square.and.pencil")
        AppShortcut(intent: AppendToNoteIntent(), phrases: ["Append to a note in \(.applicationName)"],
                    shortTitle: "Append to Note", systemImageName: "text.append")
        AppShortcut(intent: OpenNoteIntent(), phrases: ["Open a note in \(.applicationName)"],
                    shortTitle: "Open Note", systemImageName: "number")
        // System search (SearchIntents.swift): the same index Spotlight shows.
        AppShortcut(intent: FindInBetternotesIntent(), phrases: ["Find in \(.applicationName)",
                                                                 "Search my \(.applicationName) notes"],
                    shortTitle: "Find in Betternotes", systemImageName: "text.magnifyingglass")
    }
}
