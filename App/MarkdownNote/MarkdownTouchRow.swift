import UIKit
import NibMarkdown

/// The row over the keyboard in a Markdown note by touch: the iPhone (`PhoneCompanion.typingRow`) and
/// the iPad with its on-screen keyboard. Built like the text
/// document's (`PhoneFormatRow`): 44 pt buttons, scrolling sideways, Hide Keyboard fixed at its end.
///
/// The commands and their order: Undo, Redo, Internal
/// Link, Embed, Tag, [Attach], Heading, Bold, Italic, Strikethrough, Highlight, Code, Quote, Comment, Link, Bullet
/// List, Numbered List, Check Box, then the indents (Decrease before Increase, as the text document's row). The row is
/// not configurable. Attach is `insertAttachment`, shown once something hooks it in. Every command is a Markdown key
/// (`MarkdownKeys`): a plain text edit through the editor's own edit path, one undo step each.
///
/// Undo and Redo are Edit > Undo and Redo as the Mac's Command-Z reaches them (`MarkdownTextView.undoFromMenu`,
/// `redoFromMenu`): grouped steps still running finish first (`finishGroupSteps`), then the note's own undo steps; no
/// undo of their own. All of it does nothing while the note takes no typing (marked text being composed, loading,
/// read only).
final class MarkdownTouchRow: UIView {
    static let height: CGFloat = 44

    /// On the iPhone with its typing row, and on the iPad (touch first, not the Mac).
    @MainActor static var isOn: Bool { PhoneCompanion.typingRow || (!PhoneLayout.isOn && !InputStyleMode.isPointerFirst) }

    /// The attachments feature's Insert Picture or File: when set, an Attach button after Tag runs it (the note, the
    /// button to anchor a menu or popover on). Nil: no button.
    @MainActor static var insertAttachment: ((MarkdownNoteViewController, UIView) -> Void)?

    private weak var editor: MarkdownNoteViewController?
    private var buttons: [String: UIButton] = [:]

