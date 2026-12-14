import UIKit
import NibFormat
import NibTextLayout

/// Paragraph and character formatting of the text document (FORMAT.md section 11): font family and size, alignment,
/// line spacing, space before and after, first-line and hanging indent, indent level. The controls (font menu, size
/// stepper, alignment group, line and paragraph spacing menu, indent buttons) are built from the notebook's floating
/// `ObjectBar`. `TextFormatControls` makes the items from the editor's state alone, so a later phone format sheet can
/// show the same set.
extension TextDocumentViewController {
    // MARK: State

    static func paragraphFormat(_ attrs: [NSAttributedString.Key: Any]) -> TextParagraphFormat {
        (attrs[.nibParagraphFormat] as? TextParagraphFormatBox)?.value ?? TextParagraphFormat()
    }

    /// What the controls show: the paragraph at the selection's start and the characters there (the typing attributes
    /// at a caret).
    struct FormatState: Equatable {
        var enabled: Bool
        var family: String?
        var size: Double
        var metrics: ParagraphMetrics
        var format: TextParagraphFormat
        /// The caret is in a table cell: character formatting and alignment apply, the paragraph controls do not.
        var inCell = false
        /// The paragraph's type, which the style picker names (`TextNamedStyles`).
        var type: TextBlockType = .paragraph
    }

    func formatState() -> FormatState {
        if let (table, cell) = formatCell {
            let (run, align) = table.formatState(of: cell)
            let size = run.size.flatMap { TextFonts.sizeRange.contains($0) ? $0 : nil } ?? EditorBlockHeights.tableCellFontSize
            let family = run.font.flatMap { TextFonts.families.contains($0) ? $0 : nil }
            let format = TextParagraphFormat(align: align)
            let metrics = TextLayoutStyle.editor.paragraphMetrics(type: .paragraph, indent: 0, format: format)
            return FormatState(enabled: true, family: family, size: size, metrics: metrics, format: format, inCell: true)
        }
        let s = textView.textStorage
        let sel = textView.selectedRange
        let block = blockAttributes(at: min(sel.location, s.length))
        let type = TextBlockType(rawValue: block[.nibBlockType] as? String ?? "paragraph")
        let format = Self.paragraphFormat(block)
        // A selection shows its first character; a caret what typing uses, except at a paragraph's start, where the
        // typing attributes are the block's and the character after the caret is what the paragraph shows.
        let ns = s.string as NSString
        let atParagraphStart = sel.length == 0 && sel.location < s.length && ns.character(at: sel.location) != 10
            && (sel.location == 0 || ns.character(at: sel.location - 1) == 10)
        let chars: [NSAttributedString.Key: Any] = (sel.length > 0 && sel.location < s.length) || atParagraphStart
            ? s.attributes(at: sel.location, effectiveRange: nil) : textView.typingAttributes
        let blockFont = TextStyles.font(for: type)
        let size = (chars[.nibFontSize] as? Double).flatMap { TextFonts.sizeRange.contains($0) ? $0 : nil } ?? Double(blockFont.pointSize)
        let family = (chars[.nibFontFamily] as? String).flatMap { TextFonts.families.contains($0) ? $0 : nil }
        let metrics = TextLayoutStyle.editor.paragraphMetrics(type: type, indent: block[.nibIndent] as? Int ?? 0, format: format)
        let shownType = isTrailingEmpty(sel.location)
            ? TextBlockType(rawValue: trailingAttributes[.nibBlockType] as? String ?? "paragraph") : type
        return FormatState(enabled: textView.isFirstResponder && canEdit && !type.isAtomic, family: family, size: size,
                           metrics: metrics, format: format, type: shownType)
    }

    // MARK: Paragraph formatting

