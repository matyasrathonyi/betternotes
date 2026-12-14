import UIKit
import NibFormat
import NibEditing

/// The text editor on the Mac (pointer first, `InputStyleMode`): Format & Styles (`Aa`) and More open native menus, as
/// the Aa button of macOS Notes and the toolbar menus of Pages do, with the same choices as the iPad's popovers; Word
/// Count is a compact panel under its button without the touch arrow. The iPad and the iPhone keep their popovers.
extension TextDocumentViewController {
    func installPointerMenus() {
        guard InputStyleMode.isPointerFirst else { return }
        formatButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in done(self?.formatMenu() ?? []) }])
        formatButton.showsMenuAsPrimaryAction = true
        formatButton.preferredMenuElementOrder = .fixed
        moreButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in done(self?.moreMenu() ?? []) }])
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.preferredMenuElementOrder = .fixed
    }

    /// Format & Styles: the paragraph styles (the current one checked, with their keys), B I U S and Text Colour, the
    /// list types and Columns: the popover's rows in its order.
    private func formatMenu() -> [UIMenuElement] {
        let current = blockType(at: textView.selectedRange.location)
        func style(_ title: String, _ type: TextBlockType, key: String?) -> UIMenuElement {
            let state: UIMenuElement.State = type == current ? .on : .off
            guard let key else {
                return UIAction(title: title, state: state) { [weak self] _ in self?.setBlockType(type) }
            }
            // A key command shows its key in the menu; `styleKey` maps the key back to the style.
            return UIKeyCommand(title: title, action: #selector(styleKey(_:)), input: key, modifierFlags: [.command, .alternate], state: state)
        }
        func icon(_ symbol: String) -> UIImage? { NibIcon.image(symbol) }
        let styles: [UIMenuElement] = [
            style("Paragraph", .paragraph, key: "0"), style("Heading 1", .heading1, key: "1"), style("Heading 2", .heading2, key: "2"),
            style("Heading 3", .heading3, key: "3"), style("Quote", .quote, key: nil), style("Code", .code, key: "8"),
        ]
        let inline: [UIMenuElement] = [
            UIAction(title: "Bold", image: icon("bold")) { [weak self] _ in self?.toggleTrait(.traitBold) },
            UIAction(title: "Italic", image: icon("italic")) { [weak self] _ in self?.toggleTrait(.traitItalic) },
            UIAction(title: "Underline", image: icon("underline")) { [weak self] _ in
                self?.toggleInline(.underlineStyle, value: NSUnderlineStyle.single.rawValue)
            },
            UIAction(title: "Strikethrough", image: icon("strikethrough")) { [weak self] _ in
                self?.toggleInline(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue)
            },
            UIAction(title: "Text Colour\u{2026}", image: icon("paintpalette")) { [weak self] _ in self?.pickTextColor() },
        ]
        let lists: [UIMenuElement] = [
            style("Bullet List", .bullet, key: "4"), style("Numbered List", .number, key: "5"),
            style("Toggle List", .toggle, key: "7"), style("Check List", .check, key: "6"),
        ]
        let columns = UIAction(title: "Columns", image: icon("rectangle.split.3x1"),
                               attributes: canEditDirectly ? [] : .disabled) { [weak self] _ in
            self?.insertBlock(TextBlock(type: .columns, columns: [[], [], []]))
        }
        return [UIMenu(options: .displayInline, children: styles), UIMenu(options: .displayInline, children: inline),
                UIMenu(options: .displayInline, children: lists), UIMenu(options: .displayInline, children: [columns])]
    }

    /// More: Find and Replace, Word Count, and the Show Resolved Comments setting (checked when on).
    private func moreMenu() -> [UIMenuElement] {
        let showResolved = UserDefaults.standard.bool(forKey: CommentMarks.showResolvedKey)
        let tools: [UIMenuElement] = [
            UIAction(title: "Find and Replace", image: NibIcon.image("search")) { [weak self] _ in
                guard let self else { return }
                presentFind(replace: canEditDirectly)
            },
            UIAction(title: "Word Count", image: NibIcon.image("textformat.123")) { [weak self] _ in
                guard let self else { return }
                showWordCount(from: moreButton)
            },
            // The iPad's More panel has this row; the Mac had no other way to it (View > Pageless is only one of its
            // settings). A panel under More, its paper and page number pickers the app's own menus.
            UIAction(title: "Page Setup\u{2026}", image: NibIcon.image("page")) { [weak self] _ in
                guard let self else { return }
                let nav = UINavigationController(rootViewController: PageSetupController(editor: self))
                nav.navigationBar.titleTextAttributes = [.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]
                PointerPanel.configure(nav, from: moreButton, edge: .trailing)
                presentOnTop(nav)
            },
            UIAction(title: isCommentsShown ? "Hide Comments" : "Show Comments", image: NibIcon.image("text.bubble")) { [weak self] _ in
                self?.toggleComments()
            },
            UIAction(title: "Version History\u{2026}", image: NibIcon.image("clock.arrow.circlepath")) { [weak self] _ in
                self?.showVersionHistory()
            },
        ]
        // The iPad's footer says these settings apply to all documents; the section title carries it here.
        let settings = UIAction(title: "Show Resolved Comments", image: NibIcon.image("text.bubble"), state: showResolved ? .on : .off) { _ in
            UserDefaults.standard.set(!showResolved, forKey: CommentMarks.showResolvedKey)
            NotificationCenter.default.post(name: CommentMarks.changed, object: nil)
        }
        return [UIMenu(options: .displayInline, children: tools),
                UIMenu(title: "Settings for All Documents", options: .displayInline, children: [settings])]
    }

    /// Text Colour: the system colour picker (on the Mac, the colour panel) for the selected text, as the popover's
    /// colour well opens it.
    private func pickTextColor() {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        if let color = textView.textStorage.length > 0 && textView.selectedRange.length > 0
            ? textView.textStorage.attribute(.foregroundColor, at: textView.selectedRange.location, effectiveRange: nil) as? UIColor : nil {
            picker.selectedColor = color
        }
        TextColorPick.shared.editor = self
        picker.delegate = TextColorPick.shared
        picker.modalPresentationStyle = .popover
        picker.popoverPresentationController?.sourceView = formatButton
        presentOnTop(picker)
    }
}

