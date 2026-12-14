import Foundation
import NibFormat

/// Search inside one open notebook: results
/// grouped by page, every match counted, Find Next / Previous over all matches.
///
/// It uses the same matching as the library search (`SearchQuery`: case, accent and width
/// insensitive, every query word the start of a word in the same piece of text), so a page that the
/// library finds is found here too. Unlike the library, a one-letter query searches page contents
/// (the user is inside one notebook, so a letter does not flood the results).
public enum DocumentSearch {
    /// The segmented control: Notes (page contents) or Outlines (outline titles).
    public enum Scope: String, Sendable, Hashable, CaseIterable {
        case notes
        case outlines

        /// Which sources a scope searches. The notebook title is not a page and is never listed.
        public func includes(_ source: SearchSource) -> Bool {
            switch self {
            case .notes: [.text, .handwriting, .pdf].contains(source)
            case .outlines: source == .outline
            }
        }
    }

    /// Searches `entries` (from `NotebookIndex.entries`, the live editor state or both) and groups
    /// the matches by page in notebook order. `pages` is the notebook's page order; entries of pages
    /// not in it are skipped.
    public static func search(_ query: SearchQuery, entries: [IndexEntry], pages: [PageID],
                              scope: Scope = .notes) -> Results {
        guard !query.isEmpty else { return Results(query: query, scope: scope, pages: []) }
        var position: [PageID: Int] = [:]
        for (i, id) in pages.enumerated() where position[id] == nil { position[id] = i }
        var byPage: [Int: [Hit]] = [:]
        for (order, entry) in entries.enumerated() where scope.includes(entry.source) {
            guard let pageId = entry.pageId, let index = position[pageId],
                  let ranges = query.ranges(in: FoldedText(entry.text)) else { continue }
            byPage[index, default: []].append(Hit(pageId: pageId, pageIndex: index, source: entry.source,
                                                   itemId: entry.itemId, order: order, text: entry.text,
                                                   ranges: ranges, snippet: Snippet.around(ranges, in: entry.text)))
        }
        let grouped = byPage.keys.sorted().map { index -> PageResult in
            let hits = byPage[index]!.sorted { a, b in
                if a.source.rank != b.source.rank { return a.source.rank < b.source.rank }
                return a.order < b.order
            }
            return PageResult(pageId: pages[index], pageIndex: index, hits: hits)
        }
        return Results(query: query, scope: scope, pages: grouped)
    }

    /// One piece of text on a page that matches.
    public struct Hit: Sendable, Hashable, Identifiable {
        public var pageId: PageID
        public var pageIndex: Int
        public var source: SearchSource
        /// Text box id or outline item id.
        public var itemId: String?
        /// Position of the entry in the searched list (keeps the original order inside a source).
        public var order: Int
        /// The whole text the ranges refer to.
        public var text: String
        /// Matched UTF-16 ranges in `text`, sorted and merged. Each one is a match.
        public var ranges: [Range<Int>]
        /// A short excerpt around the first match, for the result row.
        public var snippet: Snippet

        public var id: String { "\(pageId.rawValue)|\(source.rawValue)|\(itemId ?? "")|\(order)" }
    }

    /// The matches on one page.
    public struct PageResult: Sendable, Hashable, Identifiable {
        public var pageId: PageID
        /// Zero-based position in the notebook.
        public var pageIndex: Int
        /// Text boxes first, then handwriting, then PDF text (`SearchSource.rank`).
        public var hits: [Hit]

        public var id: PageID { pageId }
        /// One-based page number for display.
        public var pageNumber: Int { pageIndex + 1 }
        public var matchCount: Int { hits.reduce(0) { $0 + $1.ranges.count } }
    }

    /// One match, for Find Next / Previous and the "n matches found" label.
    public struct Match: Sendable, Hashable {
        public var pageId: PageID
        public var pageIndex: Int
        public var source: SearchSource
        public var itemId: String?
        /// Index of the hit within its page result.
        public var hit: Int
        /// The matched UTF-16 range in the hit's text.
        public var range: Range<Int>
    }

    public struct Results: Sendable, Hashable {
        public var query: SearchQuery
        public var scope: Scope
        public var pages: [PageResult]

        /// Every match in reading order: page by page, then by hit, then by position in the text.
        public var matches: [Match] {
            pages.flatMap { page in
                page.hits.enumerated().flatMap { i, hit in
                    hit.ranges.map { Match(pageId: page.pageId, pageIndex: page.pageIndex, source: hit.source,
                                           itemId: hit.itemId, hit: i, range: $0) }
                }
            }
        }

        public var matchCount: Int { pages.reduce(0) { $0 + $1.matchCount } }
        public var isEmpty: Bool { pages.isEmpty }

        /// The find bar label.
        public var summary: String {
            switch matchCount {
            case 0: "No matches"
            case 1: "1 match found"
            default: "\(matchCount) matches found"
            }
        }
    }
}

/// The current match of the find bar, with next and previous (Cmd-G, Shift-Cmd-G). Both
/// wrap around. A new search starts at the first match on or after the page on screen.
public struct MatchCursor: Sendable, Hashable {
    public private(set) var count: Int
    /// Position in `Results.matches`, or nil when there is no match.
    public private(set) var position: Int?

    public init(count: Int, position: Int? = nil) {
        self.count = max(0, count)
        if let position, position >= 0, position < self.count { self.position = position } else { self.position = nil }
    }

    /// Starts at the first match on page `currentPage` or after it, else the first match.
    public init(_ matches: [DocumentSearch.Match], startingAt currentPage: Int) {
        count = matches.count
        if matches.isEmpty {
            position = nil
        } else {
            position = matches.firstIndex { $0.pageIndex >= currentPage } ?? 0
        }
    }

    public var canMove: Bool { count > 1 }

    public mutating func next() {
        guard count > 0 else { return }
        position = ((position ?? -1) + 1) % count
    }

    public mutating func previous() {
        guard count > 0 else { return }
        position = ((position ?? 0) - 1 + count) % count
    }

    /// Jumps to a match (a tapped result row).
    public mutating func select(_ index: Int) {
        guard index >= 0, index < count else { return }
        position = index
    }

    /// "3 of 7", or nil without a current match.
    public var label: String? {
        guard let position else { return nil }
        return "\(position + 1) of \(count)"
    }
}
