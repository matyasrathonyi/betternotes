import UIKit
import NibEditing
import NibFormat

// MARK: Format & Styles

/// `Aa`: a horizontally scrolling row of paragraph styles, `B I U S` with a colour well, then the
/// list types and the columns button.
final class FormatStylesController: UIViewController {
    private weak var editor: TextDocumentViewController?

    init(editor: TextDocumentViewController) {
        self.editor = editor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private let chipScroll = UIScrollView()
    private weak var currentChip: UIView?
    /// A fade at the strip's trailing edge while more styles follow,
    /// so "Heading 2" no longer ends in a hard cut.
    private let fade = UIView()
    private weak var chipRow: UIView?
    private let fadeLayer = CAGradientLayer()

    /// Layout (points from the popover's top-left, 393 x 295): the title centred 16 pt down, the
    /// style chips from y 62 (58 pt row, 7 pt apart, the current one blue on a blue tint), then two
    /// 44 pt rows at y 136 and 196: four 64 pt buttons in a black rounded group and one control apart
    /// at x 297.
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = EditorPalette.panel
        let title = UILabel()
        title.text = "Format & Styles"
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textAlignment = .center

        let current = editor.map { $0.blockType(at: $0.textView.selectedRange.location) } ?? .paragraph
        let chips = UIStackView()
        chips.spacing = 7
        chips.alignment = .center
        let styles: [(String, TextBlockType, UIFont)] = [
            ("Paragraph", .paragraph, .systemFont(ofSize: 17)), ("Heading 1", .heading1, .systemFont(ofSize: 32, weight: .bold)),
            ("Heading 2", .heading2, .systemFont(ofSize: 24, weight: .bold)), ("Heading 3", .heading3, .systemFont(ofSize: 20, weight: .bold)),
            ("Quote", .quote, .italicSystemFont(ofSize: 17)), ("Code", .code, .monospacedSystemFont(ofSize: 16, weight: .regular)),
        ]
        let blue = UIColor(red: 0x38 / 255, green: 0x96 / 255, blue: 0xDF / 255, alpha: 1)
        for (name, type, font) in styles {
            var c = UIButton.Configuration.plain()
            c.attributedTitle = AttributedString(name, attributes: AttributeContainer([.font: font]))
            c.baseForegroundColor = type == current ? blue : .label
            c.background.backgroundColor = type == current ? blue.withAlphaComponent(0.2) : .clear
            c.background.cornerRadius = 8
            c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 17, bottom: 8, trailing: 17)
            let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                self?.editor?.setBlockType(type)
                if let self { PopoverMotion.dismiss(self) }
            })
            b.accessibilityIdentifier = "format.style.\(type.rawValue)"
            // Chips hug their titles (the stack stretched Paragraph to 183 pt because
            // nothing fixed the scroll content's width).
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            if type == current {
                b.accessibilityTraits.insert(.selected)
                currentChip = b
            }
            chips.addArrangedSubview(b)
        }
        chipRow = chips
        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.clipsToBounds = false
        chips.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.addSubview(chips)

        let inline = row([
            button("bold", "Bold") { [weak self] in self?.editor?.toggleTrait(.traitBold) },
            button("italic", "Italic") { [weak self] in self?.editor?.toggleTrait(.traitItalic) },
            button("underline", "Underline") { [weak self] in self?.editor?.toggleInline(.underlineStyle, value: NSUnderlineStyle.single.rawValue) },
            button("strikethrough", "Strikethrough") { [weak self] in
                self?.editor?.toggleInline(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue)
            },
        ], trailing: colorWell(), stripUnder: true)
        let lists = row([
            button("list.bullet", "Bullet List") { [weak self] in self?.editor?.setBlockType(.bullet) },
            button("list.number", "Numbered List") { [weak self] in self?.editor?.setBlockType(.number) },
            button("toggleList", "Toggle List") { [weak self] in self?.editor?.setBlockType(.toggle) },
            button("checklist", "Check List") { [weak self] in self?.editor?.setBlockType(.check) },
        ], trailing: {
            let b = button("rectangle.split.3x1", "Columns") { [weak self] in
                self?.editor?.insertBlock(TextBlock(type: .columns, columns: [[], [], []]))
                if let self { PopoverMotion.dismiss(self) }
            }
            return b
        }())

        fade.isUserInteractionEnabled = false
        fade.layer.addSublayer(fadeLayer)
        fadeLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fadeLayer.endPoint = CGPoint(x: 1, y: 0.5)
        chipScroll.delegate = self
        for v in [title, chipScroll, fade, inline, lists] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let top = view.safeAreaLayoutGuide.topAnchor
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: top, constant: 16),
            title.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            chipScroll.topAnchor.constraint(equalTo: top, constant: 62),
            chipScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            chipScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            chipScroll.heightAnchor.constraint(equalToConstant: 58),
            chips.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor, constant: PopoverMetrics.sideInset),
            chips.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor, constant: -16),
            chips.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor),
            chips.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor),
            chips.heightAnchor.constraint(equalTo: chipScroll.frameLayoutGuide.heightAnchor),
            inline.topAnchor.constraint(equalTo: top, constant: 136),
            inline.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PopoverMetrics.sideInset),
            lists.topAnchor.constraint(equalTo: top, constant: 196),
            lists.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PopoverMetrics.sideInset),
            fade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fade.topAnchor.constraint(equalTo: chipScroll.topAnchor),
            fade.bottomAnchor.constraint(equalTo: chipScroll.bottomAnchor),
            fade.widthAnchor.constraint(equalToConstant: 44),
        ])
    }

    /// The popover ends 20 pt under the list row, as far as the title sits from the top
    /// edge's content (a fixed 295 pt left an empty band of about 50 pt).
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // Measured on the 11 inch: UIKit makes the popover's body 12 pt taller than the preferred height.
        let height = view.safeAreaInsets.top + 196 + 44 + 20 - 12
        if abs(preferredContentSize.height - height) > 0.5 { preferredContentSize = CGSize(width: 393, height: height) }
    }

    private func updateFade() {
        let panel = (view.backgroundColor ?? EditorPalette.panel).resolvedColor(with: traitCollection)
        fadeLayer.colors = [panel.withAlphaComponent(0).cgColor, panel.cgColor]
        fadeLayer.frame = fade.bounds
        // viewDidLayoutSubviews runs before the strip lays out its own content, so lay it out first.
        chipScroll.layoutIfNeeded()
        let contentWidth = max(chipScroll.contentSize.width, (chipRow?.frame.maxX ?? 0) + 16)
        let more = chipScroll.contentOffset.x < contentWidth - chipScroll.bounds.width - 1
        fade.alpha = more ? 1 : 0
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The current style in view (a heading further along the strip).
        if let chip = currentChip, chipScroll.contentOffset.x == 0 {
            let r = chip.convert(chip.bounds, to: chipScroll).insetBy(dx: -16, dy: 0)
            if r.maxX > chipScroll.bounds.width { chipScroll.scrollRectToVisible(r, animated: false) }
        }
        updateFade()
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.plain()
        // 20 pt glyphs, about 12% more of each cell than 18 pt.
        c.image = NibIcon.image(symbol, configuration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
        c.baseForegroundColor = .label
        let b = UIButton(configuration: c, primaryAction: UIAction { _ in action() })
        b.accessibilityLabel = label
        b.accessibilityIdentifier = "format.\(label.lowercased().replacingOccurrences(of: " ", with: ""))"
        return b
    }

    private func colorWell() -> UIView {
        let well = UIColorWell()
        well.supportsAlpha = false
        well.addAction(UIAction { [weak self, weak well] _ in self?.editor?.setColor(well?.selectedColor) }, for: .valueChanged)
        well.accessibilityIdentifier = "format.color"
        // The colour well is about 22 pt across; the system well draws 27.
        // Scaled as a whole (its ring and its tap area stay the system's).
        well.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        return well
    }

    /// A black rounded group of four 64 x 44 buttons, then the trailing control in a
    /// 64 x 44 cell 41 pt to the right. `stripUnder`: the black strip runs on under the trailing
    /// control (the first row ends with the colour well inside it; the second leaves Columns out).
    private func row(_ buttons: [UIButton], trailing: UIView, stripUnder: Bool = false) -> UIView {
        let group = UIStackView(arrangedSubviews: buttons)
        group.distribution = .fillEqually
        let strip = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 13 / 255, green: 13 / 255, blue: 15 / 255, alpha: 1) : .systemGray5 }
        if !stripUnder {
            group.backgroundColor = strip
            group.layer.cornerRadius = 12
            group.layer.cornerCurve = .continuous
        }
        let holder = UIView()
        trailing.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(trailing)
        let line = UIStackView(arrangedSubviews: [group, holder])
        line.spacing = 41
        line.alignment = .center
        if stripUnder {
            line.backgroundColor = strip
            line.layer.cornerRadius = 12
            line.layer.cornerCurve = .continuous
        }
        NSLayoutConstraint.activate([
            group.heightAnchor.constraint(equalToConstant: 44),
            group.widthAnchor.constraint(equalToConstant: 256),
            holder.widthAnchor.constraint(equalToConstant: 64),
            holder.heightAnchor.constraint(equalToConstant: 44),
            trailing.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            trailing.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])
        return line
    }
}

