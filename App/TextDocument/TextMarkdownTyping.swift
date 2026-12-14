import UIKit
import NibFormat
import NibEditing
import NibTextLayout

/// Markdown typed in the document becomes formatting as it is typed. `MarkdownTyping` (NibKit) decides what a keystroke
/// completes; this applies it. The keystroke goes in first as typing, then the conversion is its own undo step, so
/// Cmd-Z right after it gives back the characters as typed.
///
/// Also the list keys of the same table: Return on an empty nested item outdents, Shift-Tab outdents, Shift-Return
/// breaks the line inside the item, Cmd-L makes a check item and ticks it, Return in a quote continues it.
extension TextDocumentViewController {
    /// Settings > Editor > Markdown Typing; on unless turned off.
    static var markdownTypingOn: Bool {
        // `-NibMarkdownTyping NO` (or YES) at launch wins over the saved choice.
        if let raw = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[markdownTypingArgument] {
            if let s = raw as? String { return ["yes", "true", "1"].contains(s.lowercased()) }
            if let n = raw as? NSNumber { return n.boolValue }
        }
        let defaults = UserDefaults.standard
        return defaults.object(forKey: markdownTypingKey) == nil ? true : defaults.bool(forKey: markdownTypingKey)
    }
    static let markdownTypingArgument = "NibMarkdownTyping"
    /// Saved per test library under `-NibStorageRoot` (`DebugIsolation`), like the Text tool's defaults: the
    /// Settings switch test turned it off on simulator 11 and every later run's Markdown typing tests failed.
    /// Outside a test library the key is `NibMarkdownTyping`, as before.
    static var markdownTypingKey: String { markdownTypingArgument + DebugIsolation.suffix }
    /// Posted when Settings > Editor > Markdown Typing changes.
    static let markdownTypingChanged = Notification.Name("NibMarkdownTypingChanged")

