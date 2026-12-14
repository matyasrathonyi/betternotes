import UIKit
import NibFormat

/// The text document's formatting at iPhone width (`PhoneLayout`): a row
/// of the common formats over the keyboard (format, bold, italic, underline, bullet list, indents, hide keyboard) and
/// a format sheet with Text and Paragraph tabs. The sheet shows `TextFormatControls`' own items (font, size,
/// alignment, spacing, indents) in the app's dark bars, so the iPad's floating bar and the phone sheet are one set.
/// The iPad layout does not change: none of this is made unless `PhoneLayout.isOn`.
extension TextDocumentViewController {
    static let phoneRowHeight: CGFloat = 44

    /// The row over the keyboard while the text is being edited (phone only).
    var phoneRowShown: Bool {
        guard let row = phoneFormatRow else { return false }
        return !row.isHidden
    }

    func installPhoneFormat() {
        guard PhoneLayout.isOn else { return }
        let row = PhoneFormatRow(editor: self)
        row.isHidden = true
        view.addSubview(row)
        phoneFormatRow = row
    }

    /// Shows or hides the row and refreshes its states and the open sheet's (from `updateFormatBar`).
    func updatePhoneFormat() {
        guard let row = phoneFormatRow else { return }
        let show = (textView.isFirstResponder || formatCell?.cell.isFirstResponder == true) && canEdit
            && !findInteraction.isFindNavigatorVisible
        if row.isHidden == show {
            row.isHidden = !show
            view.setNeedsLayout()
        }
        let state = phoneState()
        if show { row.update(state) }
        phoneFormatSheet?.update(state)
    }

    /// Over the keyboard, or at the bottom of the safe area with no keyboard on screen (a hardware keyboard).
    func layoutPhoneFormatRow() {
        guard let row = phoneFormatRow, !row.isHidden else { return }
        let bottom = min(keyboardTop, view.bounds.maxY - view.safeAreaInsets.bottom)
        let frame = CGRect(x: 0, y: bottom - Self.phoneRowHeight, width: view.bounds.width, height: Self.phoneRowHeight)
        if row.frame != frame { row.frame = frame }
        view.bringSubviewToFront(row)
    }

    /// What the phone controls show: the format bar's state, the character traits at the selection's start (what typing
    /// uses at a caret) and the block's type. Enabled while the document can be written, also while the sheet has the
    /// keyboard put away.
    struct PhoneState: Equatable {
        var format: FormatState
        var bold = false, italic = false, underline = false, strike = false
        var type: TextBlockType = .paragraph
    }

    func phoneState() -> PhoneState {
        if let (table, cell) = formatCell {
            let run = table.formatState(of: cell).run
            var state = PhoneState(format: formatState())
            state.bold = run.bold == true
            state.italic = run.italic == true
            state.underline = run.underline == true
            state.strike = run.strike == true
            return state
        }
        var format = formatState()
        let s = textView.textStorage
        let sel = textView.selectedRange
        let type = blockType(at: min(sel.location, s.length))
        format.enabled = canEdit && !type.isAtomic
        let attrs: [NSAttributedString.Key: Any] = sel.length > 0 && sel.location < s.length
            ? s.attributes(at: sel.location, effectiveRange: nil)
            : (phonePendingTyping.map { $0.location == sel.location ? $0.attributes : nil } ?? nil) ?? textView.typingAttributes
        let traits = (attrs[.font] as? UIFont)?.fontDescriptor.symbolicTraits ?? []
        var state = PhoneState(format: format)
        state.bold = traits.contains(.traitBold)
        state.italic = traits.contains(.traitItalic)
        state.underline = (attrs[.underlineStyle] as? Int ?? 0) != 0
        state.strike = (attrs[.strikethroughStyle] as? Int ?? 0) != 0
        state.type = isTrailingEmpty(sel.location) ? TextBlockType(rawValue: trailingAttributes[.nibBlockType] as? String ?? "paragraph") : type
        return state
    }