// MARK: Quick tools

final class SlashMenuController: UITableViewController {
    enum Item: Equatable {
        case block(TextBlockType)
        case image, date, inlineEquation
    }

    struct Row { let title: String; let symbol: String; let item: Item?; let enabled: Bool }

    /// The menu's sections and their rows, in order.
    static let sections: [(String, [Row])] = [
        ("BASIC ELEMENTS", [
            Row(title: "Paragraph", symbol: "text.alignleft", item: .block(.paragraph), enabled: true),
            Row(title: "Heading 1", symbol: "heading1", item: .block(.heading1), enabled: true),
            Row(title: "Heading 2", symbol: "heading2", item: .block(.heading2), enabled: true),
            Row(title: "Heading 3", symbol: "heading3", item: .block(.heading3), enabled: true),
            Row(title: "Quote", symbol: "quote.opening", item: .block(.quote), enabled: true),
            Row(title: "Bullet List", symbol: "list.bullet", item: .block(.bullet), enabled: true),
            Row(title: "Numbered List", symbol: "list.number", item: .block(.number), enabled: true),
            Row(title: "Toggle List", symbol: "toggleList", item: .block(.toggle), enabled: true),
            Row(title: "Check List", symbol: "checklist", item: .block(.check), enabled: true),
            Row(title: "Table", symbol: "tablecells", item: .block(.table), enabled: true),
            Row(title: "Divider", symbol: "divider", item: .block(.divider), enabled: true),
            Row(title: "Page Break", symbol: "page", item: .block(.pageBreak), enabled: true),
        ]),
        ("MEDIA ELEMENTS", [
            Row(title: "Image", symbol: "image", item: .image, enabled: true),
            Row(title: "Video", symbol: "video", item: nil, enabled: false),
        ]),
        ("ADVANCED ELEMENTS", [
            Row(title: "Table of Content", symbol: "list.bullet.rectangle", item: .block(.toc), enabled: true),
            Row(title: "Columns", symbol: "rectangle.split.3x1", item: .block(.columns), enabled: true),
            Row(title: "Block Equation", symbol: "function", item: .block(.equation), enabled: true),
            Row(title: "Code Block", symbol: "chevron.left.forwardslash.chevron.right", item: .block(.code), enabled: true),
        ]),
        ("INLINE", [
            Row(title: "Inline Equation", symbol: "x.squareroot", item: .inlineEquation, enabled: true),
            Row(title: "Date", symbol: "calendar", item: .date, enabled: true),
        ]),
    ]