/// The colour picker's delegate for Text Colour (one picker at a time).
private final class TextColorPick: NSObject, UIColorPickerViewControllerDelegate {
    static let shared = TextColorPick()
    weak var editor: TextDocumentViewController?

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        editor?.setColor(color)
    }
}

/// Word Count on the Mac: the iPad panel's rows (pages in the page view, words, characters, characters without
/// spaces, "12 of 340" for a selection) and its live count setting, at macOS density: a small header, 22 pt rows, no
/// cards, no navigation bar. Shown under its button without an arrow (`PointerPanel`).
final class PointerWordCountController: UIViewController {
    private let counts: WordCountSnapshot
    private let metrics = InputStyleMode.style.menu
    static let width: CGFloat = 340
    private static let toggleRow: CGFloat = 36
    private static let separatorGap: CGFloat = 12

    init(counts: WordCountSnapshot) {
        self.counts = counts
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: Self.width, height: height)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var rows: [(String, String)] {
        func value(_ key: KeyPath<TextCounts, Int>) -> String {
            let total = counts.document[keyPath: key].formatted()
            guard let sel = counts.selection else { return total }
            return "\(sel[keyPath: key].formatted()) of \(total)"
        }
        return (counts.pages.map { [("Pages", $0.formatted())] } ?? []) + [
            ("Words", value(\.words)), ("Characters", value(\.characters)),
            ("Characters excluding spaces", value(\.charactersWithoutSpaces)),
        ]
    }

    var height: CGFloat {
        metrics.inset + metrics.headerHeight + CGFloat(rows.count) * metrics.rowHeight + Self.separatorGap + Self.toggleRow + metrics.inset
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = EditorPalette.panel
        view.accessibilityIdentifier = "textdoc.wordCount"
        let pad = metrics.inset + 8
        let width = Self.width - 2 * pad
        var y = metrics.inset
        let header = UILabel(frame: CGRect(x: pad, y: y, width: width, height: metrics.headerHeight))
        header.text = counts.selection == nil ? "Document" : "Selection"
        header.font = .systemFont(ofSize: metrics.headerSize, weight: .semibold)
        header.textColor = .secondaryLabel
        view.addSubview(header)
        y += metrics.headerHeight
        for (title, value) in rows {
            let row = UIView(frame: CGRect(x: pad, y: y, width: width, height: metrics.rowHeight))
            let name = UILabel(frame: row.bounds)
            name.text = title
            name.font = .systemFont(ofSize: metrics.titleSize)
            name.textColor = .label
            let number = UILabel(frame: row.bounds)
            number.text = value
            number.textAlignment = .right
            number.font = .monospacedDigitSystemFont(ofSize: metrics.titleSize, weight: .regular)
            number.textColor = .secondaryLabel
            row.addSubview(name)
            row.addSubview(number)
            row.isAccessibilityElement = true
            row.accessibilityLabel = title
            row.accessibilityValue = value
            row.accessibilityIdentifier = "textdoc.wordCount.\(title)"
            view.addSubview(row)
            y += metrics.rowHeight
        }
        let line = UIView(frame: CGRect(x: pad, y: y + Self.separatorGap / 2, width: width, height: 1 / max(1, traitCollection.displayScale)))
        line.backgroundColor = .separator
        view.addSubview(line)
        y += Self.separatorGap
        let toggle = UISwitch()
        toggle.isOn = UserDefaults.standard.bool(forKey: WordCountController.liveKey)
        toggle.accessibilityIdentifier = "textdoc.wordCount.live"
        toggle.accessibilityLabel = "Display word count while typing"
        toggle.addAction(UIAction { [weak toggle] _ in
            UserDefaults.standard.set(toggle?.isOn ?? false, forKey: WordCountController.liveKey)
            NotificationCenter.default.post(name: WordCountController.liveChanged, object: nil)
        }, for: .valueChanged)
        // A macOS-size switch (the system one is touch size in the iPad idiom).
        toggle.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
        toggle.sizeToFit()
        toggle.center = CGPoint(x: pad + width - toggle.frame.width / 2, y: y + Self.toggleRow / 2)
        let label = UILabel(frame: CGRect(x: pad, y: y, width: toggle.frame.minX - pad - 8, height: Self.toggleRow))
        label.text = "Display word count while typing"
        label.font = .systemFont(ofSize: metrics.titleSize)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        label.isAccessibilityElement = false
        view.addSubview(label)
        view.addSubview(toggle)
    }
}
