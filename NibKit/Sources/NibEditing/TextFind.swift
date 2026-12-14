import Foundation
import NibFormat

/// Find and replace over a text document's blocks (the text editor's find bar): block text (title, paragraphs,
/// headings, list items, quotes, code), table cells and column lines. Offsets are UTF-16, as `NSString` and
/// `TextRun` use them.
public struct TextFindOptions: Sendable, Hashable {
    public enum WordMatch: Sendable, Hashable {
        /// Anywhere, also inside a word.
        case contains
        /// The match starts a word.
        case startsWith
        /// The match starts and ends on word boundaries (the system's "whole word").
        case wholeWord
    }

    public var matchCase: Bool
    public var wordMatch: WordMatch

    public init(matchCase: Bool = false, wordMatch: WordMatch = .contains) {
        self.matchCase = matchCase
        self.wordMatch = wordMatch
    }
}

/// Where a match lives in the document.
public enum TextFindPlace: Sendable, Hashable, Comparable {
    /// A block's own text.
    case text(block: Int)
    /// A table cell.
    case cell(block: Int, row: Int, column: Int)
    /// One line (one paragraph block) of a column.
    case column(block: Int, column: Int, item: Int)

    public var block: Int {
        switch self {
        case .text(let b), .cell(let b, _, _), .column(let b, _, _): b
        }
    }

    /// Reading order: by block, then row by row (cells) or column by column (columns). The kind breaks ties, so a
    /// caret on a table's own character comes before the table's cells and the order is total.
    private var key: [Int] {
        switch self {
        case .text(let b): [b, 0, 0, 0]
        case .cell(let b, let r, let c): [b, 1, r, c]
        case .column(let b, let c, let i): [b, 2, c, i]
        }
    }

    public static func < (a: TextFindPlace, b: TextFindPlace) -> Bool { a.key.lexicographicallyPrecedes(b.key) }
}

public struct TextFindMatch: Sendable, Hashable, Comparable {
    public var place: TextFindPlace
    /// UTF-16 range in the place's text.
    public var range: Range<Int>

    public init(place: TextFindPlace, range: Range<Int>) {
        self.place = place
        self.range = range
    }

    public static func < (a: TextFindMatch, b: TextFindMatch) -> Bool {
        if a.place != b.place { return a.place < b.place }
        if a.range.lowerBound != b.range.lowerBound { return a.range.lowerBound < b.range.lowerBound }
        return a.range.upperBound < b.range.upperBound
    }
}