    private let pick: (Item) -> Void

    /// The largest height up to `height` that ends on a whole
    /// row (the first section's 44 pt header, then 36 pt rows), so no row is cut in half by the edge.
    static func wholeRows(_ height: CGFloat) -> CGFloat {
        let header: CGFloat = 44, row: CGFloat = 36
        guard height >= header + row else { return height }
        return header + floor((height - header) / row) * row
    }

    init(pick: @escaping (Item) -> Void) {
        self.pick = pick
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A warm dark panel (#1F1B1A) with #2F2B2A cards; light grouped colours in light mode.
    static let background = EditorPalette.adaptive(dark: UIColor(red: 31 / 255, green: 27 / 255, blue: 26 / 255, alpha: 1),
                                                   light: UIColor(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF7 / 255, alpha: 1))
    static let card = EditorPalette.adaptive(dark: UIColor(red: 47 / 255, green: 43 / 255, blue: 42 / 255, alpha: 1), light: .white)

    /// In points: rows 36 pt, 14 pt titles 41.5 pt in from the card edge, 14 pt icons
    /// (H1, H2, H3 from the icon set), section names 11.5 pt capitals, cards 16 pt in from the panel.
    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = Self.background
        tableView.rowHeight = 36
        tableView.sectionHeaderTopPadding = 0
        tableView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: PopoverMetrics.sideInset, bottom: 0, trailing: PopoverMetrics.sideInset)
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 41.5, bottom: 0, right: 12)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.accessibilityIdentifier = "textdoc.slashMenu"
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { section == 0 ? 44 : 40 }

