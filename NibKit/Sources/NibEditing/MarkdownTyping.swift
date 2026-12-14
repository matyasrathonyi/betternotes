import Foundation

/// Markdown typed in a text document becomes formatting as it is typed: `# ` makes a heading, `- ` a bullet,
/// `**x**` bold, and so on. The editor asks here, with the paragraph's plain text, before it lets a keystroke
/// through; the answer is what to convert, or nothing. All offsets are UTF-16 units, as in the text view.
public enum MarkdownTyping {
    // MARK: Block shortcuts

    /// What a paragraph turns into.
    public enum Block: Equatable, Sendable {
        /// `#` to `######`: the level as typed (the editor has three heading levels).
        case heading(Int)
        case bullet
        /// `1. ` or `1) `: the number as typed.
        case number(Int)
        case check(checked: Bool)
        case quote
        /// Three backticks, and the language word after them when one was typed.
        case code(language: String?)
        case divider
    }

    /// The paragraph the caret is in, as far as shortcuts care.
    public enum Context: Equatable, Sendable {
        /// Body text: every shortcut works.
        case paragraph
        /// A bullet item: `[ ] ` and `[x] ` at its start make it a check item (`- [ ] ` typed in one go).
        case bullet
        /// Anything else (title, headings, quote, code, table cell): no block shortcut.
        case other
    }

    public struct BlockMatch: Equatable, Sendable {
        public var block: Block
        /// How many units at the paragraph's start are the typed marker and go away (the typed character, when it is
        /// part of the marker, is not in the paragraph yet and is not counted).
        public var markerLength: Int
        public init(block: Block, markerLength: Int) {
            self.block = block
            self.markerLength = markerLength
        }
    }

    /// The shortcut `typed` completes when typed at `caret` in `paragraph` (its text without the paragraph break), or
    /// nil. A space completes `# `, `- `, `* `, `+ `, `1. `, `1) `, `- [ ] `, `- [x] ` and `> ` when everything before
    /// the caret is that marker; text after the caret stays and takes the new block. A Return (`"\n"`) completes
    /// three backticks (with a language word) and `---`, `***` or `___` when they are the whole paragraph.
    public static func blockShortcut(typed: String, paragraph: String, caret: Int, context: Context) -> BlockMatch? {
        guard context != .other else { return nil }
        let units = Array(paragraph.utf16)
        guard caret >= 0, caret <= units.count else { return nil }
        let before = String(decoding: units[0 ..< caret], as: UTF16.self)
        switch typed {
        case " ":
            if context == .bullet {
                guard let checked = checkBox(before) else { return nil }
                return BlockMatch(block: .check(checked: checked), markerLength: caret)
            }
            guard let block = spaceMarker(before) else { return nil }
            return BlockMatch(block: block, markerLength: caret)
        case "\n":
            guard context == .paragraph, caret == units.count else { return nil }
            if let language = fence(before) { return BlockMatch(block: .code(language: language), markerLength: caret) }
            if isRule(before) { return BlockMatch(block: .divider, markerLength: caret) }
            return nil
        default:
            return nil
        }
    }

    /// The block for a marker that a space completes (`s` is the text before the space).
    private static func spaceMarker(_ s: String) -> Block? {
        if !s.isEmpty, s.count <= 6, s.allSatisfy({ $0 == "#" }) { return .heading(s.count) }
        if s == "-" || s == "*" || s == "+" { return .bullet }
        if s == ">" { return .quote }
        if let last = s.last, last == "." || last == ")" {
            let digits = s.dropLast()
            if !digits.isEmpty, digits.count <= 9, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(digits) {
                return .number(n)
            }
        }
        if let first = s.first, "-*+".contains(first), s.dropFirst().first == " ",
           let checked = checkBox(String(s.dropFirst(2))) {
            return .check(checked: checked)
        }
        return nil
    }

    /// `[ ]` (false) or `[x]` / `[X]` (true).
    private static func checkBox(_ s: String) -> Bool? {
        switch s {
        case "[ ]": false
        case "[x]", "[X]": true
        default: nil
        }
    }

    /// The language after three backticks ("" gives nil), or nil when `s` is not a fence.
    private static func fence(_ s: String) -> String?? {
        guard s.hasPrefix("```") else { return nil }
        let rest = s.dropFirst(3).trimmingCharacters(in: .whitespaces)
        if rest.isEmpty { return .some(nil) }
        guard !rest.contains("`"), rest.allSatisfy({ !$0.isWhitespace }) else { return nil }
        return .some(rest)
    }

    private static func isRule(_ s: String) -> Bool {
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    /// The level the editor gives a typed heading: it has Heading 1 to 3, so `####` and deeper are Heading 3, as the
    /// Markdown import reads them.
    public static func editorHeadingLevel(_ typed: Int) -> Int { max(1, min(3, typed)) }
}
