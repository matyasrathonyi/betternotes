import Foundation

/// Searching the system index from inside the app (Shortcuts and Siri, system search part 2): the Core Spotlight
/// query for what a person typed, and the order results are offered in.
extension SystemSearch {
    /// Words longer than this are cut; more words than `maxQueryWords` are dropped (a pasted paragraph stays cheap).
    public static let maxQueryWordLength = 64
    public static let maxQueryWords = 8

    /// The Core Spotlight query string for `text`: every word must start a word of the title, the text or the
    /// container (any case, any accent), as the system's own search matches. Nil when nothing is left to search.
    /// Quotes, backslashes and wildcards are removed from the words, so typed text can never change the query.
    public static func queryString(for text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map { word in
                String(word.unicodeScalars.filter { !"\"\\*?".unicodeScalars.contains($0) }.map(Character.init))
            }
            .filter { !$0.isEmpty }
            .prefix(maxQueryWords)
            .map { String($0.prefix(maxQueryWordLength)) }
        guard !words.isEmpty else { return nil }
        let fields = ["title", "textContent", "containerTitle"]
        return words.map { word in
            "(" + fields.map { "\($0) == \"\(word)*\"cdw" }.joined(separator: " || ") + ")"
        }.joined(separator: " && ")
    }

    /// One result as Core Spotlight returns it.
    public struct Hit: Sendable, Hashable {
        public var identifier: String
        public var title: String
        public var subtitle: String
        public var container: String?
        public var modified: Date?

        public init(identifier: String, title: String, subtitle: String, container: String?, modified: Date?) {
            self.identifier = identifier
            self.title = title
            self.subtitle = subtitle
            self.container = container
            self.modified = modified
        }

        public var target: Target? { Target(identifier: identifier) }
    }

    /// Results in the order they are offered: items whose title matched first, then pages; at most `perItem` pages
    /// of one item, most recently changed items first; at most `limit` in all. Identifiers that do not parse are
    /// dropped.
    public static func ranked(_ hits: [Hit], query: String, limit: Int, perItem: Int = 3) -> [Hit] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        func titleMatches(_ h: Hit) -> Bool {
            words.allSatisfy { w in h.title.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        var seen = Set<String>()
        let valid = hits.filter { $0.target != nil && seen.insert($0.identifier).inserted }
        let sorted = valid.sorted { a, b in
            let ta = a.target.map { if case .item = $0 { true } else { false } } ?? false
            let tb = b.target.map { if case .item = $0 { true } else { false } } ?? false
            let ma = ta && titleMatches(a), mb = tb && titleMatches(b)
            if ma != mb { return ma }
            let da = a.modified ?? .distantPast, db = b.modified ?? .distantPast
            if da != db { return da > db }
            return a.identifier < b.identifier
        }
        var pages: [String: Int] = [:]
        var out: [Hit] = []
        for h in sorted where out.count < limit {
            guard let t = h.target else { continue }
            if case .page = t {
                pages[t.key, default: 0] += 1
                if pages[t.key]! > perItem { continue }
            }
            out.append(h)
        }
        return out
    }
}