    override func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let header = view as? UITableViewHeaderFooterView else { return }
        var c = header.defaultContentConfiguration()
        c.text = Self.sections[section].0
        c.textProperties.font = .systemFont(ofSize: PopoverMetrics.capsFont)
        c.textProperties.color = .secondaryLabel
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 0)
        header.contentConfiguration = c
    }

    /// The row's icon (H1 to H3 included) from Nib's set.
    private static func icon(_ symbol: String) -> UIImage? {
        NibIcon.image(symbol, configuration: UIImage.SymbolConfiguration(pointSize: 13, weight: .regular))
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Self.sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { Self.sections[section].1.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { Self.sections[section].0 }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = Self.sections[indexPath.section].1[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var c = cell.defaultContentConfiguration()
        c.text = row.title
        c.image = Self.icon(row.symbol)
        c.imageProperties.tintColor = .label
        c.imageProperties.reservedLayoutSize = CGSize(width: 16, height: 16)
        c.imageProperties.maximumSize = CGSize(width: 18, height: 16)
        c.imageToTextPadding = 11.5
        c.textProperties.font = .systemFont(ofSize: 14)
        c.textProperties.numberOfLines = 1
        c.textProperties.color = row.enabled ? .label : .tertiaryLabel
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 12)
        cell.contentConfiguration = c
        cell.backgroundColor = Self.card
        cell.accessibilityIdentifier = "slash.\(row.title)"
        cell.selectionStyle = row.enabled ? .default : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let row = Self.sections[indexPath.section].1[indexPath.row]
        guard row.enabled, let item = row.item else { return tableView.deselectRow(at: indexPath, animated: true) }
        pick(item)
    }
}

// MARK: More

final class TextDocMoreController: UITableViewController {
    private weak var editor: TextDocumentViewController?
    /// Find and Replace, Word Count and Page Setup: a card of three rows over Settings.
    static let toolsHeight: CGFloat = CGFloat(rows.count) * PopoverMetrics.rowHeight + PopoverMetrics.cardToSection
    /// The card's rows: title, icon, accessibility id. Comments opens the comments panel (TextDocComments.swift).
    static let rows = [("Find and Replace", "search", "textdoc.more.find"), ("Word Count", "textformat.123", "textdoc.more.wordCount"),
                       ("Page Setup", "page", "textdoc.more.pageSetup"), ("Comments", "text.bubble", "textdoc.more.comments"),
                       ("Mode", "pencil", "textdoc.more.mode"), ("Version History", "clock.arrow.circlepath", "textdoc.more.versions")]