    /// Changes the paragraph format of every text block the selection touches (the empty last paragraph and the caret's
    /// typing attributes too), then lays out and saves.
    func applyParagraphFormat(_ change: (inout TextParagraphFormat) -> Void) {
        guard canEdit else { return }
        if let (table, cell) = formatCell {
            // A cell has an alignment only.
            var f = TextParagraphFormat(align: table.formatState(of: cell).align)
            change(&f)
            table.setAlignment(f.align ?? .left, in: cell)
            updateFormatBar()
            return
        }
        let storage = textView.textStorage
        let sel = textView.selectedRange
        let paragraphs = selectedParagraphs
        let undoRange = Self.union(paragraphs)
        let before = storage.attributedSubstring(from: undoRange)
        storage.beginEditing()
        for pr in paragraphs {
            let trailing = pr.length == 0 && isTrailingEmpty(pr.location)
            var attrs = pr.length > 0 ? storage.attributes(at: pr.location, effectiveRange: nil)
                                      : (trailing ? trailingAttributes : textView.typingAttributes)
            let type = TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "paragraph")
            guard !type.isAtomic else { continue }
            var format = Self.paragraphFormat(attrs)
            change(&format)
            let style = TextStyles.paragraph(for: type, indent: attrs[.nibIndent] as? Int ?? 0, format: format)
            let box: TextParagraphFormatBox? = format.isEmpty ? nil : TextParagraphFormatBox(format)
            if pr.length > 0 {
                storage.addAttribute(.paragraphStyle, value: style, range: pr)
                if let box { storage.addAttribute(.nibParagraphFormat, value: box, range: pr) } else {
                    storage.removeAttribute(.nibParagraphFormat, range: pr)
                }
            }
            attrs[.paragraphStyle] = style
            attrs[.nibParagraphFormat] = box
            if trailing { trailingAttributes = attrs }
            if NSLocationInRange(sel.location, pr) || sel.location == NSMaxRange(pr) {
                var typing = textView.typingAttributes
                typing[.paragraphStyle] = style
                typing[.nibParagraphFormat] = box
                textView.typingAttributes = typing
            }
        }
        storage.endEditing()
        textView.selectedRange = sel
        registerAttributeUndo(before, at: undoRange, name: "Paragraph Format")
        relayout()
        markEdited()
        updateFormatBar()
    }

    func setAlignment(_ align: TextAlign) { applyParagraphFormat { $0.align = align } }
    func setLineSpacing(_ multiple: Double) { applyParagraphFormat { $0.lineSpacing = multiple } }
    func setSpaceBefore(_ points: Double?) { applyParagraphFormat { $0.spaceBefore = points } }
    func setSpaceAfter(_ points: Double?) { applyParagraphFormat { $0.spaceAfter = points } }

    /// The special indent: none, first line or hanging, by `points`.
    enum SpecialIndent { case none, firstLine, hanging }
    func setSpecialIndent(_ kind: SpecialIndent, points: Double = TextFormatControls.specialIndent) {
        applyParagraphFormat {
            $0.firstLineIndent = kind == .firstLine ? points : nil
            $0.hangingIndent = kind == .hanging ? points : nil
        }
    }

    func indent(by delta: Int) {
        guard canEdit, formatCell == nil else { return }
        let range = Self.union(selectedParagraphs)
        let before = textView.textStorage.attributedSubstring(from: range)
        changeIndent(by: delta)
        registerAttributeUndo(before, at: range, name: "Indent")
        updateFormatBar()
    }

    static func union(_ ranges: [NSRange]) -> NSRange {
        guard let first = ranges.first else { return NSRange(location: 0, length: 0) }
        return ranges.dropFirst().reduce(first) { NSUnionRange($0, $1) }
    }

    /// Undo for a change of attributes only (the characters stay): undo puts `old` back over `range`, and redo the
    /// changed attributes. Skipped when the characters there are no longer the same.
    func registerAttributeUndo(_ old: NSAttributedString, at range: NSRange, name: String) {
        guard range.length > 0, let undo = textView.undoManager else { return }
        undo.registerUndo(withTarget: self) { me in
            let storage = me.textView.textStorage
            guard me.canEdit, NSMaxRange(range) <= storage.length, storage.attributedSubstring(from: range).string == old.string else { return }
            let current = storage.attributedSubstring(from: range)
            // Comments are not on the undo stack: the marks there now stay (a comment added after the change keeps
            // its anchor when the change is undone).
            let marks = me.commentMarks(in: range)
            storage.beginEditing()
            old.enumerateAttributes(in: NSRange(location: 0, length: old.length)) { a, sub, _ in
                storage.setAttributes(a, range: NSRange(location: range.location + sub.location, length: sub.length))
            }
            me.restoreCommentMarks(marks, in: range)
            storage.endEditing()
            me.registerAttributeUndo(current, at: range, name: name)
            me.relayout()
            me.markEdited()
            me.updateFormatBar(force: true)
        }
        undo.setActionName(name)
    }

    // MARK: Character formatting

    /// Changes the font family and size of the selection, or of what is typed next at a caret. Inline code, inline
    /// equations and block attachments keep their faces.
    func changeFont(_ change: (inout String?, inout Double) -> Void) {
        guard canEdit else { return }
        if let (table, cell) = formatCell {
            if cell.selectedRange.length == 0 { cell.fontPicked = true }
            table.changeRuns(in: cell, name: "Font") { run in
                var family = run.font.flatMap { TextFonts.families.contains($0) ? $0 : nil }
                var size = run.size.flatMap { TextFonts.sizeRange.contains($0) ? $0 : nil } ?? EditorBlockHeights.tableCellFontSize
                change(&family, &size)
                size = min(TextFonts.sizeRange.upperBound, max(TextFonts.sizeRange.lowerBound, size))
                run.font = family
                run.size = size == EditorBlockHeights.tableCellFontSize ? nil : size
            }
            updateFormatBar()
            return
        }
        let storage = textView.textStorage
        let r = textView.selectedRange
        func restyle(_ a: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any]? {
            guard a[.nibInlineCode] == nil, a[.nibInlineEquation] == nil, a[.attachment] == nil else { return nil }
            let type = TextBlockType(rawValue: a[.nibBlockType] as? String ?? "paragraph")
            guard !type.isAtomic else { return nil }
            let blockFont = TextStyles.font(for: type)
            var family = (a[.nibFontFamily] as? String).flatMap { TextFonts.families.contains($0) ? $0 : nil }
            var size = (a[.nibFontSize] as? Double).flatMap { TextFonts.sizeRange.contains($0) ? $0 : nil } ?? Double(blockFont.pointSize)
            change(&family, &size)
            size = min(TextFonts.sizeRange.upperBound, max(TextFonts.sizeRange.lowerBound, size))
            let current = (a[.font] as? UIFont)?.fontDescriptor.symbolicTraits ?? []
            let base = blockFont.fontDescriptor.symbolicTraits
            let bold = current.contains(.traitBold) && !base.contains(.traitBold)
            let italic = current.contains(.traitItalic) && !base.contains(.traitItalic)
            let customSize: CGFloat? = size == Double(blockFont.pointSize) ? nil : CGFloat(size)
            var out: [NSAttributedString.Key: Any] = [:]
            out[.font] = TextStyles.runFont(block: blockFont, bold: bold, italic: italic, family: family, size: customSize)
            out[.nibFontFamily] = family
            out[.nibFontSize] = customSize.map(Double.init)
            return out
        }
        func merge(_ new: [NSAttributedString.Key: Any], into a: inout [NSAttributedString.Key: Any]) {
            a[.font] = new[.font]
            a[.nibFontFamily] = new[.nibFontFamily]
            a[.nibFontSize] = new[.nibFontSize]
        }
        if r.length == 0 {
            var typing = textView.typingAttributes
            if let new = restyle(typing) { merge(new, into: &typing); textView.typingAttributes = typing }
            typingFontPickedIn = paragraphRange(at: r.location).location
            if isTrailingEmpty(r.location), let new = restyle(trailingAttributes) { merge(new, into: &trailingAttributes) }
            updateFormatBar()
            return
        }
        let before = storage.attributedSubstring(from: r)
        storage.beginEditing()
        storage.enumerateAttributes(in: r) { a, sub, _ in
            guard let new = restyle(a) else { return }
            storage.addAttribute(.font, value: new[.font]!, range: sub)
            for key in [NSAttributedString.Key.nibFontFamily, .nibFontSize] {
                if let v = new[key] { storage.addAttribute(key, value: v, range: sub) } else { storage.removeAttribute(key, range: sub) }
            }
        }
        storage.endEditing()
        textView.selectedRange = r
        registerAttributeUndo(before, at: r, name: "Font")
        relayout()
        markEdited()
        updateFormatBar()
    }

    /// A named style (`TextNamedStyles`) or a quote or code block on the selected paragraphs: their type, so the look
    /// is the style's own; runs and paragraph formatting stay.
    func applyNamedStyle(_ type: TextBlockType) {
        setBlockType(type)
        updateFormatBar(force: true)
    }

    func setFontFamily(_ family: String?) { changeFont { f, _ in f = family } }
    func setFontSize(_ size: Double) { changeFont { _, s in s = size } }
    /// The size stepper: one point a step.
    func stepFontSize(_ delta: Double) { changeFont { _, s in s = (s + delta).rounded() } }

    // MARK: The bar

    func installFormatBar() {
        let bar = ObjectBar(id: "textdoc.formatbar")
        bar.menuOpensAbove = { false }
        bar.sizesTitlesToFit = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        formatBar = bar
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in self.updateFormatBar(force: true) }
        updateFormatBar(force: true)
    }

    func updateFormatBar(force: Bool = false) {
        updatePhoneFormat()
        guard let bar = formatBar else { return }
        // Phone widths get a format sheet in a later slice; the bar is for iPad and Mac widths.
        bar.isHidden = !canEdit || traitCollection.horizontalSizeClass == .compact
        setFormatStrip(shown: !bar.isHidden)
        let state = formatState()
        guard force || state != lastFormatState else { return }
        lastFormatState = state
        bar.setItems(TextFormatControls.items(state, editor: self))
        for (id, b) in bar.buttons { b.isEnabled = TextFormatControls.isEnabled(id, state) }
    }

    // MARK: Table cells

    /// The table cell the controls act on: the one being typed in, or while the phone's format sheet is open the one
    /// that was (the sheet takes the keyboard away).
    var formatCell: (table: TableBlockView, cell: TableCellTextView)? {
        guard canEdit, let table = focusedTable, let cell = focusedCell, table.window != nil, table.owns(cell),
              cell.isFirstResponder || phoneFormatSheet != nil else { return nil }
        return (table, cell)
    }

    func tableCellFocusChanged(_ table: TableBlockView, cell: TableCellTextView?) {
        if let cell {
            focusedTable = table
            focusedCell = cell
        } else if phoneFormatSheet == nil, focusedTable === table {
            focusedTable = nil
            focusedCell = nil
        }
        updateFormatEnabled()
        updateFormatBar()
    }

    func toggleCellTrait(_ trait: UIFontDescriptor.SymbolicTraits, _ target: (table: TableBlockView, cell: TableCellTextView)) {
        if trait == .traitBold { target.table.toggle(\.bold, in: target.cell, name: "Bold") }
        if trait == .traitItalic { target.table.toggle(\.italic, in: target.cell, name: "Italic") }
        updateFormatBar(force: true)
    }

    /// Underline, strikethrough and highlight in a cell (inline code is the document's).
    func toggleCellInline(_ key: NSAttributedString.Key, value: Any, _ target: (table: TableBlockView, cell: TableCellTextView)) {
        let run = target.table.formatState(of: target.cell).run
        switch key {
        case .underlineStyle: target.table.toggle(\.underline, in: target.cell, name: "Underline")
        case .strikethroughStyle: target.table.toggle(\.strike, in: target.cell, name: "Strikethrough")
        case .backgroundColor:
            let color = (value as? UIColor).map { RGBA($0) }
            let on = run.highlight == nil
            target.table.changeRuns(in: target.cell, name: "Highlight") { $0.highlight = on ? color : nil }
        default: return
        }
        updateFormatBar(force: true)
    }

    func setCellColor(_ color: UIColor?, _ target: (table: TableBlockView, cell: TableCellTextView)) {
        let rgba = color.flatMap { $0 == TextStyles.textColor ? nil : RGBA($0) }
        target.table.changeRuns(in: target.cell, name: "Text Color") { $0.rgba = rgba }
        updateFormatBar(force: true)
    }

    // MARK: Keyboard shortcuts

    var formatKeyCommands: [UIKeyCommand] {
        [
            UIKeyCommand(title: "Align Left", action: #selector(alignLeftKey), input: "l", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Align Center", action: #selector(alignCenterKey), input: "e", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Align Right", action: #selector(alignRightKey), input: "r", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Justify", action: #selector(justifyKey), input: "j", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Increase Indent", action: #selector(indentKey), input: "]", modifierFlags: .command),
            UIKeyCommand(title: "Decrease Indent", action: #selector(outdentKey), input: "[", modifierFlags: .command),
            UIKeyCommand(title: "Increase Font Size", action: #selector(biggerKey), input: ".", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Decrease Font Size", action: #selector(smallerKey), input: ",", modifierFlags: [.command, .shift]),
        ]
    }

    @objc func alignLeftKey() { setAlignment(.left) }
    @objc func alignCenterKey() { setAlignment(.center) }
    @objc func alignRightKey() { setAlignment(.right) }
    @objc func justifyKey() { setAlignment(.justified) }
    @objc func indentKey() { indent(by: 1) }
    @objc func outdentKey() { indent(by: -1) }
    @objc func biggerKey() { stepFontSize(1) }
    @objc func smallerKey() { stepFontSize(-1) }

    // MARK: Custom values

    /// The Custom Spacing dialog: line spacing, space before and after.
    func askCustomSpacing() {
        let m = formatState().metrics
        let alert = UIAlertController(title: "Custom Spacing", message: "Line spacing as a multiple, space in points.",
                                      preferredStyle: .alert)
        let fields: [(String, Double)] = [("Line spacing", m.lineHeightMultiple), ("Before", m.spacingBefore), ("After", m.spacingAfter)]
        for (name, value) in fields {
            alert.addTextField { t in
                t.placeholder = name
                t.text = TextFormatControls.number(value)
                t.keyboardType = .decimalPad
                t.accessibilityIdentifier = "textdoc.spacing.\(name.lowercased().replacingOccurrences(of: " ", with: ""))"
            }
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Apply", style: .default) { [weak self, weak alert] _ in
            let values = (alert?.textFields ?? []).map { TextFormatControls.parse($0.text) }
            guard values.count == 3 else { return }
            self?.applyParagraphFormat { f in
                if let v = values[0], TextParagraphFormat.lineSpacingRange.contains(v) { f.lineSpacing = v }
                if let v = values[1], TextParagraphFormat.spaceRange.contains(v) { f.spaceBefore = v }
                if let v = values[2], TextParagraphFormat.spaceRange.contains(v) { f.spaceAfter = v }
            }
        })
        presentOnTop(alert)
    }

    /// The Indent Amount dialog: the special indent and its amount.
    func askIndentation(_ kind: SpecialIndent) {
        let f = formatState().format
        let current = (kind == .firstLine ? f.firstLineIndent : f.hangingIndent) ?? TextFormatControls.specialIndent
        let alert = UIAlertController(title: kind == .firstLine ? "First Line Indent" : "Hanging Indent",
                                      message: "Amount in points.", preferredStyle: .alert)
        alert.addTextField { t in
            t.text = TextFormatControls.number(current)
            t.keyboardType = .decimalPad
            t.accessibilityIdentifier = "textdoc.indent.amount"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Apply", style: .default) { [weak self, weak alert] _ in
            guard let v = TextFormatControls.parse(alert?.textFields?.first?.text), TextParagraphFormat.indentRange.contains(v)
            else { return }
            self?.setSpecialIndent(v == 0 ? .none : kind, points: v)
        })
        presentOnTop(alert)
    }
}

