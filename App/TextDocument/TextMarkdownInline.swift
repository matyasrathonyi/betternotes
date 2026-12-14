import UIKit
import NibFormat
import NibEditing

/// Inline Markdown typing: `**x**`, `*x*`, `_x_`, `~~x~~`, `==x==`, `` `x` `` and `[text](url)`
/// become bold, italic, strikethrough, highlight, inline code and a link when the closing marker is typed; `[`, `(`, `"`
/// and the backtick pair up, a typed closer steps over the paired one and Backspace takes an empty pair; a marker typed
/// over a selection wraps it. `MarkdownTyping` (NibKit) decides; this applies. A conversion is its own undo step after
/// the typing, so Cmd-Z gives back the characters as typed. Nothing converts inside code, in the title, or in Viewing;
/// pasted text is never converted (only single typed characters are looked at).
/// Set while a text view pastes: Markdown typing leaves pasted characters alone, a single one included.
@MainActor enum MarkdownPaste {
    static var active = false
}

extension TextDocumentViewController {
    /// The characters that can close a token.
    private static let closingMarks: Set<String> = ["*", "_", "~", "=", "`", ")"]

    /// The highlight a typed `==x==` gives (the Format menu's Highlight).
    static var markdownHighlight: UIColor { UIColor.systemYellow.withAlphaComponent(0.45) }

    /// One keystroke's inline handling; true when it took the keystroke (the text view must not insert it). Called
    /// from `shouldChangeTextIn` after the block shortcuts.
    func markdownInlineTyping(range: NSRange, text: String) -> Bool {
        let handled = inlineTyping(range: range, text: text)
        // An edit this did not make itself moves the paired closers after it.
        if !handled { trackClosers(range: range, text: text) }
        return handled
    }

    private func inlineTyping(range: NSRange, text: String) -> Bool {
        guard markdownTypingActive, !MarkdownPaste.active, textView.markedTextRange == nil, canEdit, formatCell == nil
        else { return false }
        let storage = textView.textStorage
        let ns = storage.string as NSString
        guard NSMaxRange(range) <= ns.length else { return false }
        let pr = paragraphRange(at: range.location)
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        let type = blockType(at: range.location)
        guard type != .code, !type.isAtomic, !(isDocumentTitle(range.location) && pr.location == 0) else { return false }
        if inInlineCode(range) { return false }

        // Backspace between an empty pair takes both.
        if text.isEmpty, range.length == 1, textView.selectedRange == NSRange(location: range.location + 1, length: 0),
           editingMode == .editing,
           NSMaxRange(range) < NSMaxRange(content),
           MarkdownTyping.deletesPair(before: character(ns, at: range.location), after: character(ns, at: NSMaxRange(range))) {
            let pair = NSRange(location: range.location, length: 2)
            markdownClosers.removeAll { $0 == range.location + 1 }
            markdownClosers = markdownClosers.map { $0 > range.location ? $0 - 2 : $0 }
            replaceForMarkdown(pair, with: NSAttributedString(), selection: NSRange(location: range.location, length: 0),
                               typing: nil, trailing: nil, name: "Typing")
            return true
        }
        guard text.utf16.count == 1 else { return false }

        let before = range.location > content.location ? character(ns, at: range.location - 1) : nil
        let after = NSMaxRange(range) < NSMaxRange(content) ? character(ns, at: NSMaxRange(range)) : nil
        let selection = range.length > 0
        // A selection must stay inside the paragraph's text (no break, no block) to be wrapped.
        if selection, NSMaxRange(range) > NSMaxRange(content) || ns.substring(with: range).contains("\u{FFFC}") { return false }
        let action = MarkdownTyping.pairAction(typed: text, before: before, after: after, selection: selection,
                                               autoCloserAfter: markdownClosers.contains(range.location))
        switch action {
        case .typeThrough:
            markdownClosers.removeAll { $0 == range.location }
            textView.selectedRange = NSRange(location: range.location + 1, length: 0)
            // Nothing is typed: the closer that is there now closes the token.
            convertInline(endingAt: range.location + 1, keepSelection: false)
            return true
        case .pair(let open, let close):
            // Suggesting marks typed text as suggestions: pairs stay single there (the closer is not suggested).
            guard editingMode == .editing else { return false }
            prepareTyping(range)
            let typing = textView.typingAttributes
            markdownClosers = markdownClosers.map { $0 >= range.location ? $0 + 2 : $0 }
            replaceForMarkdown(range, with: NSAttributedString(string: open + close, attributes: typing),
                               selection: NSRange(location: range.location + 1, length: 0), typing: typing, trailing: nil,
                               name: "Typing")
            markdownClosers.append(range.location + 1)
            return true
        case .wrap(let open, let close):
            guard editingMode == .editing else { return false }
            wrap(range, open: open, close: close)
            return true
        case nil:
            guard range.length == 0, Self.closingMarks.contains(text) else { return false }
            // Editing: a marker that closes a token is taken in by the conversion, one undo step that gives back the
            // characters as typed (UIKit would put the keystroke and a conversion made after it in one step).
            if editingMode == .editing {
                let saved = textView.typingAttributes
                prepareTyping(range)
                if convertInline(endingAt: range.location + 1, keepSelection: false, typed: text) { return true }
                textView.typingAttributes = saved
                return false
            }
            // Suggesting: the marker goes in as a suggestion first; the conversion follows.
            scheduleInlineCheck(endingAt: range.location + 1)
            return false
        }
    }