    // MARK: Actions (the row and the sheet)

    /// Bold or italic: the selection, or what is typed next at a caret.
    func phoneToggleTrait(_ trait: UIFontDescriptor.SymbolicTraits) {
        guard canEdit else { return }
        if formatCell != nil {
            toggleTrait(trait)
        } else if textView.selectedRange.length > 0 {
            toggleTrait(trait)
        } else if let font = textView.typingAttributes[.font] as? UIFont {
            var t = font.fontDescriptor.symbolicTraits
            if t.contains(trait) { t.remove(trait) } else { t.insert(trait) }
            if let d = font.fontDescriptor.withSymbolicTraits(t) {
                textView.typingAttributes[.font] = UIFont(descriptor: d, size: font.pointSize)
            }
            holdTyping()
        }
        updateFormatBar(force: true)
    }

    /// Underline or strikethrough: the selection, or what is typed next at a caret.
    func phoneToggleLine(_ key: NSAttributedString.Key) {
        guard canEdit else { return }
        let value = NSUnderlineStyle.single.rawValue
        if formatCell != nil {
            toggleInline(key, value: value)
            return
        }
        if textView.selectedRange.length > 0 {
            toggleInline(key, value: value)
        } else if textView.typingAttributes[key] != nil {
            textView.typingAttributes[key] = nil
        } else {
            textView.typingAttributes[key] = value
        }
        if textView.selectedRange.length == 0 { holdTyping() }
        updateFormatBar(force: true)
    }

    /// Keeps the caret's changed typing attributes for the next characters typed there.
    private func holdTyping() {
        phonePendingTyping = (textView.selectedRange.location, textView.typingAttributes)
    }

    /// Before an insertion at the held caret: its attributes again, and the hold moves on past the typed text.
    func applyPhonePendingTyping(range: NSRange, text: String) {
        guard let p = phonePendingTyping else { return }
        guard range.length == 0, range.location == p.location, text != "\n" else { phonePendingTyping = nil; return }
        var typing = textView.typingAttributes
        // The family and size go with the font, so what is saved (`nibFontFamily`, `nibFontSize`) is what is drawn.
        for key in [NSAttributedString.Key.font, .nibFontFamily, .nibFontSize, .underlineStyle, .strikethroughStyle] {
            typing[key] = p.attributes[key]
        }
        textView.typingAttributes = typing
        phonePendingTyping = (p.location + (text as NSString).length, typing)
    }

    /// A list type on or off (off goes back to a paragraph).
    func phoneToggleList(_ type: TextBlockType) {
        let current = phoneState().type
        setBlockType(current == type ? .paragraph : type)
        updateFormatBar(force: true)
    }

    func phoneSetColor(_ color: UIColor?) {
        setColor(color)
        updateFormatBar(force: true)
    }

    // MARK: The sheet