/// The control set, made from the editor's state alone (the bar now, a phone format sheet later).
@MainActor enum TextFormatControls {
    /// The first-line and hanging indent, half an inch.
    static let specialIndent = 36.0
    /// The space added before or after a paragraph.
    static let addedSpace = 12.0
    static let lineSpacings: [(String, Double)] = [("Single", 1), ("1.15", 1.15), ("1.5", 1.5), ("Double", 2)]
    static let aligns: [(TextAlign, String, String)] = [(.left, "left", "Left Align"), (.center, "center", "Center Align"),
                                                         (.right, "right", "Right Align"), (.justified, "justified", "Justify")]

    /// Controls that do nothing in a table cell (paragraph spacing, indents, paragraph styles, lists, columns; Justify,
    /// which cells draw left-aligned, `EditorBlockHeights.cellAlign`).
    static let paragraphOnly: Set<String> = ["textdoc.spacing", "textdoc.indent.decrease", "textdoc.indent.increase",
                                             "textdoc.style", "textdoc.columns"]

    static func isEnabled(_ id: String, _ state: TextDocumentViewController.FormatState) -> Bool {
        state.enabled && !(state.inCell && (paragraphOnly.contains(id) || id.hasPrefix("textdoc.list.") || id == "textdoc.align.justified"))
    }