    /// What typing does to the typing attributes before a character goes in (`shouldChangeTextIn`): the comment rule,
    /// and no suggestion keys in Editing.
    private func prepareTyping(_ range: NSRange) {
        applyCommentTyping(replacing: range)
        textView.typingAttributes[.nibSuggestInsert] = nil
        textView.typingAttributes[.nibSuggestDelete] = nil
    }

    /// The character at `i` (nil for a surrogate half: never a marker).
    private func character(_ ns: NSString, at i: Int) -> Character? {
        guard i >= 0, i < ns.length, let s = Unicode.Scalar(ns.character(at: i)) else { return nil }
        return Character(s)
    }

    /// Whether the edit is inside inline code (the characters on both sides are code).
    private func inInlineCode(_ range: NSRange) -> Bool {
        let s = textView.textStorage
        func code(_ i: Int) -> Bool { i >= 0 && i < s.length && s.attribute(.nibInlineCode, at: i, effectiveRange: nil) != nil }
        // A caret right after a code span is outside it (typing there is plain).
        return range.length > 0 ? code(range.location) : code(range.location - 1) && code(range.location)
    }

    /// Paired closers move with edits before them and are forgotten when an edit covers them.
    private func trackClosers(range: NSRange, text: String) {
        guard !markdownClosers.isEmpty else { return }
        let delta = text.utf16.count - range.length
        markdownClosers = markdownClosers.compactMap { c in
            if c < range.location { return c }
            if c >= NSMaxRange(range) { return c + delta }
            return nil
        }
    }

    /// After the selection moves: only closers ahead of the caret in its paragraph are still stepped over.
    func forgetClosers() {
        guard !markdownClosers.isEmpty else { return }
        let sel = textView.selectedRange
        let pr = paragraphRange(at: sel.location)
        markdownClosers.removeAll { $0 < sel.location || $0 >= NSMaxRange(pr) }
    }

    // MARK: Wrapping

    /// A marker typed over a selection: the selection is wrapped in it, and stays on the same text. `*` or
    /// `_` over text that is italic already makes it bold instead (the second `*` of `**`).
    private func wrap(_ range: NSRange, open: String, close: String) {
        let storage = textView.textStorage
        let selected = storage.attributedSubstring(from: range)
        if open == "*" || open == "_", isWhollyItalic(range) {
            let bold = NSMutableAttributedString(attributedString: selected)
            setTrait(in: bold, add: .traitBold, remove: .traitItalic)
            replaceForMarkdown(range, with: bold, selection: range, typing: nil, trailing: nil, name: "Bold")
            return
        }
        let attrs = selected.length > 0 ? selected.attributes(at: 0, effectiveRange: nil) : textView.typingAttributes
        let wrapped = NSMutableAttributedString(string: open, attributes: plainAttributes(attrs))
        wrapped.append(selected)
        wrapped.append(NSAttributedString(string: close, attributes: plainAttributes(attrs)))
        let inner = NSRange(location: range.location + 1, length: range.length)
        markdownClosers.removeAll()
        replaceForMarkdown(range, with: wrapped, selection: inner, typing: nil, trailing: nil, name: "Typing")
        // A complete token (`*x*`, `==x==`, `` `x` ``) converts, the selection kept on the text.
        convertInline(endingAt: NSMaxRange(inner) + 1, keepSelection: true)
    }