    init(editor: TextDocumentViewController?) {
        self.editor = editor
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// In points: a 326 pt panel, one 47 pt #2A2D2E card 25 pt in from the sides with a
    /// 12 pt row, the 15 pt semibold `Settings` over
    /// it and a 12 pt footer.
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "More"
        navigationItem.largeTitleDisplayMode = .never
        // Below the title bar, not under it: squeezed above the software keyboard (11 inch, landscape) the popover is
        // shorter than the panel, and the first row (Find and Replace) sat under the bar where no tap reached it.
        edgesForExtendedLayout = []
        tableView.isScrollEnabled = false
        tableView.backgroundColor = EditorPalette.panel
        // The card row is 50 pt, `Settings` 11 pt lower.
        tableView.rowHeight = 50
        tableView.sectionHeaderTopPadding = 0
        tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 326, height: 11))
    }

    private var userScrolled = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        userScrolled = false
    }

    /// The panel scrolls only when the popover is shorter than it, and opens at its first row.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = tableView.adjustedContentInset
        let visible = tableView.bounds.height - inset.top - inset.bottom
        tableView.isScrollEnabled = tableView.contentSize.height > visible + 0.5
        if !userScrolled, abs(tableView.contentOffset.y + inset.top) > 0.5 { tableView.contentOffset.y = -inset.top }
    }

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { userScrolled = true }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? Self.rows.count : (Self.showsTextSize ? 2 : 1)
    }
    /// The iPhone: Text Size under Settings (the tool row has no room for its button; the iPad has it there).
    static var showsTextSize: Bool { PhoneLayout.isOn }
    /// The Text Size row's extra height in the panel.
    static var textSizeHeight: CGFloat { showsTextSize ? 50 : 0 }
    // On an 11 inch iPad, 36.5 puts the card row at y 250 (44 put it 7.5 pt low).
    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 ? .leastNonzeroMagnitude : 36.5
    }
    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 0 ? PopoverMetrics.cardToSection : UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section == 1 else { return nil }
        let header = UITableViewHeaderFooterView()
        var c = header.defaultContentConfiguration()
        c.text = "Settings"
        c.textProperties.font = PopoverMetrics.sectionFont
        c.textProperties.color = .secondaryLabel
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0)
        header.contentConfiguration = c
        return header
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 1 else { return nil }
        let footer = UITableViewHeaderFooterView()
        var c = footer.defaultContentConfiguration()
        c.text = "These settings apply to all other documents."
        c.textProperties.font = .systemFont(ofSize: PopoverMetrics.captionFont)
        c.textProperties.color = .secondaryLabel
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0)
        c.textProperties.numberOfLines = 0
        footer.contentConfiguration = c
        return footer
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0, let editor else { return }
        if indexPath.row == 0 {
            // The find bar takes the keyboard's place: the popover goes first.
            dismiss(animated: true) { [weak editor] in editor?.presentFind(replace: editor?.canEditDirectly ?? false) }
        } else if indexPath.row == 1 {
            navigationController?.pushViewController(WordCountController(editor: editor), animated: true)
        } else if indexPath.row == 2 {
            navigationController?.pushViewController(PageSetupController(editor: editor), animated: true)
        } else if indexPath.row == 5 {
            dismiss(animated: true) { [weak editor] in editor?.showVersionHistory() }
        } else if indexPath.row == 3 {
            dismiss(animated: true) { [weak editor] in editor?.showComments(true) }
        } else {
            // Editing, Suggesting, Viewing (TextDocSuggestions.swift).
            let sheet = UIAlertController(title: "Mode", message: nil, preferredStyle: .actionSheet)
            for m in TextDocumentViewController.EditingMode.allCases {
                sheet.addAction(UIAlertAction(title: m.title + (m == editor.editingMode ? " \u{2713}" : ""), style: .default) { [weak self, weak editor] _ in
                    // The choice closes More too, as the other rows that act do.
                    self?.dismiss(animated: true) { editor?.setEditingMode(m) }
                })
            }
            sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            sheet.popoverPresentationController?.sourceView = tableView.cellForRow(at: indexPath)
            present(sheet, animated: true)
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell()
            var c = cell.defaultContentConfiguration()
            let row = Self.rows[indexPath.row]
            c.text = indexPath.row == 4 ? "Mode: \(editor?.editingMode.title ?? "Editing")" : row.0
            c.image = NibIcon.image(row.1, configuration: UIImage.SymbolConfiguration(pointSize: 15))
            c.imageProperties.tintColor = .label
            c.imageToTextPadding = 14
            c.textProperties.font = .systemFont(ofSize: PopoverMetrics.captionFont)
            c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 4)
            cell.contentConfiguration = c
            cell.backgroundColor = EditorPalette.panelRow
            cell.accessoryType = indexPath.row == 1 || indexPath.row == 2 ? .disclosureIndicator : .none
            cell.accessibilityIdentifier = row.2
            return cell
        }
        if indexPath.row == 1 { return textSizeCell() }
        let cell = UITableViewCell()
        var c = cell.defaultContentConfiguration()
        c.text = "Show Resolved Comments"
        c.image = NibIcon.image("text.bubble", configuration: UIImage.SymbolConfiguration(pointSize: 15))
        c.imageProperties.tintColor = .label
        c.imageToTextPadding = 14
        c.textProperties.font = .systemFont(ofSize: PopoverMetrics.captionFont)
        c.textProperties.numberOfLines = 1
        // iPhone: the phone's wider row margins cut the label ("Show Resolved Comme..."); it shrinks a little to fit.
        if PhoneLayout.isOn {
            c.textProperties.adjustsFontSizeToFitWidth = true
            c.textProperties.minimumScaleFactor = 0.8
        }
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 4)
        cell.contentConfiguration = c
        cell.backgroundColor = EditorPalette.panelRow
        let s = UISwitch()
        s.isOn = UserDefaults.standard.bool(forKey: CommentMarks.showResolvedKey)
        s.addAction(UIAction { [weak s] _ in
            UserDefaults.standard.set(s?.isOn ?? false, forKey: CommentMarks.showResolvedKey)
            NotificationCenter.default.post(name: CommentMarks.changed, object: nil)
        }, for: .valueChanged)
        s.accessibilityIdentifier = "view_resolved_comment_threads"
        cell.accessoryView = s
        cell.selectionStyle = .none
        return cell
    }
}