    /// The format sheet at the medium detent. The keyboard goes while it is open (it would cover the sheet) and comes
    /// back when it closes; the selection stays, scrolled into the part of the text the sheet leaves.
    func showPhoneFormatSheet() {
        guard canEdit, phoneFormatSheet == nil else { return }
        let sheet = PhoneFormatSheet(editor: self)
        phoneFormatSheet = sheet
        let cell = formatCell?.cell
        sheet.modalPresentationStyle = .pageSheet
        if let p = sheet.sheetPresentationController {
            p.detents = [.medium(), .large()]
            p.prefersGrabberVisible = true
            p.largestUndimmedDetentIdentifier = .medium
            p.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        // In a table cell the sheet formats that cell (`formatCell` holds it while the sheet is open).
        // The caret's typing attributes as typing would use them (`restoreNibTypingKeys`), held over the keyboard
        // going and put back after it, so the sheet shows the caret's family and its actions start from it.
        if cell == nil { restoreNibTypingKeys() }
        let typing = cell == nil && textView.selectedRange.length == 0 ? textView.typingAttributes : nil
        if let cell { cell.resignFirstResponder() } else { textView.resignFirstResponder() }
        if let typing { textView.typingAttributes = typing }
        phoneSheetCover = view.bounds.height / 2
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if cell == nil, let range = textView.selectedTextRange {
            let caret = textView.caretRect(for: range.start)
            textView.scrollRectToVisible(caret.insetBy(dx: 0, dy: -24), animated: true)
        }
        sheet.update(phoneState())
        presentOnTop(sheet)
    }

    func phoneFormatSheetClosed() {
        let cell = focusedTable.flatMap { t in focusedCell.flatMap { t.owns($0) && t.window != nil ? $0 : nil } }
        phoneFormatSheet = nil
        phoneSheetCover = 0
        view.setNeedsLayout()
        guard canEdit else { return }
        if let cell, !textView.isFirstResponder {
            let sel = cell.selectedRange
            let pending = cell.pendingTyping
            cell.becomeFirstResponder()
            cell.selectedRange = sel
            if let pending, sel.length == 0 { cell.typingAttributes = pending }
            cell.pendingTyping = nil
        } else if !textView.isFirstResponder {
            // What the sheet left for the caret (a font, size or style picked there), back after UIKit resets it.
            let sel = textView.selectedRange, typing = textView.typingAttributes
            textView.becomeFirstResponder()
            if textView.selectedRange == sel, sel.length == 0 { textView.typingAttributes = typing }
        }
    }
}

// MARK: The row over the keyboard

/// The toolbar over the iPhone keyboard: format sheet, bold, italic, underline, bullet list, indents, and
/// hide the keyboard. The tool row's colours and buttons (`ChromeButton`); a selected format shows the selected tile.
final class PhoneFormatRow: UIView {
    private weak var editor: TextDocumentViewController?
    private var buttons: [String: UIButton] = [:]