    private func isWhollyItalic(_ range: NSRange) -> Bool {
        var all = range.length > 0
        textView.textStorage.enumerateAttribute(.font, in: range) { v, _, stop in
            let t = (v as? UIFont)?.fontDescriptor.symbolicTraits ?? []
            if !t.contains(.traitItalic) || t.contains(.traitBold) { all = false; stop.pointee = true }
        }
        return all
    }

    /// `attrs` without character formatting a marker should not carry (code, link, highlight).
    private func plainAttributes(_ attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var a = attrs
        for key in [NSAttributedString.Key.nibInlineCode, .link, .nibInlineEquation, .attachment, .nibSuggestInsert,
                    .nibSuggestDelete] { a[key] = nil }
        return a
    }

    private func setTrait(in s: NSMutableAttributedString, add: UIFontDescriptor.SymbolicTraits,
                          remove: UIFontDescriptor.SymbolicTraits = []) {
        let full = NSRange(location: 0, length: s.length)
        s.enumerateAttribute(.font, in: full) { v, r, _ in
            let f = (v as? UIFont) ?? .systemFont(ofSize: 17)
            var t = f.fontDescriptor.symbolicTraits
            t.insert(add)
            t.subtract(remove)
            if let d = f.fontDescriptor.withSymbolicTraits(t) { s.addAttribute(.font, value: UIFont(descriptor: d, size: f.pointSize), range: r) }
        }
    }

    // MARK: Conversion

    /// Once the typed closing marker is in (`runPendingMarkdown`): converts the token it closes, if there is one.
    func scheduleInlineCheck(endingAt end: Int) {
        pendingMarkdown = { [weak self] in self?.convertInline(endingAt: end, keepSelection: false) }
    }