    static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    static func parse(_ text: String?) -> Double? {
        guard let t = text?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."), let v = Double(t),
              v.isFinite else { return nil }
        return v
    }

    static func alignSymbol(_ a: TextAlign) -> String {
        switch a {
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        case .justified: "text.justify"
        default: "text.alignleft"
        }
    }

    static func items(_ state: TextDocumentViewController.FormatState, editor: TextDocumentViewController) -> [ObjectBar.Item] {
        var items: [ObjectBar.Item] = [
            .titleMenu(id: "textdoc.style", title: TextNamedStyles.name(for: state.type), label: "Paragraph Style") { [weak editor] in
                styleMenu(state, editor: editor)
            },
            .divider,
            .titleMenu(id: "textdoc.font", title: state.family ?? "System", label: "Font") { [weak editor] in
                fontMenu(state, editor: editor)
            },
            .divider,
            .button(id: "textdoc.size.down", symbol: "minus", label: "Decrease Font Size") { [weak editor] in editor?.stepFontSize(-1) },
            .titleMenu(id: "textdoc.size", title: number(state.size), label: "Font Size") { [weak editor] in
                TextFonts.sizes.map { s in
                    UIAction(title: number(s), state: s == state.size ? .on : .off) { _ in editor?.setFontSize(s) }
                }
            },
            .button(id: "textdoc.size.up", symbol: "plus", label: "Increase Font Size") { [weak editor] in editor?.stepFontSize(1) },
            .divider,
        ]
        for (a, id, label) in aligns {
            items.append(.button(id: "textdoc.align.\(id)", symbol: alignSymbol(a), label: label,
                                 style: state.metrics.align == a ? .selected : .normal) { [weak editor] in editor?.setAlignment(a) })
        }
        items += [
            .menu(id: "textdoc.spacing", symbol: "arrow.up.and.down.text.horizontal", label: "Line & Paragraph Spacing") { [weak editor] in
                spacingMenu(state, editor: editor)
            },
            .divider,
            .button(id: "textdoc.indent.decrease", symbol: "decrease.indent", label: "Decrease Indent") { [weak editor] in
                editor?.indent(by: -1)
            },
            .button(id: "textdoc.indent.increase", symbol: "increase.indent", label: "Increase Indent") { [weak editor] in
                editor?.indent(by: 1)
            },
        ]
        return items
    }