    init(editor: TextDocumentViewController) {
        self.editor = editor
        super.init(frame: .zero)
        accessibilityIdentifier = "textdoc.phoneRow"
        backgroundColor = EditorPalette.toolRow
        let hairline = UIView()
        hairline.backgroundColor = EditorPalette.toolRowHairline
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)
        let hairlineHeight = hairline.heightAnchor.constraint(equalToConstant: 1)
        DisplayPixel.hairline(hairlineHeight, of: hairline)
        let typingRow = PhoneCompanion.typingRow
        var items: [(String, String, String, (TextDocumentViewController) -> Void)] = [
            ("format", "textformat", "Format", { $0.showPhoneFormatSheet() }),
            ("bold", "bold", "Bold", { $0.phoneToggleTrait(.traitBold) }),
            ("italic", "italic", "Italic", { $0.phoneToggleTrait(.traitItalic) }),
            ("underline", "underline", "Underline", { $0.phoneToggleLine(.underlineStyle) }),
            ("list", "list.bullet", "Bullet List", { $0.phoneToggleList(.bullet) }),
            ("outdent", "decrease.indent", "Decrease Indent", { $0.indent(by: -1) }),
            ("indent", "increase.indent", "Increase Indent", { $0.indent(by: 1) }),
            ("hideKeyboard", "keyboard.chevron.compact.down", "Hide Keyboard", { editor in
                editor.formatCell?.cell.resignFirstResponder()
                editor.textView.resignFirstResponder()
            }),
        ]
        // `PhoneCompanion.typingRow`: undo and redo after Aa, the insert tools after the formats (the tool row is gone
        // while typing); the row scrolls sideways, and Hide Keyboard stays at its end.
        var hide: (String, String, String, (TextDocumentViewController) -> Void)?
        if typingRow {
            hide = items.removeLast()
            items.insert(contentsOf: [
                ("undo", "arrow.uturn.backward", "Undo", { $0.undo() }),
                ("redo", "arrow.uturn.forward", "Redo", { $0.redo() }),
            ], at: 1)
            items += [
                ("table", "tablecells", "Table", { $0.insertTable() }),
                ("image", "image", "Image", { _ in }),
                ("record", "record", "Record", { $0.phoneRecord() }),
            ]
        }
        func button(_ item: (String, String, String, (TextDocumentViewController) -> Void)) -> UIButton {
            let (id, symbol, label, action) = item
            let b = ChromeButton.make(symbol: symbol, id: "textdoc.phone.\(id)", label: label, pointSize: 18) { [weak self] in
                guard let editor = self?.editor else { return }
                action(editor)
            }
            // Image: Photos or Files, the tool row's own menu.
            if id == "image", let menu = editor.imageButton?.menu {
                b.menu = menu
                b.showsMenuAsPrimaryAction = true
            }
            ChromeButton.size(b, typingRow ? 44 : 38, typingRow ? 44 : 36)
            buttons[id] = b
            return b
        }
        let stack = UIStackView()
        stack.distribution = .equalSpacing
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        for item in items {
            if typingRow, item.0 == "undo" || item.0 == "bold" || item.0 == "table" { stack.addArrangedSubview(Self.divider()) }
            stack.addArrangedSubview(button(item))
        }
        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairlineHeight,
        ])
        guard typingRow, let hide else {
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            return
        }
        stack.distribution = .fill
        stack.spacing = 2
        let scroll = ButtonRowScroll()
        scroll.accessibilityIdentifier = "textdoc.phoneRow.scroll"
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.delaysContentTouches = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let hideButton = button(hide)
        hideButton.translatesAutoresizingMaskIntoConstraints = false
        let edge = Self.divider()
        edge.translatesAutoresizingMaskIntoConstraints = false
        for v in [scroll, edge, hideButton] as [UIView] { addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: edge.leadingAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            // The content is as wide as the buttons; wider than the row it scrolls, narrower it fills the row.
            stack.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor, constant: -12),
            edge.centerYAnchor.constraint(equalTo: centerYAnchor),
            hideButton.leadingAnchor.constraint(equalTo: edge.trailingAnchor, constant: 2),
            hideButton.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            hideButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        stack.distribution = .equalSpacing
    }

    /// A short vertical line between the row's groups.
    private static func divider() -> UIView {
        let line = UIView()
        line.backgroundColor = EditorPalette.toolRowHairline
        line.isAccessibilityElement = false
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 20)])
        return line
    }

    /// Undo and redo in the row (`PhoneCompanion.typingRow`), as the floating pill's.
    func updateUndo(canUndo: Bool, canRedo: Bool) {
        if let b = buttons["undo"], b.isEnabled != canUndo { b.isEnabled = canUndo }
        if let b = buttons["redo"], b.isEnabled != canRedo { b.isEnabled = canRedo }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ state: TextDocumentViewController.PhoneState) {
        let on = state.format.enabled
        for (id, b) in buttons where !["hideKeyboard", "undo", "redo"].contains(id) {
            // The insert tools follow the tool row's (Editing only, `TextDocSuggestions`).
            let insert = ["table", "image", "record"].contains(id)
            let enabled = insert ? on && !state.format.inCell && editor?.tableButton?.isEnabled != false
                : on && !(state.format.inCell && ["list", "outdent", "indent"].contains(id))
            if b.isEnabled != enabled { b.isEnabled = enabled }
        }
        let selected: [String: Bool] = ["bold": state.bold, "italic": state.italic, "underline": state.underline,
                                        "list": state.type == .bullet]
        for (id, value) in selected {
            guard let b = buttons[id], b.isSelected != value else { continue }
            b.isSelected = value
            if value { b.accessibilityTraits.insert(.selected) } else { b.accessibilityTraits.remove(.selected) }
        }
    }
}

/// A sideways row of buttons: a drag that starts on a button scrolls the row (a scroll view keeps a control's touch
/// by default, and this row is all buttons).
private final class ButtonRowScroll: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

// MARK: The format sheet

