import Foundation
import NibFormat
import NibStore
import NibWidgetData
#if canImport(WidgetKit) && !targetEnvironment(macCatalyst)
import WidgetKit
#endif

/// Shares the four most recent Favorites with the Home Screen widget through the App Group
/// container (`WidgetFavorites`): ids, titles, kind, cover colour and date, never page content and
/// never a locked notebook. Called when the library or the favorites change; equal summaries are
/// skipped, changes are coalesced (a short wait, the previous write cancelled) and written off the
/// main thread, then the widget reloads. Mac builds have no widget and write nothing; test
/// libraries (`-NibStorageRoot`) never write either.
@MainActor
final class WidgetFavoritesWriter {
    static let shared = WidgetFavoritesWriter()
    nonisolated static let widgetKind = "com.matyasrathonyi.nib.widget.actions"

    private var lastCandidates: [WidgetFavorites.Candidate]?
    private var task: Task<Void, Never>?

    func update(_ store: LibraryStore) {
        #if !targetEnvironment(macCatalyst)
        guard DebugIsolation.suffix.isEmpty || ProcessInfo.processInfo.arguments.contains("-NibWidgetFavorites")
        else { return }
        var packages: [String: URL] = [:]
        let candidates = store.favoriteItems.compactMap { item -> WidgetFavorites.Candidate? in
            guard item.isNotebook, let id = item.notebookID else { return nil }
            packages[id] = item.url
            return .init(id: id, title: item.title, cover: item.info?.cover?.rgba?.hex, modified: item.modified,
                         locked: item.info?.locked == true)
        }
        guard candidates != lastCandidates else { return }
        lastCandidates = candidates
        task?.cancel()
        task = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let url = WidgetFavorites.sharedURL else { return }
            let summary = WidgetFavorites.make(from: candidates) { id in
                packages[id].map { DocumentKind.of(package: $0).rawValue } ?? DocumentKind.notebook.rawValue
            }
            guard !Task.isCancelled, (try? summary.save(to: url)) == true else { return }
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetFavoritesWriter.widgetKind)
        }
        #endif
    }
}