    static func setMarkdownTyping(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: markdownTypingKey)
        NotificationCenter.default.post(name: markdownTypingChanged, object: nil)
    }

    /// Straight `---` and `"` while Markdown typing is on (no dash or quote substitution), the system's otherwise.
    func applyMarkdownTypingSetting() {
        let on = markdownTypingActive
        textView.smartDashesType = on ? .no : .default
        textView.smartQuotesType = on ? .no : .default
        if !on { markdownClosers.removeAll() }
        if textView.isFirstResponder { textView.reloadInputViews() }
        // Document and Hybrid keep their own text sizes (TextDocTextSize.swift).
        applyTextScale()
    }

    @objc func markdownTypingSettingChanged() { applyMarkdownTypingSetting() }

    // MARK: Block shortcuts

    /// The block shortcut this keystroke completes, done; true when it took the keystroke (the text view must not
    /// insert it). Called first from `shouldChangeTextIn`.
    func markdownBlockTyping(range: NSRange, text: String) -> Bool {
        guard markdownTypingActive, range.length == 0, text == " " || text == "\n",
              textView.markedTextRange == nil, canEdit else { return false }
        let storage = textView.textStorage
        let pr = paragraphRange(at: range.location)
        let ns = storage.string as NSString
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        let type = blockType(at: range.location)
        let context: MarkdownTyping.Context = type == .paragraph ? .paragraph : type == .bullet ? .bullet : .other
        guard !(isDocumentTitle(range.location) && pr.location == 0) else { return false }
        let paragraph = ns.substring(with: content)
        let caret = range.location - content.location
        guard let match = MarkdownTyping.blockShortcut(typed: text, paragraph: paragraph, caret: caret, context: context) else {
            return false
        }
        // Blocks are not suggested: a divider only in Editing (as Insert does).
        if match.block == .divider, !canEditDirectly { return false }
        let expected = Array(paragraph.utf16.prefix(match.markerLength))
        guard text == " " else {
            // Return completes the fence or rule: nothing is typed, the paragraph converts at once.
            convert(match, at: content.location, marker: expected, typed: [])
            return true
        }
        // The space goes in as typing (comments, Suggesting, UIKit's own undo); the conversion follows as a step of its
        // own once it is in.
        let id = blockAttributes(at: range.location)[.nibBlockID] as? String
        pendingMarkdown = { [weak self] in
            guard let self, self.blockAttributes(at: content.location)[.nibBlockID] as? String == id else { return }
            self.convert(match, at: content.location, marker: expected, typed: [0x20])
        }
        return false
    }

    /// Runs the conversion the last keystroke completed, once its character is in: from `textViewDidChange` (UIKit
    /// typed it) or right after Suggesting made it a suggestion. Before the next keystroke, so typing never runs ahead
    /// of it; after the keystroke's own undo registration, so it is a step of its own.
    func runPendingMarkdown() {
        guard let run = pendingMarkdown else { return }
        pendingMarkdown = nil
        run()
    }

    /// Converts the paragraph starting at `start` when it still starts with `marker` and `typed` (the text may have
    /// changed in between): the marker goes, the paragraph takes the block. One undo step.
    private func convert(_ match: MarkdownTyping.BlockMatch, at start: Int, marker: [UInt16], typed: [UInt16]) {
        guard canEdit else { return }
        let storage = textView.textStorage
        let ns = storage.string as NSString
        let markerLength = marker.count + typed.count
        let range = NSRange(location: start, length: markerLength)
        guard start == paragraphRange(at: start).location, NSMaxRange(range) <= ns.length,
              Array(ns.substring(with: range).utf16) == marker + typed else { return }
        // Suggesting: the marker must be the user's own suggested insertion, so taking it out leaves no trace.
        if editingMode == .suggesting {
            for i in range.location ..< NSMaxRange(range)
            where storage.attribute(.nibSuggestInsert, at: i, effectiveRange: nil) == nil { return }
        }
        let attrs = blockAttributes(at: start)
        let pr = paragraphRange(at: start)
        if match.block == .divider {
            convertToDivider(pr, attrs: attrs)
        } else {
            convertBlock(pr, markerLength: markerLength, to: match.block, attrs: attrs)
        }
    }

    /// The new block's type, indent and check state for `block`.
    private func target(_ block: MarkdownTyping.Block, attrs: [NSAttributedString.Key: Any]) -> TextBlock {
        let indent = attrs[.nibIndent] as? Int ?? 0
        var b = TextBlock(id: attrs[.nibBlockID] as? String ?? UUID().uuidString, type: .paragraph,
                          paragraphFormat: Self.paragraphFormat(attrs))
        switch block {
        case .heading(let level):
            b.type = [TextBlockType.heading1, .heading2, .heading3][MarkdownTyping.editorHeadingLevel(level) - 1]
        case .bullet: b.type = .bullet; b.indent = indent
        case .number: b.type = .number; b.indent = indent
        case .check(let checked): b.type = .check; b.indent = indent; b.checked = checked
        case .quote: b.type = .quote
        case .code: b.type = .code
        case .divider: b.type = .divider
        }
        return b
    }

    /// The paragraph at `pr` without its first `markerLength` characters, as `block`; one undo step.
    private func convertBlock(_ pr: NSRange, markerLength: Int, to block: MarkdownTyping.Block,
                              attrs: [NSAttributedString.Key: Any]) {
        let storage = textView.textStorage
        let ns = storage.string as NSString
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        let hasBreak = pr.length > content.length
        let rest = NSRange(location: content.location + markerLength, length: content.length - markerLength)
        let b = target(block, attrs: attrs)
        let a = TextStyles.attributes(for: b)
        let new = NSMutableAttributedString(attributedString: restyled(storage.attributedSubstring(from: rest), as: b, attributes: a))
        if hasBreak { new.append(NSAttributedString(string: "\n", attributes: a)) }
        // A paragraph that is now empty at the end of the text has no characters to carry its block.
        let trailing: [NSAttributedString.Key: Any]? = !hasBreak && new.length == 0 ? a : nil
        // The caret stays where it is in the text (typing may have gone on after the space before this ran, into this
        // paragraph or past it); typing takes the new block only when the caret is still in it.
        let sel = textView.selectedRange
        let caret = sel.location >= NSMaxRange(pr) ? sel.location - markerLength
            : sel.location >= rest.location ? sel.location - markerLength : pr.location
        let inside = sel.location < NSMaxRange(pr) || (!hasBreak && sel.location == NSMaxRange(pr))
        replaceForMarkdown(pr, with: new, selection: NSRange(location: caret, length: sel.length), typing: inside ? a : nil,
                           trailing: trailing, name: TextNamedStyles.name(for: b.type))
    }

    /// `---` and Return: a divider in place of the paragraph, and the caret in a new paragraph after it.
    private func convertToDivider(_ pr: NSRange, attrs: [NSAttributedString.Key: Any]) {
        let storage = textView.textStorage
        let ns = storage.string as NSString
        let hasBreak = pr.length > 0 && ns.character(at: NSMaxRange(pr) - 1) == 10
        let divider = TextBlock(id: attrs[.nibBlockID] as? String ?? UUID().uuidString, type: .divider)
        let para = TextBlock(type: .paragraph)
        let pa = TextStyles.attributes(for: para)
        let new = NSMutableAttributedString(attributedString: TextStyles.paragraph(divider, assetRoot: url))
        new.append(NSAttributedString(string: "\n", attributes: TextStyles.attributes(for: divider)))
        if hasBreak { new.append(NSAttributedString(string: "\n", attributes: pa)) }
        replaceForMarkdown(pr, with: new, selection: NSRange(location: pr.location + 2, length: 0), typing: pa,
                           trailing: hasBreak ? nil : pa, name: "Divider")
        // (Return completes the rule and is taken by it, so the caret is always in this paragraph here.)
    }

    /// `text` (one paragraph's characters) with `block`'s look, its character formatting kept (as `setBlockType`).
    func restyled(_ text: NSAttributedString, as block: TextBlock, attributes a: [NSAttributedString.Key: Any]) -> NSAttributedString {
        guard text.length > 0 else { return NSAttributedString() }
        if var read = TextStyles.document(from: text, base: TextDocument(blocks: [])).blocks.first {
            read.id = block.id
            read.type = block.type
            read.indent = block.indent
            read.checked = block.checked
            read.collapsed = nil
            read.paragraphFormat = block.paragraphFormat
            let shown = TextStyles.paragraph(read, assetRoot: nil)
            if shown.string == text.string { return shown }
        }
        // Text the block reading would change (an inline attachment): the characters take the block's attributes.
        let out = NSMutableAttributedString(attributedString: text)
        out.setAttributes(a, range: NSRange(location: 0, length: out.length))
        return out
    }

    // MARK: Undo

    /// Replaces `range` with `new` exactly (its attributes as given, the paragraph's included) and makes it one undo
    /// step that puts the old characters, selection, typing attributes and trailing block back. `trailing`: the block
    /// of the empty paragraph after the text's last break, when the change leaves one.
    /// `undoText` and `undoSelection`: what Undo puts back when it is not the characters there now (a typed closing
    /// marker the conversion took in with it).
    func replaceForMarkdown(_ range: NSRange, with new: NSAttributedString, selection: NSRange,
                            typing: [NSAttributedString.Key: Any]?, trailing: [NSAttributedString.Key: Any]?, name: String,
                            undoText: NSAttributedString? = nil, undoSelection: NSRange? = nil) {
        var before = beginExactUndo(range)
        if let undoText { before.text = undoText }
        if let undoSelection { before.selection = undoSelection }
        // A typed closing marker never entered the text: Undo puts back more than was there, so the steps before this
        // one (made on the text without it) are not kept.
        editStorage(keepingUndo: undoText == nil) { $0.replaceCharacters(in: range, with: new) }
        if let trailing { trailingAttributes = trailing }
        afterMarkdownChange(selection: selection, typing: typing)
        endExactUndo(before, newLength: new.length, name: name)
    }

    /// Edits the text behind UITextInput's back, telling the keyboard (its own copy of the text for predictions and
    /// autocorrection) that the text changed, so it does not put the old characters back.
    /// `keepingUndo`: the caller registers the edit's exact step right after (`endExactUndo`, `restoreMarkdown`), so
    /// the steps before it stay; false empties them, as any edit outside UIKit's typing does.
    func editStorage(keepingUndo keep: Bool = true, _ edit: (NSTextStorage) -> Void) {
        textView.unmarkText()
        textView.inputDelegate?.textWillChange(textView)
        let storage = textView.textStorage
        func run() {
            storage.beginEditing()
            edit(storage)
            storage.endEditing()
        }
        if keep { keepingUndo(run) } else { run() }
        textView.inputDelegate?.textDidChange(textView)
    }

    func keepingUndo<T>(_ body: () -> T) -> T {
        MarkdownUndoKeep.during(activeUndo, body)
    }

    /// What an edit of `range` (its characters, the selection, typing and trailing attributes) undoes to; pass it to
    /// `endExactUndo` once the edit is made.
    func beginExactUndo(_ range: NSRange) -> MarkdownUndoState {
        MarkdownUndoState(range: range, expected: "", text: textView.textStorage.attributedSubstring(from: range),
                          selection: textView.selectedRange, typing: textView.typingAttributes, trailing: trailingAttributes)
    }

    /// Registers the edit since `beginExactUndo` as one undo step: its characters now take `newLength` units from the
    /// same place. A step of its own on the undo stack, so UIKit's typing step before it is not carried on over it.
    func endExactUndo(_ before: MarkdownUndoState, newLength: Int, name: String) {
        let storage = textView.textStorage
        let now = NSRange(location: before.range.location, length: newLength)
        guard NSMaxRange(now) <= storage.length else { return }
        var state = before
        state.range = now
        state.expected = storage.attributedSubstring(from: now).string
        state.context = Self.context(around: now, in: storage.string as NSString)
        activeUndo.registerUndo(withTarget: self) { $0.restoreMarkdown(state, name: name) }
        activeUndo.setActionName(name)
        updateUndo()
    }

    /// The characters on both sides of `range` (a paragraph break or the text's end counts): an undo checks them too,
    /// so an empty range (a paragraph emptied at the end) is not restored somewhere else.
    static func context(around range: NSRange, in ns: NSString) -> String {
        let before = range.location > 0 ? ns.substring(with: NSRange(location: range.location - 1, length: 1)) : "^"
        let after = NSMaxRange(range) < ns.length ? ns.substring(with: NSRange(location: NSMaxRange(range), length: 1)) : "$"
        return before + after
    }

    /// Undo and redo of `replaceForMarkdown`: puts `state` back when the text there is still what the change left.
    /// Comments are not on the undo stack: the marks the text has now stay on the characters both versions share.
    private func restoreMarkdown(_ state: MarkdownUndoState, name: String) {
        let storage = textView.textStorage
        let ns = storage.string as NSString
        guard canEdit, NSMaxRange(state.range) <= storage.length, ns.substring(with: state.range) == state.expected,
              Self.context(around: state.range, in: ns) == state.context else { return }
        let current = storage.attributedSubstring(from: state.range)
        let inverse = MarkdownUndoState(range: NSRange(location: state.range.location, length: state.text.length),
                                        expected: state.text.string, text: current,
                                        selection: textView.selectedRange, typing: textView.typingAttributes,
                                        trailing: trailingAttributes)
        // Paired closers are offsets into the text before this: forgotten.
        markdownClosers.removeAll()
        let restored = Self.carryingComments(from: current, to: state.text)
        editStorage { $0.replaceCharacters(in: state.range, with: restored) }
        trailingAttributes = state.trailing
        afterMarkdownChange(selection: state.selection, typing: state.typing)
        var redo = inverse
        redo.context = Self.context(around: NSRange(location: state.range.location, length: restored.length),
                                    in: storage.string as NSString)
        activeUndo.registerUndo(withTarget: self) { $0.restoreMarkdown(redo, name: name) }
        activeUndo.setActionName(name)
        updateUndo()
    }

    /// `old` with the comment marks of `current` on the characters both share: their common start and common end (a
    /// conversion only takes markers away, a Return only adds a break). Characters only `old` has get none.
    static func carryingComments(from current: NSAttributedString, to old: NSAttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: old)
        out.removeAttribute(.nibComments, range: NSRange(location: 0, length: out.length))
        let a = Array(current.string.utf16), b = Array(old.string.utf16)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        func copy(_ from: Int, _ to: Int, _ length: Int) {
            guard length > 0 else { return }
            current.enumerateAttribute(.nibComments, in: NSRange(location: from, length: length)) { v, r, _ in
                if let v { out.addAttribute(.nibComments, value: v, range: NSRange(location: to + r.location - from, length: r.length)) }
            }
        }
        copy(0, 0, prefix)
        copy(a.count - suffix, b.count - suffix, suffix)
        // An inline conversion takes markers from both ends (`**x**` and `x`): the shorter is inside the longer.
        if prefix == 0, suffix == 0, !a.isEmpty, !b.isEmpty {
            let inOld = (old.string as NSString).range(of: current.string)
            if inOld.location != NSNotFound {
                copy(0, inOld.location, a.count)
            } else {
                let inCurrent = (current.string as NSString).range(of: old.string)
                if inCurrent.location != NSNotFound { copy(inCurrent.location, 0, b.count) }
            }
        }
        return out
    }

    private func afterMarkdownChange(selection: NSRange, typing: [NSAttributedString.Key: Any]?) {
        let len = textView.textStorage.length
        attachHosts()
        textView.selectedRange = NSRange(location: min(selection.location, len),
                                         length: min(selection.length, len - min(selection.location, len)))
        if let typing { textView.typingAttributes = typing }
        relayout()
        updateHint()
        docSidebar.setNeedsReload()
        markEdited()
        finder.documentChanged()
        liveCount.setNeedsUpdate()
        updateFormatBar(force: true)
    }

    // MARK: List keys

    /// Return in an empty list item: a nested item moves out one level, a top-level one leaves the list.
    /// True when it outdented.
    func outdentEmptyNestedItem(attrs: [NSAttributedString.Key: Any]) -> Bool {
        let loc = textView.selectedRange.location
        let level = isTrailingEmpty(loc) ? trailingAttributes[.nibIndent] as? Int ?? 0 : attrs[.nibIndent] as? Int ?? 0
        guard level > 0 else { return false }
        indent(by: -1)
        return true
    }

    var markdownKeyCommands: [UIKeyCommand] {
        // Tab as a command too: a hardware keyboard's Tab on the iPad otherwise moves the focus instead of typing.
        let tab = UIKeyCommand(title: "Increase Indent", action: #selector(tabKey), input: "\t", modifierFlags: [])
        tab.wantsPriorityOverSystemBehavior = true
        let outdent = UIKeyCommand(title: "Decrease Indent", action: #selector(shiftTabKey), input: "\t", modifierFlags: .shift)
        outdent.wantsPriorityOverSystemBehavior = true
        let lineBreak = UIKeyCommand(title: "Line Break", action: #selector(lineBreakKey), input: "\r", modifierFlags: .shift)
        lineBreak.wantsPriorityOverSystemBehavior = true
        let check = UIKeyCommand(title: "Toggle Check", action: #selector(toggleCheckKey), input: "l", modifierFlags: .command)
        return [tab, outdent, lineBreak, check]
    }

    /// Tab: list items and paragraphs indent, anything else takes a tab character (as typing it did).
    @objc func tabKey() {
        guard textView.isFirstResponder, canEdit else { return }
        let type = blockType(at: textView.selectedRange.location)
        if type.isListItem || type == .paragraph, !isDocumentTitle(textView.selectedRange.location) {
            indent(by: 1)
        } else {
            textView.insertText("\t")
        }
    }

    /// The list keys act on the document's text only: a table cell or a field keeps its own Tab and Return.
    func markdownKeyApplies(_ action: Selector) -> Bool? {
        let own: [Selector] = [#selector(tabKey), #selector(shiftTabKey), #selector(lineBreakKey), #selector(toggleCheckKey)]
        guard own.contains(action) else { return nil }
        // The Mac's slash menu takes Tab to pick its row.
        if action == #selector(tabKey), pointerSlash != nil { return false }
        return textView.isFirstResponder && canEdit
    }

    @objc func shiftTabKey() {
        guard textView.isFirstResponder, canEdit else { return }
        indent(by: -1)
    }

    /// Shift-Return: a new line inside the paragraph (a line separator), no new block; in a list item the line lines
    /// up under the item's text.
    @objc func lineBreakKey() {
        guard textView.isFirstResponder, canEdit else { return }
        let loc = textView.selectedRange.location
        let type = blockType(at: loc)
        // Only body text, list items and quotes break inside the paragraph; the title, headings and code take a Return.
        if (type == .paragraph || type == .quote || type.isListItem) && !(isDocumentTitle(loc) && paragraphRange(at: loc).location == 0) {
            textView.insertText("\u{2028}")
        } else if textView(textView, shouldChangeTextIn: textView.selectedRange, replacementText: "\n") {
            // A Return as the Return key gives it (the delegate makes the break itself and answers false; only a code
            // block's plain break is left to the text view).
            textView.insertText("\n")
        }
    }

    /// Cmd-L: a paragraph becomes a check item; a check item is ticked, or unticked.
    @objc func toggleCheckKey() {
        guard textView.isFirstResponder, canEdit, formatCell == nil else { return }
        let loc = textView.selectedRange.location
        guard blockType(at: loc) == .check else { return setBlockType(.check) }
        let paragraphs = selectedParagraphs.filter { $0.length > 0 }
        guard !paragraphs.isEmpty else {
            // The empty last paragraph: its block is the trailing one.
            if isTrailingEmpty(loc) {
                let t = trailingAttributes
                let b = TextBlock(id: t[.nibBlockID] as? String ?? UUID().uuidString, type: .check, indent: t[.nibIndent] as? Int ?? 0,
                                  checked: !(t[.nibChecked] as? Bool ?? false), paragraphFormat: Self.paragraphFormat(t))
                setTrailingBlock(TextStyles.attributes(for: b), name: b.checked == true ? "Check" : "Uncheck")
            }
            return
        }
        let s = textView.textStorage
        let first = s.attributes(at: paragraphs[0].location, effectiveRange: nil)
        let on = !(first[.nibChecked] as? Bool ?? false)
        let span = Self.union(paragraphs)
        let before = s.attributedSubstring(from: span)
        let sel = textView.selectedRange
        s.beginEditing()
        for pr in paragraphs where TextBlockType(rawValue: s.attribute(.nibBlockType, at: pr.location, effectiveRange: nil) as? String ?? "") == .check {
            setChecked(on, paragraph: pr)
        }
        s.endEditing()
        textView.selectedRange = sel
        // Typing in the item goes on with its new state (an empty item's first character carries it).
        if sel.length == 0, let pr = paragraphs.first(where: { NSLocationInRange(sel.location, $0) || sel.location == NSMaxRange($0) }) {
            var typing = textView.typingAttributes
            let a = s.attributes(at: pr.location, effectiveRange: nil)
            for key in [NSAttributedString.Key.nibChecked, .strikethroughStyle, .foregroundColor] { typing[key] = a[key] }
            textView.typingAttributes = typing
        }
        registerAttributeUndo(before, at: span, name: on ? "Check" : "Uncheck")
        relayout()
        markEdited()
    }
}

#if DEBUG
extension TextDocumentViewController {
    /// DEBUG, with `-NibMarkdownState`: the blocks as `type[,indent][,x]:text{marks}` joined by ` | `, the selection
    /// after `@`, as the label of `textdoc.mdstate`, so UI tests and the Mac probe read what typing made.
    func markdownStateNote() {
        guard ProcessInfo.processInfo.arguments.contains("-NibMarkdownState") else { return }
        let id = "textdoc.mdstate"
        let label: UILabel
        if let l = view.subviews.first(where: { $0.accessibilityIdentifier == id }) as? UILabel {
            label = l
        } else {
            label = UILabel(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
            label.accessibilityIdentifier = id
            label.alpha = 0.02
            view.addSubview(label)
        }
        let doc = TextStyles.document(from: textView.textStorage, base: TextDocument(blocks: []), trailing: trailingAttributes)
        let blocks = doc.blocks.map { b -> String in
            var head = b.type.rawValue
            if b.indent != 0 { head += ",\(b.indent)" }
            if b.checked == true { head += ",x" }
            let marks = b.runs.compactMap { r -> String? in
                var m: [String] = []
                if r.bold == true { m.append("b") }
                if r.italic == true { m.append("i") }
                if r.strike == true { m.append("s") }
                if r.highlight != nil { m.append("h") }
                if case .bool(true)? = r.extra["code"] { m.append("c") }
                if let l = r.link?.url { m.append("l=\(l)") }
                return m.isEmpty ? nil : "\(m.joined(separator: "+"))@\(r.start)-\(r.start + r.length)"
            }
            let text = b.text.replacingOccurrences(of: "\u{2028}", with: "\\L").replacingOccurrences(of: "\u{FFFC}", with: "")
            return "\(head):\(text)" + (marks.isEmpty ? "" : "{\(marks.joined(separator: " "))}")
        }
        let sel = textView.selectedRange
        label.accessibilityLabel = blocks.joined(separator: " | ") + " @\(sel.location),\(sel.length)"
    }
}
#endif

extension TextDocumentViewController {
    /// Changes the block of the empty last paragraph (it has no characters, so the block is `trailingAttributes`), as
    /// one undo step.
    func setTrailingBlock(_ attrs: [NSAttributedString.Key: Any], name: String) {
        let old = trailingAttributes
        trailingAttributes = attrs
        if isTrailingEmpty(textView.selectedRange.location) { textView.typingAttributes = attrs }
        relayout()
        markEdited()
        activeUndo.registerUndo(withTarget: self) { me in
            guard me.canEdit else { return }
            me.setTrailingBlock(old, name: name)
        }
        activeUndo.setActionName(name)
        updateUndo()
    }
}

/// What `replaceForMarkdown` puts back on undo.
struct MarkdownUndoState {
    /// Where the change's characters are now, and what they read.
    var range: NSRange
    var expected: String
    /// The characters before the change.
    var text: NSAttributedString
    var selection: NSRange
    var typing: [NSAttributedString.Key: Any]
    var trailing: [NSAttributedString.Key: Any]
    /// The characters on both sides of `range` when the step was made (`context(around:in:)`).
    var context = ""
}