/// The iPhone format sheet: Text and Paragraph tabs. Text: paragraph style, bold, italic, underline,
/// strikethrough and colour, font, size. Paragraph: alignment and spacing, indents, lists and columns. The font, size,
/// alignment, spacing and indent controls are `TextFormatControls`' items, the iPad bar's own.
final class PhoneFormatSheet: UIViewController, UIColorPickerViewControllerDelegate {
    private weak var editor: TextDocumentViewController?
    private let tabs = UISegmentedControl(items: ["Text", "Paragraph"])
    private let textPage = UIStackView()
    private let paragraphPage = UIStackView()
    private var bars: [ObjectBar] = []
    private var last: TextDocumentViewController.PhoneState?

    init(editor: TextDocumentViewController) {
        self.editor = editor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = EditorPalette.panel
        view.accessibilityIdentifier = "textdoc.formatSheet"
        let title = UILabel()
        title.text = "Format"
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textAlignment = .center
        let close = ChromeButton.make(symbol: "xmark", id: "textdoc.formatSheet.close", label: "Close", pointSize: 15) { [weak self] in
            self?.dismiss(animated: true)
        }
        ChromeButton.size(close, 36, 36)
        tabs.selectedSegmentIndex = 0
        tabs.accessibilityIdentifier = "textdoc.formatSheet.tabs"
        tabs.addAction(UIAction { [weak self] _ in self?.showTab() }, for: .valueChanged)
        for page in [textPage, paragraphPage] {
            page.axis = .vertical
            page.spacing = 14
            page.alignment = .leading
        }
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        let pages = UIStackView(arrangedSubviews: [textPage, paragraphPage])
        pages.axis = .vertical
        for v in [title, close, tabs, scroll] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        pages.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(pages)
        let side: CGFloat = 16
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            title.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            tabs.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 16),
            tabs.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: side),
            tabs.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -side),
            scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pages.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            pages.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            pages.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: side),
            pages.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -side),
        ])
        showTab()
        if let editor { update(editor.phoneState(), force: true) }
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (self: Self, _) in
            if let state = self.last { self.update(state, force: true) }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentedViewController == nil, isBeingDismissed || presentingViewController == nil { editor?.phoneFormatSheetClosed() }
    }

    private func showTab() {
        textPage.isHidden = tabs.selectedSegmentIndex != 0
        paragraphPage.isHidden = tabs.selectedSegmentIndex != 1
    }

    /// Fills both pages from `state` (the controls are rebuilt only when the state changed).
    func update(_ state: TextDocumentViewController.PhoneState, force: Bool = false) {
        guard isViewLoaded, let editor, force || state != last else { return }
        last = state
        var shared: [String: ObjectBar.Item] = [:]
        for item in TextFormatControls.items(state.format, editor: editor) {
            if let id = Self.id(of: item) { shared[id] = item }
        }
        func pick(_ ids: [String]) -> [ObjectBar.Item] { ids.compactMap { shared[$0] } }
        let text: [(String, [ObjectBar.Item])] = [
            ("Style", pick(["textdoc.style"])),
            ("Text", [
                .button(id: "textdoc.bold", symbol: "bold", label: "Bold", style: state.bold ? .selected : .normal) { [weak editor] in
                    editor?.phoneToggleTrait(.traitBold)
                },
                .button(id: "textdoc.italic", symbol: "italic", label: "Italic", style: state.italic ? .selected : .normal) { [weak editor] in
                    editor?.phoneToggleTrait(.traitItalic)
                },
                .button(id: "textdoc.underline", symbol: "underline", label: "Underline",
                        style: state.underline ? .selected : .normal) { [weak editor] in editor?.phoneToggleLine(.underlineStyle) },
                .button(id: "textdoc.strikethrough", symbol: "strikethrough", label: "Strikethrough",
                        style: state.strike ? .selected : .normal) { [weak editor] in editor?.phoneToggleLine(.strikethroughStyle) },
                .button(id: "textdoc.link", symbol: "link", label: "Link") { [weak self, weak editor] in
                    // The link editor opens by the text once the sheet is gone.
                    self?.dismiss(animated: true) { editor?.showLinkEditor() }
                },
                .divider,
                .color(id: "textdoc.color", label: "Text Color", color: nil, wheel: false) { [weak self] _ in self?.pickColor() },
            ]),
            ("Font", pick(["textdoc.font"])),
            ("Size", pick(["textdoc.size.down", "textdoc.size", "textdoc.size.up"])),
        ]
        let paragraph: [(String, [ObjectBar.Item])] = [
            ("Alignment and Spacing", pick(["textdoc.align.left", "textdoc.align.center", "textdoc.align.right",
                                            "textdoc.align.justified", "textdoc.spacing"])),
            ("Indent", pick(["textdoc.indent.decrease", "textdoc.indent.increase"])),
            ("Lists", [
                listButton("list.bullet", "Bullet List", .bullet, state), listButton("list.number", "Numbered List", .number, state),
                listButton("toggleList", "Toggle List", .toggle, state), listButton("checklist", "Check List", .check, state),
                .divider,
                .button(id: "textdoc.columns", symbol: "rectangle.split.3x1", label: "Columns") { [weak self] in
                    self?.editor?.insertBlock(TextBlock(type: .columns, columns: [[], [], []]))
                    self?.dismiss(animated: true)
                },
            ]),
        ]
        bars = []
        fill(textPage, text, state: state.format)
        fill(paragraphPage, paragraph, state: state.format)
    }

    private func listButton(_ symbol: String, _ label: String, _ type: TextBlockType,
                            _ state: TextDocumentViewController.PhoneState) -> ObjectBar.Item {
        .button(id: "textdoc.list.\(type.rawValue)", symbol: symbol, label: label,
                style: state.type == type ? .selected : .normal) { [weak editor] in editor?.phoneToggleList(type) }
    }

    /// The phone held landscape (compact height): the groups go two to a row, so the Text page's Size and the
    /// Paragraph page's Lists show without scrolling.
    private var pairsGroups: Bool { traitCollection.verticalSizeClass == .compact }

    private func fill(_ page: UIStackView, _ rows: [(String, [ObjectBar.Item])], state: TextDocumentViewController.FormatState) {
        page.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var groups: [UIView] = []
        defer {
            if pairsGroups {
                for k in stride(from: 0, to: groups.count, by: 2) {
                    let row = UIStackView(arrangedSubviews: Array(groups[k..<min(k + 2, groups.count)]))
                    row.axis = .horizontal
                    row.spacing = 28
                    row.alignment = .top
                    page.addArrangedSubview(row)
                }
            } else {
                groups.forEach(page.addArrangedSubview)
            }
        }
        for (name, items) in rows where !items.isEmpty {
            let label = UILabel()
            label.text = name
            label.font = PopoverMetrics.sectionFont
            label.textColor = .secondaryLabel
            let bar = ObjectBar(id: "textdoc.formatSheet.\(name.lowercased().replacingOccurrences(of: " ", with: ""))")
            bar.sizesTitlesToFit = true
            bar.menuOpensAbove = { false }
            bar.layer.shadowOpacity = 0
            bar.setItems(items)
            for (id, b) in bar.buttons { b.isEnabled = TextFormatControls.isEnabled(id, state) }
            bars.append(bar)
            let group = UIStackView(arrangedSubviews: [label, bar])
            group.axis = .vertical
            group.spacing = 6
            group.alignment = .leading
            groups.append(group)
        }
    }

    private func pickColor() {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.delegate = self
        present(picker, animated: true)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        guard !continuously else { return }
        editor?.phoneSetColor(color)
    }

    static func id(of item: ObjectBar.Item) -> String? {
        switch item {
        case let .button(id, _, _, _, _), let .menu(id, _, _, _), let .color(id, _, _, _, _), let .square(id, _, _, _),
             let .pill(id, _, _, _), let .titleMenu(id, _, _, _): id
        case .divider: nil
        }
    }
}
