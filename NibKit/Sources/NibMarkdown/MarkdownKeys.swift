import Foundation

/// A key a Markdown note may handle itself. Typed text arrives as `.typed` (one keystroke's characters).
public enum MDKey: Equatable, Sendable {
    case typed(String)
    case returnKey, shiftReturn, tab, shiftTab, backspace
    case bold, italic, strike, highlight, link, task
    /// Cmd-/: a `%%` comment. Cmd-Shift-K: delete the line.
    case comment, deleteLine
    /// Paste of this text.
    case paste(String)
    /// Format > Increase Indent: indents lines, never types a tab.
    case indentLines
    /// Format > Paragraph Style: Normal Text (0) and Heading 1 to 6, Bulleted List, Numbered List, Code Block
    /// (`MarkdownParagraphCommands`).
    case heading(Int), bulletList, numberedList, codeBlock, insertTable
    /// The touch row's own (`MarkdownTouchCommands`): inline code, Toggle blockquote, Add internal link, Add internal
    /// embed, Add tag.
    case inlineCode, quote, wikilink, embed, tag
}

/// Which rule a key runs in a Markdown note: the one decision the text view asks for, so the app and the replay tests
/// (`MarkdownParityTests`) run the same code. Nil: the text view does what it does
/// by itself (inserts the text, deletes one character).
public enum MarkdownKeys {
    public struct Rules: Sendable {
        /// The note's pairing (`MarkdownNotePairs`).
        public static let note = Rules(pairs: MarkdownEditing.notePairRule, deletes: MarkdownEditing.notePairDeleteRule)

        public var pairs: MarkdownEditing.PairRule
        public var deletes: MarkdownEditing.PairDeleteRule
        public init(pairs: @escaping MarkdownEditing.PairRule, deletes: @escaping MarkdownEditing.PairDeleteRule) {
            self.pairs = pairs
            self.deletes = deletes
        }
    }

    public static func edit(_ key: MDKey, _ doc: MarkdownDocument, selection s: NSRange, closers: [Int] = [],
                            lineEnding: String = "\n", rules: Rules) -> MDEdit? {
        switch key {
        case .typed(let text):
            if text == "\n" || text == "\r" || text == "\r\n" {
                return MarkdownEditing.returnKey(doc, selection: s, lineEnding: lineEnding)
            }
            // The iPad's on-screen Tab key types a tab: it indents as the hardware key does.
            if text == "\t" { return MarkdownEditing.tab(doc, selection: s) }
            guard text.utf16.count == 1 else { return nil }
            if let open = MarkdownProperties.opening(text, doc, selection: s, lineEnding: lineEnding) { return open }
            return MarkdownEditing.typed(text, doc, selection: s, closers: closers, pairs: rules.pairs)
        case .returnKey: return MarkdownEditing.returnKey(doc, selection: s, lineEnding: lineEnding)
        case .backspace:
            guard s.length == 0 else { return nil }
            return MarkdownEditing.backspace(doc, selection: s, deletes: rules.deletes)
        case .tab: return MarkdownEditing.tab(doc, selection: s)
        case .indentLines: return MarkdownEditing.tab(doc, selection: s, menu: true)
        case .shiftTab: return MarkdownEditing.shiftTab(doc, selection: s)
        case .shiftReturn:
            return MarkdownEditing.shiftReturn(doc, selection: s, lineEnding: lineEnding)
                ?? MDEdit(changes: [.init(s, lineEnding)], selection: NSRange(location: s.location + lineEnding.utf16.count, length: 0))
        case .link: return MarkdownEditing.link(doc, selection: s)
        case .task: return MarkdownEditing.toggleTask(doc, selection: s)
        case .bold: return MarkdownEditing.toggle("**", doc, selection: s)
        case .italic: return MarkdownEditing.toggle("*", doc, selection: s)
        case .strike: return MarkdownEditing.toggle("~~", doc, selection: s)
        case .highlight: return MarkdownEditing.toggle("==", doc, selection: s)
        case .comment: return MarkdownEditing.toggleComment(doc, selection: s)
        case .deleteLine: return MarkdownEditing.deleteLine(doc, selection: s)
        case .paste(let text): return MarkdownEditing.paste(text, doc, selection: s)
        case .heading(let level): return MarkdownEditing.setHeading(level, doc, selection: s)
        case .bulletList: return MarkdownEditing.toggleBulletList(doc, selection: s)
        case .numberedList: return MarkdownEditing.toggleNumberedList(doc, selection: s)
        case .codeBlock: return MarkdownEditing.insertCodeBlock(doc, selection: s, lineEnding: lineEnding)
        case .insertTable: return MarkdownEditing.insertTable(doc, selection: s, lineEnding: lineEnding)
        case .inlineCode: return MarkdownEditing.toggle("`", doc, selection: s)
        case .quote: return MarkdownEditing.toggleQuote(doc, selection: s)
        case .wikilink: return MarkdownEditing.wikilink(doc, selection: s)
        case .embed: return MarkdownEditing.wikilink(doc, selection: s, embed: true)
        case .tag: return MarkdownEditing.insertTag(doc, selection: s)
        }
    }
}