    /// The paragraph styles with their keys, then the editor's quote and code blocks.
    static func styleMenu(_ state: TextDocumentViewController.FormatState, editor: TextDocumentViewController?) -> [UIMenuElement] {
        let named: [UIMenuElement] = TextNamedStyles.all.map { style in
            let a = UIAction(title: style.name, state: state.type == style.type ? .on : .off) { [weak editor] _ in
                editor?.applyNamedStyle(style.type)
            }
            if let key = style.shortcut { a.subtitle = "\u{2318}\u{2325}\(key)" }
            a.accessibilityIdentifier = "textdoc.style.\(style.type.rawValue)"
            return a
        }
        let blocks: [UIMenuElement] = [("Quote", TextBlockType.quote), ("Code", .code)].map { name, type in
            UIAction(title: name, state: state.type == type ? .on : .off) { [weak editor] _ in editor?.applyNamedStyle(type) }
        }
        return [UIMenu(options: .displayInline, children: named), UIMenu(options: .displayInline, children: blocks)]
    }

    static func fontMenu(_ state: TextDocumentViewController.FormatState, editor: TextDocumentViewController?) -> [UIMenuElement] {
        let system = UIAction(title: "System", state: state.family == nil ? .on : .off) { [weak editor] _ in editor?.setFontFamily(nil) }
        let families = TextFonts.families.map { name in
            UIAction(title: name, state: state.family == name ? .on : .off) { [weak editor] _ in editor?.setFontFamily(name) }
        }
        return [UIMenu(options: .displayInline, children: [system]), UIMenu(options: .displayInline, children: families)]
    }