    init(editor: MarkdownNoteViewController) {
        self.editor = editor
        super.init(frame: .zero)
        accessibilityIdentifier = "mdnote.phoneRow"
        backgroundColor = EditorPalette.toolRow
        let hairline = UIView()
        hairline.backgroundColor = EditorPalette.toolRowHairline
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)
        let hairlineHeight = hairline.heightAnchor.constraint(equalToConstant: 1)
        DisplayPixel.hairline(hairlineHeight, of: hairline)
        typealias Run = (MarkdownNoteViewController, UIView) -> Void
        typealias Item = (id: String, symbol: String, label: String, action: Run)
        func key(_ k: MarkdownKey) -> Run { { editor, _ in editor.markdownKey(k) } }
        var inserts: [Item] = [
            ("wikilink", Self.glyph("[[ ]]"), "Internal Link", key(.wikilink)),
            ("embed", Self.glyph("![[ ]]"), "Embed", key(.embed)),
            ("tag", Self.glyph("#"), "Tag", key(.tag)),
        ]
        // Always built, shown once something sets the hook (`update`): the note sets it after its chrome, so a row built
        // first would never get the button (the first note opened had none).
        inserts.append(("attach", "paperclip", "Attach", { editor, anchor in Self.insertAttachment?(editor, anchor) }))
        let groups: [[Item]] = [
            [("undo", "arrow.uturn.backward", "Undo", { e, _ in if e.canType { e.textView.undoFromMenu(nil) } }),
             ("redo", "arrow.uturn.forward", "Redo", { e, _ in if e.canType { e.textView.redoFromMenu(nil) } })],
            inserts,
            [("heading", Self.glyph("H"), "Heading", { _, _ in }),
             ("bold", "bold", "Bold", key(.bold)),
             ("italic", "italic", "Italic", key(.italic)),
             ("strikethrough", "strikethrough", "Strikethrough", key(.strike)),
             ("highlight", "highlighter", "Highlight", key(.highlight)),
             ("code", "curlybraces", "Code", key(.inlineCode)),
             ("quote", "text.quote", "Quote", key(.quote)),
             ("comment", "percent", "Comment", key(.comment)),
             ("link", "link", "Link", key(.link))],
            [("bulletList", "list.bullet", "Bullet List", key(.bulletList)),
             ("numberedList", "list.number", "Numbered List", key(.numberedList)),
             ("task", "checklist", "Check Box", key(.task)),
             ("outdent", "decrease.indent", "Decrease Indent", key(.shiftTab)),
             ("indent", "increase.indent", "Increase Indent", key(.indentLines))],
        ]
        func button(_ item: Item) -> UIButton {
            let b = ChromeButton.make(symbol: item.symbol, id: "mdnote.phone.\(item.id)", label: item.label, pointSize: 18)
            if let image = Self.glyphs[item.symbol] {
                b.configuration?.image = image
            }
            b.addAction(UIAction { [weak self, weak b] _ in
                guard let self, let b, let editor = self.editor else { return }
                item.action(editor, b)
                self.update()
            }, for: .primaryActionTriggered)
            ChromeButton.size(b, 44, 44)
            buttons[item.id] = b
            return b
        }
        let stack = UIStackView()
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (i, group) in groups.enumerated() {
            if i > 0 { stack.addArrangedSubview(Self.divider()) }
            group.forEach { stack.addArrangedSubview(button($0)) }
        }
        // Heading: a menu, No Heading and Heading 1 to 6 (the level the lines have is checked).
        if let heading = buttons["heading"] {
            heading.showsMenuAsPrimaryAction = true
            heading.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
                guard let editor = self?.editor else { return done([]) }
                let level = editor.activeFormats.heading
                done((0...6).map { n in
                    UIAction(title: n == 0 ? "No Heading" : "Heading \(n)", state: n == level ? .on : .off) { [weak self] _ in
                        self?.editor?.markdownKey(.heading(n))
                        self?.update()
                    }
                })
            }])
        }
        let scroll = RowScroll()
        scroll.accessibilityIdentifier = "mdnote.phoneRow.scroll"
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.delaysContentTouches = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let hide = button(("hideKeyboard", "keyboard.chevron.compact.down", "Hide Keyboard", { e, _ in e.textView.resignFirstResponder() }))
        hide.translatesAutoresizingMaskIntoConstraints = false
        let edge = Self.divider()
        edge.translatesAutoresizingMaskIntoConstraints = false
        for v in [scroll, edge, hide] as [UIView] { addSubview(v) }
        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairlineHeight,
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: edge.leadingAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            // As wide as the buttons; wider than the row it scrolls, narrower it spreads over the row.
            stack.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor, constant: -12),
            edge.centerYAnchor.constraint(equalTo: centerYAnchor),
            hide.leadingAnchor.constraint(equalTo: edge.trailingAnchor, constant: 2),
            hide.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            hide.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Undo and Redo as Command-Z would find them; the formats while the note takes typing, the ones that hold at the
    /// selection shown selected.
    func update() {
        guard let editor else { return }
        let typing = editor.canType
        let undo = editor.textView.undoManager
        let states: [String: Bool] = [
            "undo": typing && undo?.canUndo == true,
            "redo": typing && undo?.canRedo == true,
        ]
        for (id, b) in buttons where id != "hideKeyboard" {
            let on = states[id] ?? typing
            if b.isEnabled != on { b.isEnabled = on }
        }
        if let attach = buttons["attach"], attach.isHidden != (Self.insertAttachment == nil) {
            attach.isHidden = Self.insertAttachment == nil
        }
        let f = typing ? editor.activeFormats : MDActiveFormats()
        let selected: [String: Bool] = [
            "heading": f.heading > 0, "bold": f.bold, "italic": f.italic, "strikethrough": f.strike,
            "highlight": f.highlight, "code": f.code, "quote": f.quote, "bulletList": f.bulletList,
            "numberedList": f.numberedList, "task": f.checkedTask,
        ]
        for (id, value) in selected {
            guard let b = buttons[id], b.isSelected != value else { continue }
            b.isSelected = value
            if value { b.accessibilityTraits.insert(.selected) } else { b.accessibilityTraits.remove(.selected) }
        }
    }

    private static func divider() -> UIView {
        let line = UIView()
        line.backgroundColor = EditorPalette.toolRowHairline
        line.isAccessibilityElement = false
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 20)])
        return line
    }

    // MARK: Text glyphs

    /// Glyphs no symbol shows (`[[ ]]` for an internal link, `H` for headings), drawn as template
    /// images; keyed by the name passed in as the button's symbol.
    @MainActor private static var glyphs: [String: UIImage] = [:]

    @MainActor private static func glyph(_ text: String) -> String {
        let key = "glyph:" + text
        if glyphs[key] == nil {
            // Light, the weight of the row's symbols (`NibIcon.native`, the icon set's hairline): regular read heavier
            // than the icons beside it (iPhone simulator shots).
            let font = UIFont.systemFont(ofSize: text.count > 2 ? 14 : 19, weight: .light)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
            let size = (text as NSString).size(withAttributes: attrs)
            let image = UIGraphicsImageRenderer(size: CGSize(width: ceil(size.width), height: ceil(size.height))).image { _ in
                (text as NSString).draw(at: .zero, withAttributes: attrs)
            }
            glyphs[key] = image.withRenderingMode(.alwaysTemplate)
        }
        return key
    }
}

/// A sideways row of buttons: a drag that starts on a button scrolls the row (a scroll view keeps a control's touch
/// by default, and this row is all buttons).
private final class RowScroll: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}
