import Foundation
import NibFormat

/// Where an item opens: a page, and optionally a match to show there. One value for every way into an item at a place
/// (a library search hit, a Spotlight result, a link): `LibraryStore.open(url:in:at:)` takes it, and each kind's editor
/// shows it its own way (notebooks and whiteboards with their own search, typed kinds with the system find bar).
public struct OpenPlace: Sendable, Hashable {
    /// The page or board to show; nil for an item without pages (a Markdown note) or when any page will do.
    public var page: PageID?
    /// The match to show; nil opens at the page only.
    public var match: Match?

    /// A search match in the item.
    public struct Match: Sendable, Hashable {
        /// What was searched for, as typed (the notebook's own search runs it again, with the library's matching).
        public var query: String
        /// What the find bar of a typed item looks for: the item's own spelling of the matched words, so a plain
        /// case-insensitive find finds what the library's accent and width folding found.
        public var findText: String
        /// Where the hit came from (text box, outline, handwriting, PDF text).
        public var source: SearchSource?
        /// The piece of the item the hit is in: a text box, block or card id; a Markdown note's line number from 1.
        public var itemId: String?

        public init(query: String, findText: String, source: SearchSource? = nil, itemId: String? = nil) {
            self.query = query
            self.findText = findText
            self.source = source
            self.itemId = itemId
        }

        /// A Markdown note's line number (from 1), when `itemId` holds one.
        public var line: Int? { itemId.flatMap(Int.init).flatMap { $0 >= 1 ? $0 : nil } }
    }

    public init(page: PageID? = nil, match: Match? = nil) {
        self.page = page
        self.match = match
    }

    /// The place of a library search hit: its page, and the match with the words of `query`.
    public init(hit: SearchHit, query: String) {
        let find = Self.findText(hit.snippet) ?? query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(page: hit.pageId, match: find.isEmpty ? nil
                  : Match(query: query, findText: find, source: hit.source, itemId: hit.itemId))
    }

    /// The text a find bar should look for, taken from a hit's snippet: the highlighted words with what lies between
    /// them when they stand together as a phrase (only spaces between, in a row), else the longest highlighted piece.
    /// Nil when nothing is highlighted.
    public static func findText(_ snippet: Snippet) -> String? {
        let utf16 = Array(snippet.text.utf16)
        let ranges = snippet.highlights.filter { $0.lowerBound >= 0 && $0.upperBound <= utf16.count && !$0.isEmpty }
        guard let first = ranges.first, let last = ranges.last else { return nil }
        func piece(_ r: Range<Int>) -> String { String(decoding: utf16[r], as: UTF16.self) }
        let phrase = zip(ranges, ranges.dropFirst()).allSatisfy { a, b in
            b.lowerBound > a.upperBound && piece(a.upperBound..<b.lowerBound).allSatisfy { $0 == " " }
        }
        if phrase { return piece(first.lowerBound..<last.upperBound) }
        return ranges.map(piece).max { $0.count < $1.count }
    }

    /// UTF-16 offset where line `line` (from 1) starts, with the line breaks `MarkdownIndexer` counts (those of
    /// `String.enumerateLines`: LF, CR, CRLF, U+2028, U+2029, NEL). Nil past the last line.
    public static func lineStart(_ line: Int, in text: String) -> Int? {
        guard line >= 1 else { return nil }
        let ns = text as NSString
        var n = 0
        var found: Int?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, r, _, stop in
            n += 1
            if n == line {
                found = r.location
                stop.pointee = true
            }
        }
        return found
    }

    /// The first case-insensitive match of `find` that starts at or after `from` (UTF-16), else the first one before
    /// it. Nil when there is none.
    public static func firstMatch(of find: String, in text: String, from: Int) -> Range<Int>? {
        guard !find.isEmpty else { return nil }
        let ns = text as NSString
        let start = min(max(0, from), ns.length)
        var r = ns.range(of: find, options: .caseInsensitive, range: NSRange(location: start, length: ns.length - start))
        if r.location == NSNotFound { r = ns.range(of: find, options: .caseInsensitive) }
        guard r.location != NSNotFound else { return nil }
        return r.location..<NSMaxRange(r)
    }
}