extension TextDocMoreController {
    /// Text Size for this kind of document (`TextDocTextSize`): the size now, a menu to step it.
    func textSizeCell() -> UITableViewCell {
        let cell = UITableViewCell()
        var c = cell.defaultContentConfiguration()
        c.text = "Text Size"
        c.image = NibIcon.image("textformat.size", configuration: UIImage.SymbolConfiguration(pointSize: 15))
        c.imageProperties.tintColor = .label
        c.imageToTextPadding = 14
        c.textProperties.font = .systemFont(ofSize: PopoverMetrics.captionFont)
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 4)
        cell.contentConfiguration = c
        cell.backgroundColor = EditorPalette.panelRow
        cell.selectionStyle = .none
        let button = TextSizeMenuButton(kind: TextDocTextSize.kind(editor?.richKind ?? .document))
        button.accessibilityIdentifier = "textdoc.more.textSize"
        cell.accessoryView = button
        return cell
    }
}

/// The More panel's Text Size control (the iPhone): the size now, a menu to step it; follows every change.
final class TextSizeMenuButton: UIButton {
    private let kind: TypedTextSize.Kind

    init(kind: TypedTextSize.Kind) {
        self.kind = kind
        super.init(frame: .zero)
        configuration = .plain()
        showsMenuAsPrimaryAction = true
        accessibilityLabel = "Text Size"
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: TextDocTextSize.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func refresh() {
        let percent = TypedTextSize.percent(TextDocTextSize.level(kind))
        var conf = configuration
        conf?.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        conf?.imagePlacement = .trailing
        conf?.imagePadding = 4
        conf?.titleLineBreakMode = .byClipping
        // As wide as the widest value, so the accessory never wraps "120%" when the size changes with the panel open.
        conf?.title = "188%"
        configuration = conf
        let width = ceil(sizeThatFits(CGSize(width: 400, height: 44)).width)
        conf?.title = "\(percent)%"
        configuration = conf
        accessibilityValue = "\(percent) percent"
        let menu = TextDocTextSize.menu(kind)
        contextMenuInteraction?.updateVisibleMenu { _ in menu }
        self.menu = menu
        sizeToFit()
        frame.size.width = max(frame.width, width)
        superview?.setNeedsLayout()
    }
}

// MARK: PDF export with links

@MainActor enum TextExport {
    /// The document for export: light colours, list markers as text, tables as tab-separated rows,
    /// images as images.
    static func exportString(_ doc: TextDocument, assetRoot: URL?, light: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var number = 0
        let dark = UIColor.black, grey = UIColor.darkGray
        for block in doc.blocks {
            if block.type == .number { number += 1 } else { number = 0 }
            let para = TextStyles.paragraph(for: block.type, indent: block.indent)
            var base: [NSAttributedString.Key: Any] = [.font: TextStyles.font(for: block.type), .foregroundColor: dark, .paragraphStyle: para]
            switch block.type {
            case .divider:
                out.append(NSAttributedString(string: String(repeating: "\u{2500}", count: 40) + "\n", attributes: [.foregroundColor: grey]))
                continue
            case .table:
                for (i, row) in (block.rows ?? []).enumerated() {
                    var a = base
                    a[.font] = UIFont.systemFont(ofSize: PopoverMetrics.rowFont, weight: i == 0 ? .semibold : .regular)
                    out.append(NSAttributedString(string: row.joined(separator: "\t") + "\n", attributes: a))
                }
                continue
            case .image:
                if let root = assetRoot, let asset = block.asset, let d = try? PackageFiles.read(root.appending(path: asset)), let image = UIImage(data: d) {
                    let att = NSTextAttachment(image: image)
                    let w = min(500, image.size.width)
                    att.bounds = CGRect(x: 0, y: 0, width: w, height: w * image.size.height / max(1, image.size.width))
                    out.append(NSAttributedString(attachment: att))
                    out.append(NSAttributedString(string: "\n"))
                }
                continue
            case .toc:
                for h in doc.headings {
                    out.append(NSAttributedString(string: String(repeating: "    ", count: h.level - 1) + h.text + "\n",
                                                  attributes: [.font: UIFont.systemFont(ofSize: PopoverMetrics.rowFont), .foregroundColor: grey]))
                }
                continue
            case .quote: base[.foregroundColor] = grey
            default: break
            }
            let marker: String = switch block.type {
            case .bullet: "\u{2022}\t"
            case .number: "\(number).\t"
            case .check: block.checked == true ? "\u{2611}\t" : "\u{2610}\t"
            case .toggle: "\u{25B8}\t"
            default: ""
            }
            let text = NSMutableAttributedString(attributedString: TextStyles.paragraph(block, assetRoot: assetRoot))
            text.addAttribute(.foregroundColor, value: base[.foregroundColor]!, range: NSRange(location: 0, length: text.length))
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { v, r, _ in
                if v != nil { text.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: r) }
            }
            if !marker.isEmpty {
                let p = NSMutableParagraphStyle()
                p.headIndent = TextStyles.listIndent * CGFloat(block.indent + 1)
                p.firstLineHeadIndent = TextStyles.listIndent * CGFloat(block.indent)
                p.tabStops = [NSTextTab(textAlignment: .left, location: p.headIndent)]
                p.paragraphSpacing = 4
                text.insert(NSAttributedString(string: marker, attributes: base), at: 0)
                text.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: text.length))
            }
            out.append(text)
            out.append(NSAttributedString(string: "\n", attributes: base))
        }
        return out
    }

    /// Letter pages with 54 pt margins; links stay clickable.
    static func pdf(_ doc: TextDocument, assetRoot: URL?) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let body = page.insetBy(dx: 54, dy: 54)
        let text = exportString(doc, assetRoot: assetRoot, light: true)
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []
        while true {
            let c = NSTextContainer(size: body.size)
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            containers.append(c)
            let glyphs = layout.glyphRange(for: c)
            if NSMaxRange(glyphs) >= layout.numberOfGlyphs || containers.count > 500 { break }
        }
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            for c in containers {
                ctx.beginPage()
                let glyphs = layout.glyphRange(for: c)
                layout.drawBackground(forGlyphRange: glyphs, at: body.origin)
                layout.drawGlyphs(forGlyphRange: glyphs, at: body.origin)
                let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                storage.enumerateAttribute(.link, in: chars) { v, r, _ in
                    guard let v else { return }
                    let url = (v as? URL) ?? (v as? String).flatMap(URL.init(string:))
                    guard let url else { return }
                    let g = layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                    layout.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: c) { rect, _ in
                        ctx.setURL(url, for: rect.offsetBy(dx: body.minX, dy: body.minY))
                    }
                }
            }
        }
    }
}

extension FormatStylesController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateFade() }
}