    static func spacingMenu(_ state: TextDocumentViewController.FormatState, editor: TextDocumentViewController?) -> [UIMenuElement] {
        let m = state.metrics
        var lines: [UIMenuElement] = lineSpacings.map { title, v in
            UIAction(title: title, state: abs(m.lineHeightMultiple - v) < 0.001 ? .on : .off) { [weak editor] _ in editor?.setLineSpacing(v) }
        }
        if !lineSpacings.contains(where: { abs(m.lineHeightMultiple - $0.1) < 0.001 }) {
            lines.append(UIAction(title: "Custom: \(number(m.lineHeightMultiple))", state: .on) { _ in })
        }
        let before = m.spacingBefore > 0
            ? UIAction(title: "Remove Space Before Paragraph") { [weak editor] _ in editor?.setSpaceBefore(0) }
            : UIAction(title: "Add Space Before Paragraph") { [weak editor] _ in editor?.setSpaceBefore(addedSpace) }
        let after = m.spacingAfter > 0
            ? UIAction(title: "Remove Space After Paragraph") { [weak editor] _ in editor?.setSpaceAfter(0) }
            : UIAction(title: "Add Space After Paragraph") { [weak editor] _ in editor?.setSpaceAfter(addedSpace) }
        let f = state.format
        let special: [UIMenuElement] = [
            UIAction(title: "No Special Indent", state: f.firstLineIndent == nil && f.hangingIndent == nil ? .on : .off) { [weak editor] _ in
                editor?.setSpecialIndent(.none)
            },
            UIAction(title: "First Line Indent", state: f.firstLineIndent != nil ? .on : .off) { [weak editor] _ in
                editor?.setSpecialIndent(.firstLine)
            },
            UIAction(title: "Hanging Indent", state: f.hangingIndent != nil ? .on : .off) { [weak editor] _ in
                editor?.setSpecialIndent(.hanging)
            },
            UIAction(title: "Indent Amount\u{2026}") { [weak editor] _ in
                editor?.askIndentation(f.hangingIndent != nil ? .hanging : .firstLine)
            },
        ]
        var reset: [UIMenuElement] = [UIAction(title: "Custom Spacing\u{2026}") { [weak editor] _ in editor?.askCustomSpacing() }]
        if !f.isEmpty {
            reset.append(UIAction(title: "Clear Paragraph Formatting") { [weak editor] _ in
                editor?.applyParagraphFormat { $0 = TextParagraphFormat() }
            })
        }
        return [UIMenu(title: "Line Spacing", options: .displayInline, children: lines),
                UIMenu(options: .displayInline, children: [before, after]),
                UIMenu(title: "Indentation", options: .displayInline, children: special),
                UIMenu(options: .displayInline, children: reset)]
    }
}
