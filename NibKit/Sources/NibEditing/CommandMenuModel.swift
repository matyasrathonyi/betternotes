import Foundation

/// A keyboard-driven command menu (the text editor's slash menu on the Mac): sections of rows, filtered by what is
/// typed after the trigger, with one selected row that the arrow keys and the pointer move and Return picks.
/// Pure state; the app draws it.
public struct CommandMenuModel: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public let title: String
        /// Other words the row is found by (for example "h1" for Heading 1).
        public let keywords: [String]
        public let enabled: Bool

        public init(title: String, keywords: [String] = [], enabled: Bool = true) {
            self.title = title
            self.keywords = keywords
            self.enabled = enabled
        }
    }

    public struct Section: Sendable, Equatable {
        public let title: String
        public let rows: [Row]

        public init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    /// Where a shown row comes from.
    public struct Index: Sendable, Hashable {
        public let section: Int
        public let row: Int

        public init(section: Int, row: Int) {
            self.section = section
            self.row = row
        }
    }

    /// One shown section: its place in `sections` and the shown rows, in order.
    public struct Shown: Sendable, Equatable {
        public let section: Int
        public let rows: [Index]
    }

    public let sections: [Section]
    /// What is typed after the trigger.
    public private(set) var query: String = ""
    /// The shown sections. An empty query shows everything; otherwise only rows that match, best first, in one
    /// section without a header (`showsHeaders` is false).
    public private(set) var shown: [Shown] = []
    /// The selected shown row, nil when nothing is shown or nothing can be picked.
    public private(set) var selected: Index?

    public init(sections: [Section]) {
        self.sections = sections
        refilter()
    }

    /// Section headers show only while nothing is typed.
    public var showsHeaders: Bool { query.isEmpty }

    /// Every shown row in display order.
    public var flat: [Index] { shown.flatMap(\.rows) }

    public func row(_ i: Index) -> Row { sections[i.section].rows[i.row] }

    /// True when nothing matches the query (the app closes the menu).
    public var isEmpty: Bool { flat.isEmpty }

    /// Sets the query and selects the best enabled match (the first enabled row with an empty query).
    public mutating func setQuery(_ text: String) {
        query = text
        refilter()
    }

    /// Moves the selection by `step` rows over the enabled rows, wrapping at the ends like a macOS menu.
    public mutating func move(_ step: Int) {
        let rows = flat.filter { row($0).enabled }
        guard !rows.isEmpty else { selected = nil; return }
        guard let current = selected, let i = rows.firstIndex(of: current) else {
            selected = step >= 0 ? rows.first : rows.last
            return
        }
        let n = rows.count
        selected = rows[((i + step) % n + n) % n]
    }

    /// Selects `index` if it is shown and enabled (the pointer hovering a row); a disabled row leaves the selection.
    public mutating func select(_ index: Index) {
        guard flat.contains(index), row(index).enabled else { return }
        selected = index
    }

    /// The row Return picks: the selected one.
    public var pick: Index? { selected }

    private mutating func refilter() {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            shown = sections.indices.map { s in Shown(section: s, rows: sections[s].rows.indices.map { Index(section: s, row: $0) }) }
        } else {
            var scored: [(Int, Int, Index)] = []
            var order = 0
            for (s, section) in sections.enumerated() {
                for (r, row) in section.rows.enumerated() {
                    if let score = Self.score(q, row) { scored.append((score, order, Index(section: s, row: r))) }
                    order += 1
                }
            }
            scored.sort { ($0.0, $0.1) < ($1.0, $1.1) }
            let rows = scored.map(\.2)
            shown = rows.isEmpty ? [] : [Shown(section: rows[0].section, rows: rows)]
        }
        selected = flat.first { row($0).enabled }
    }

    /// Lower is better; nil is no match. Title starts with the query, then a word of the title starts with it, then a
    /// keyword starts with it, then the title contains it.
    static func score(_ q: String, _ row: Row) -> Int? {
        let title = row.title.lowercased()
        if title.hasPrefix(q) { return 0 }
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(q) }) { return 1 }
        if row.keywords.contains(where: { $0.lowercased().hasPrefix(q) }) { return 2 }
        // "heading1" finds "Heading 1": the title without spaces.
        if title.replacingOccurrences(of: " ", with: "").hasPrefix(q) { return 2 }
        // One letter matches starts only: "h" is the headings, not every title with an h in it.
        if q.count > 1, title.contains(q) { return 3 }
        return nil
    }
}