public enum TextFind {
    /// Non-overlapping matches of `query` in `text`, first to last. An empty query matches nothing.
    public static func ranges(of query: String, in text: String, options: TextFindOptions) -> [Range<Int>] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let ns = text as NSString
        var compare: NSString.CompareOptions = []
        if !options.matchCase { compare.insert(.caseInsensitive) }
        let interior = options.wordMatch == .contains ? [] : wordInteriors(ns)
        var out: [Range<Int>] = []
        var from = 0
        while from < ns.length {
            let r = ns.range(of: query, options: compare, range: NSRange(location: from, length: ns.length - from))
            guard r.location != NSNotFound, r.length > 0 else { break }
            let end = NSMaxRange(r)
            let ok: Bool
            switch options.wordMatch {
            case .contains: ok = true
            case .startsWith: ok = !interior.contains(r.location)
            case .wholeWord: ok = !interior.contains(r.location) && !interior.contains(end)
            }
            if ok {
                out.append(r.location..<end)
                from = end
            } else {
                // The next match may start inside this one ("aa" in "aaa" as a whole word).
                from = r.location + (ns.rangeOfComposedCharacterSequence(at: r.location).length)
            }
        }
        return out
    }

    /// Positions strictly inside a word (Unicode word segmentation, `NSString.enumerateSubstrings(.byWords)`): a match
    /// edge there cuts a word.
    static func wordInteriors(_ ns: NSString) -> Set<Int> {
        var out = Set<Int>()
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords, .substringNotRequired]) { _, r, _, _ in
            guard r.length > 1 else { return }
            for p in (r.location + 1)..<NSMaxRange(r) { out.insert(p) }
        }
        return out
    }

    /// Every match in the document in reading order.
    public static func matches(of query: String, in doc: TextDocument, options: TextFindOptions) -> [TextFindMatch] {
        guard !query.isEmpty else { return [] }
        var out: [TextFindMatch] = []
        for (b, block) in doc.blocks.enumerated() {
            switch block.type {
            case .table:
                for (r, row) in (block.rows ?? []).enumerated() {
                    for (c, cell) in row.enumerated() {
                        out += ranges(of: query, in: cell, options: options).map { TextFindMatch(place: .cell(block: b, row: r, column: c), range: $0) }
                    }
                }
            case .columns:
                for (c, column) in (block.columns ?? []).enumerated() {
                    for (i, item) in column.enumerated() {
                        out += ranges(of: query, in: item.text, options: options).map { TextFindMatch(place: .column(block: b, column: c, item: i), range: $0) }
                    }
                }
            default:
                guard !block.type.isAtomic else { continue }
                out += ranges(of: query, in: block.text, options: options).map { TextFindMatch(place: .text(block: b), range: $0) }
            }
        }
        return out
    }

    /// `text` with `range` replaced, and its runs moved as an attributed string moves its attributes: runs after the
    /// range shift by the change in length, a run that covers the range's start covers the replacement, and a run that
    /// lay only inside the replaced text goes.
    public static func replacing(_ range: Range<Int>, in text: String, runs: [TextRun], with replacement: String) -> (text: String, runs: [TextRun]) {
        let ns = text as NSString
        let lower = max(0, min(range.lowerBound, ns.length)), upper = max(lower, min(range.upperBound, ns.length))
        let newText = ns.replacingCharacters(in: NSRange(location: lower, length: upper - lower), with: replacement)
        let added = (replacement as NSString).length
        let delta = added - (upper - lower)
        // A position inside the replaced text moves to the replacement's end; a run holding the first replaced
        // character (start <= lower < end) therefore covers the whole replacement.
        func map(_ p: Int) -> Int {
            if p <= lower { return p }
            if p >= upper { return p + delta }
            return lower + added
        }
        var out: [TextRun] = []
        for run in runs {
            var r = run
            let start = run.start, end = run.start + run.length
            let newStart = map(start)
            let newEnd = start <= lower && end > lower ? max(lower + added, map(end)) : map(end)
            r.start = newStart
            r.length = max(0, newEnd - newStart)
            if r.length > 0 { out.append(r) }
        }
        return (newText, out)
    }

    /// The document with every match replaced, and how many were.
    public static func replacingAll(_ query: String, with replacement: String, in doc: TextDocument,
                                    options: TextFindOptions) -> (document: TextDocument, count: Int) {
        let found = matches(of: query, in: doc, options: options)
        var out = doc
        // Last to first, so earlier ranges in the same text stay valid.
        for m in found.reversed() { out = replacing(m, with: replacement, in: out) }
        return (out, found.count)
    }

    /// The document with one match replaced.
    public static func replacing(_ m: TextFindMatch, with replacement: String, in doc: TextDocument) -> TextDocument {
        var out = doc
        guard m.place.block < out.blocks.count else { return out }
        var block = out.blocks[m.place.block]
        switch m.place {
        case .text:
            let r = replacing(m.range, in: block.text, runs: block.runs, with: replacement)
            block.text = r.text
            block.runs = r.runs
        case .cell(_, let row, let column):
            guard var rows = block.rows, row < rows.count, column < rows[row].count else { return out }
            var format = block.cellFormat(row: row, column: column)
            let r = replacing(m.range, in: rows[row][column], runs: format.runs, with: replacement)
            rows[row][column] = r.text
            block.rows = rows
            format.runs = r.runs
            block.setCellFormat(format, row: row, column: column)
        case .column(_, let column, let item):
            guard var columns = block.columns, column < columns.count, item < columns[column].count else { return out }
            var line = columns[column][item]
            let r = replacing(m.range, in: line.text, runs: line.runs, with: replacement)
            line.text = r.text
            line.runs = r.runs
            columns[column][item] = line
            block.columns = columns
        }
        out.blocks[m.place.block] = block
        return out
    }

    /// The order a text document applies several text edits in (`applyFind`): indexes into `ranges` (each a range of
    /// the text before the edits), from the end backwards so each range is still right when it runs. At one place the
    /// edit that replaces text goes first, then insertions, the last one listed first, so they end up in the order
    /// listed (an undo putting back two removed neighbours did swap them).
    public static func applyOrder(_ ranges: [NSRange]) -> [Int] {
        ranges.indices.sorted { a, b in
            let (ra, rb) = (ranges[a], ranges[b])
            if ra.location != rb.location { return ra.location > rb.location }
            if (ra.length == 0) != (rb.length == 0) { return ra.length > 0 }
            return a > b
        }
    }
}
