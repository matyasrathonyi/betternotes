import AppIntents
import CoreSpotlight
import Foundation
import NibSearch

/// Shortcuts and Siri: Find in Betternotes searches the same index Spotlight
/// shows (`SpotlightIndex`: titles, typed text, PDF text, recognised handwriting) and returns the results; Open
/// Result opens one, at its page. The query runs in the app on this device (`SpotlightSearch`); the index is
/// unreadable while the device is locked, so a search then asks to unlock.
struct FindInBetternotesIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Find in Betternotes"
    nonisolated static let description = IntentDescription(
        "Searches the titles and text of your Betternotes notes, documents and notebooks, handwriting included.")
    nonisolated static let openAppWhenRun = false

    @Parameter(title: "Search For")
    var text: String

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Find \(\.$text) in Betternotes") }

    func perform() async throws -> some IntentResult & ReturnsValue<[SearchResultEntity]> {
        .result(value: try await SpotlightSearch.find(text, limit: 30).map(SearchResultEntity.init))
    }
}

/// Opens a search result (an item, or the page that matched).
struct OpenSearchResultIntent: OpenIntent {
    nonisolated static let title: LocalizedStringResource = "Open Search Result"
    nonisolated static let description = IntentDescription("Opens a Betternotes search result at the page that matched.")
    nonisolated static let openAppWhenRun = true

    @Parameter(title: "Result")
    var target: SearchResultEntity

    @MainActor func perform() async throws -> some IntentResult {
        guard let t = SystemSearch.Target(identifier: target.id) else {
            throw QuickCapture.Failure(message: "That result is not from Betternotes.")
        }
        SystemRequests.shared.pending = .spotlight(t)
        return .result()
    }
}

/// A search result: its Spotlight record's identifier (`SystemSearch.Target`), title and where it is.
nonisolated struct SearchResultEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Betternotes Result"
    static let defaultQuery = SearchResultQuery()

    let id: String
    let title: String
    let subtitle: String

    init(id: String, title: String, subtitle: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
    }

    init(_ hit: SystemSearch.Hit) {
        id = hit.identifier
        if let container = hit.container {
            title = "\(container), \(hit.title)"
        } else {
            title = hit.title
        }
        subtitle = hit.subtitle
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
    }
}

nonisolated struct SearchResultQuery: EntityStringQuery {
    func entities(matching string: String) async throws -> [SearchResultEntity] {
        try await SpotlightSearch.find(string, limit: 30).map(SearchResultEntity.init)
    }

    /// A result kept in a shortcut: named from the open library when it is still there.
    func entities(for identifiers: [String]) async throws -> [SearchResultEntity] {
        await MainActor.run {
            identifiers.compactMap { id -> SearchResultEntity? in
                guard let target = SystemSearch.Target(identifier: id) else { return nil }
                let item = StorageSession.current?.store?.spotlightItem(target.key)
                return SearchResultEntity(id: id, title: item?.title ?? "Betternotes item",
                                          subtitle: target.page == nil ? "" : "Page")
            }
        }
    }

    func suggestedEntities() async throws -> [SearchResultEntity] { [] }
}

/// The app's own records in Core Spotlight, searched as the system's search matches them.
enum SpotlightSearch {
    struct Unavailable: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource { "Betternotes could not search just now. Unlock your device and try again." }
    }

    nonisolated private final class Found: @unchecked Sendable {
        let lock = NSLock()
        var hits: [SystemSearch.Hit] = []
    }

    nonisolated static func find(_ text: String, limit: Int) async throws -> [SystemSearch.Hit] {
        guard let string = SystemSearch.queryString(for: text) else { return [] }
        let context = CSSearchQueryContext()
        context.fetchAttributes = ["title", "contentDescription", "containerTitle", "contentModificationDate"]
        let query = CSSearchQuery(queryString: string, queryContext: context)
        let found = Found()
        // This library's records only (a test library has its own domain; older builds' records have another).
        let base = SpotlightIndex.base + "."
        query.foundItemsHandler = { items in
            let hits = items.filter { $0.domainIdentifier?.hasPrefix(base) == true }.map { item in
                let a = item.attributeSet
                return SystemSearch.Hit(identifier: item.uniqueIdentifier, title: a.title ?? "",
                                        subtitle: a.contentDescription ?? "", container: a.containerTitle,
                                        modified: a.contentModificationDate)
            }
            found.lock.withLock { found.hits += hits }
        }
        let error: (any Error)? = await withCheckedContinuation { done in
            query.completionHandler = { done.resume(returning: $0) }
            query.start()
        }
        let hits = found.lock.withLock { found.hits }
        if error != nil, hits.isEmpty { throw Unavailable() }
        return SystemSearch.ranked(hits, query: text, limit: limit)
    }
}
