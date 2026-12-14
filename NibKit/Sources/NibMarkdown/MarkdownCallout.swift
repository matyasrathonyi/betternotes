import Foundation

/// The families of callout types: each draws its box in one colour with one icon. Types Obsidian documents as aliases
/// belong to their family; any other type is a note.
public enum MDCalloutKind: String, Hashable, Sendable, CaseIterable {
    case note, abstract, info, todo, tip, success, question, warning, failure, danger, bug, example, quote

    public init(type: String) {
        switch type.lowercased() {
        case "abstract", "summary", "tldr": self = .abstract
        case "info": self = .info
        case "todo": self = .todo
        case "tip", "hint", "important": self = .tip
        case "success", "check", "done": self = .success
        case "question", "help", "faq": self = .question
        case "warning", "caution", "attention": self = .warning
        case "failure", "fail", "missing": self = .failure
        case "danger", "error": self = .danger
        case "bug": self = .bug
        case "example": self = .example
        case "quote", "cite": self = .quote
        default: self = .note
        }
    }

    /// The title a header without one shows: the type as written, its first letter capitalised.
    public static func defaultTitle(_ type: String) -> String {
        guard let f = type.first else { return "" }
        return f.uppercased() + type.dropFirst()
    }
}

/// One line of a callout drawn as a box (Live Preview, the caret outside it).
public struct MDCalloutLine: Hashable, Sendable {
    public var kind: MDCalloutKind
    /// The header line: the icon and the title.
    public var first: Bool
    public var last: Bool
    /// On the header's `[!type]` only, when the header has no title of its own: the title drawn after the icon.
    public var defaultTitle: String?

    public init(kind: MDCalloutKind, first: Bool, last: Bool, defaultTitle: String? = nil) {
        self.kind = kind
        self.first = first
        self.last = last
        self.defaultTitle = defaultTitle
    }
}

/// A foldable callout's marker after `[!type]`: `-` starts folded, `+` starts open (Obsidian). Folding is the view's
/// state; the marker in the file is never rewritten by a click.
public enum MDCalloutFold: Sendable, Equatable { case open, folded }

extension MarkdownStyler {
    /// The fold marker of a callout block, nil when it has none (not foldable).
    public static func calloutFold(_ block: MDBlock, units u: [UInt16]) -> MDCalloutFold? {
        guard block.kind == .callout, let h = block.tokens.first(where: { $0.kind == .calloutHeader }) else { return nil }
        let b = block.range.location
        var i = h.range.location + 2
        while i < h.range.end, u[b + i] != C.rbracket { i += 1 }
        guard i + 1 < block.range.length, b + i + 1 < u.count else { return nil }
        switch u[b + i + 1] {
        case C.minus: return .folded
        case C.plus: return .open
        default: return nil
        }
    }

    /// The lines under a callout's header (absolute range, to the block's end), nil when it has none.
    public static func calloutBody(_ block: MDBlock, units u: [UInt16]) -> NSRange? {
        let b = block.range.location, n = block.range.length
        var i = 0
        while i < n, u[b + i] != C.lf, u[b + i] != C.cr { i += 1 }
        if i < n, u[b + i] == C.cr { i += 1 }
        if i < n, u[b + i] == C.lf { i += 1 }
        guard i < n else { return nil }
        return NSRange(location: b + i, length: n - i)
    }

    /// Whether a callout shows its source (Source mode, or the caret on one of its lines) rather than the box.
    public static func calloutShowsSource(_ block: MDBlock, selection: NSRange?, mode: MDMode) -> Bool {
        guard mode == .livePreview, block.kind == .callout else { return true }
        return block.tokens.contains { $0.kind == .quoteMarker && isRevealed($0, blockStart: block.range.location, selection: selection) }
    }

    /// The box over a callout away from the caret: every line gets its `MDCalloutLine`; the header's `[!type]` is drawn
    /// as the icon (and the default title). `s` holds the block's styles, block-relative.
    static func styleCalloutBox(_ block: MDBlock, units u: [UInt16], into s: inout [MDStyle]) {
        guard let h = block.tokens.first(where: { $0.kind == .calloutHeader }) else { return }
        let b = block.range.location, n = block.range.length
        // `[!type]`, then `+` or `-` for folding.
        var typeEnd = h.range.location + 2
        while typeEnd < h.range.end, u[b + typeEnd] != C.rbracket { typeEnd += 1 }
        let type = String(decoding: u[(b + h.range.location + 2)..<(b + typeEnd)], as: UTF16.self)
        let kind = MDCalloutKind(type: type)
        var lineEnd = h.range.end
        while lineEnd < n, u[b + lineEnd] != C.lf, u[b + lineEnd] != C.cr { lineEnd += 1 }
        let untitled = u[(b + h.range.end)..<(b + lineEnd)].allSatisfy { C.isSpace($0) }
        var start = 0
        while start < n {
            var end = start
            while end < n, u[b + end] != C.lf, u[b + end] != C.cr { end += 1 }
            if end < n, u[b + end] == C.cr { end += 1 }
            if end < n, u[b + end] == C.lf { end += 1 }
            let line = MDCalloutLine(kind: kind, first: start == 0, last: end >= n)
            for k in start..<end { s[k].callout = line }
            start = end
        }
        for k in h.range.location..<min(n, h.range.end) {
            s[k].syntax = .calloutIcon
            s[k].muted = false
            s[k].callout?.defaultTitle = untitled ? MDCalloutKind.defaultTitle(type) : nil
        }
    }
}