    /// Converts the token whose closing marker ends at `end`. `typed`: that marker is the keystroke being typed, not in
    /// the text yet (it goes in with the conversion; Undo gives back the text with it). True when it converted.
    @discardableResult
    func convertInline(endingAt end: Int, keepSelection: Bool, typed: String? = nil) -> Bool {
        let extra = typed == nil ? 0 : 1
        guard markdownTypingActive, canEdit, end > 0, end - extra <= textView.textStorage.length else { return false }
        let storage = textView.textStorage
        let ns = storage.string as NSString
        let pr = paragraphRange(at: max(0, end - 1 - extra))
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        guard end - extra <= NSMaxRange(content), blockType(at: pr.location) != .code else { return false }
        // Inline code already there is never looked into.
        var protected: [Range<Int>] = []
        storage.enumerateAttribute(.nibInlineCode, in: content) { v, r, _ in
            guard v != nil else { return }
            var lo = r.location - content.location, hi = NSMaxRange(r) - content.location
            if extra > 0, lo >= end - 1 - content.location { lo += 1; hi += 1 }
            protected.append(lo ..< hi)
        }
        var line = ns.substring(with: content)
        if let typed { line = (line as NSString).replacingCharacters(in: NSRange(location: end - 1 - content.location, length: 0), with: typed) }
        guard let match = MarkdownTyping.inlineMatch(in: line, endingAt: end - content.location, protected: protected) else { return false }
        // The token in the text now (without the typed marker, which is always its last character).
        let token = NSRange(location: content.location + match.open.lowerBound,
                            length: match.close.upperBound - match.open.lowerBound - extra)
        let openLength = match.open.count, closeLength = match.close.count
        // Suggesting: the markers must be the user's own suggested insertions, so taking them out leaves no trace.
        if editingMode == .suggesting {
            for r in [match.open, match.close] {
                for i in r where storage.attribute(.nibSuggestInsert, at: content.location + i, effectiveRange: nil) == nil { return false }
            }
        }
        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: token))
        var literal: NSAttributedString?
        if let typed {
            text.append(NSAttributedString(string: typed, attributes: textView.typingAttributes))
            literal = NSAttributedString(attributedString: text)
        }
        text.deleteCharacters(in: NSRange(location: text.length - closeLength, length: closeLength))
        text.deleteCharacters(in: NSRange(location: 0, length: openLength))
        let full = NSRange(location: 0, length: text.length)
        let name: String
        switch match.kind {
        case .bold: setTrait(in: text, add: .traitBold); name = "Bold"
        case .italic: setTrait(in: text, add: .traitItalic); name = "Italic"
        case .strike: text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: full); name = "Strikethrough"
        case .highlight: text.addAttribute(.backgroundColor, value: Self.markdownHighlight, range: full); name = "Highlight"
        case .code:
            // As a stored code run shows (TextStyles.paragraph).
            text.enumerateAttribute(.font, in: full) { v, r, _ in
                let size = ((v as? UIFont) ?? .systemFont(ofSize: 17)).pointSize
                text.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: size - 1, weight: .regular), range: r)
            }
            text.addAttribute(.nibInlineCode, value: true, range: full)
            text.addAttribute(.backgroundColor, value: UIColor.tertiarySystemFill, range: full)
            name = "Inline Code"
        case .link(let url):
            guard let u = URL(string: url) else { return false }
            text.addAttribute(.link, value: u, range: full)
            name = "Link"
        }
        let sel = textView.selectedRange
        // Markers that leave the text now (the typed one never went in).
        let markers = openLength + closeLength - extra
        let selection: NSRange
        if keepSelection {
            selection = NSRange(location: token.location, length: text.length)
        } else if sel.location >= NSMaxRange(token), typed == nil {
            selection = NSRange(location: sel.location - markers, length: sel.length)
        } else {
            selection = NSRange(location: token.location + text.length, length: 0)
        }
        // Typing after the token goes on plain, as the closing marker was typed.
        var typing = textView.typingAttributes
        if typed != nil {
            typing = plainAttributes(typing)
        } else if !keepSelection, NSMaxRange(token) - 1 < storage.length {
            typing = plainAttributes(storage.attributes(at: NSMaxRange(token) - 1, effectiveRange: nil))
        }
        markdownClosers = markdownClosers.compactMap { c in
            c < token.location ? c : c >= NSMaxRange(token) ? c - markers : nil
        }
        replaceForMarkdown(token, with: text, selection: selection, typing: keepSelection ? nil : typing, trailing: nil, name: name,
                           undoText: literal, undoSelection: typed == nil ? nil : NSRange(location: NSMaxRange(token) + extra, length: 0))
        return true
    }

    // MARK: Table cells

    /// A marker typed in a table cell (inline shortcuts work there, block shortcuts do not): when it closes a token,
    /// it goes in with the conversion into the cell's runs, one undo step that gives back the text as typed (bold,
    /// italic, strikethrough, highlight, link; cells hold no inline code). True when it took the character.
    func markdownCellTyped(_ table: TableBlockView, cell: TableCellTextView, text: String, range: NSRange) -> Bool {
        guard markdownTypingActive, !MarkdownPaste.active, canEditDirectly, range.length == 0, text.utf16.count == 1,
              Self.closingMarks.contains(text), cell.markedTextRange == nil,
              let att = table.attachment, table.owns(cell) else { return false }
        let r = cell.tag / 1000, c = cell.tag % 1000
        guard let rows = att.block.rows, r < rows.count, c < rows[r].count else { return false }
        let current = rows[r][c]
        guard range.location <= (current as NSString).length else { return false }
        let line = (current as NSString).replacingCharacters(in: range, with: text)
        guard let match = MarkdownTyping.inlineMatch(in: line, endingAt: range.location + 1) else { return false }
        // The runs with the typed character in (it extends the run it is typed into).
        let runs = att.block.cellFormat(row: r, column: c).runs.map { run -> TextRun in
            var run = run
            if run.start >= range.location { run.start += 1 } else if run.start + run.length > range.location { run.length += 1 }
            return run
        }
        guard let converted = MarkdownTyping.convertingCell(line, runs: runs, match: match, highlight: RGBA(Self.markdownHighlight))
        else { return false }
        let name: String = switch match.kind {
        case .bold: "Bold"
        case .italic: "Italic"
        case .strike: "Strikethrough"
        case .highlight: "Highlight"
        case .code: "Inline Code"
        case .link: "Link"
        }
        guard applyFind([.cell(att, row: r, column: c, expected: current, text: converted.text, runs: converted.runs)],
                        actionName: name,
                        undoing: [.cell(att, row: r, column: c, expected: converted.text, text: line, runs: runs)])
        else { return false }
        let caret = match.content.upperBound - match.open.count
        let shown = table.owns(cell) ? cell : nil
        shown?.selectedRange = NSRange(location: max(0, min(caret, (shown?.text as NSString? ?? "").length)), length: 0)
        return true
    }
}
