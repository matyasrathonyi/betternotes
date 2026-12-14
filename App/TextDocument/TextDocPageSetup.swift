import UIKit
import NibFormat

/// Page Setup for a text document: Pages or Pageless, paper size, orientation and
/// margins, stored in the document (`TextDocument.page`, FORMAT.md section 11). The page view and PDF export use it.
/// Reached from the editor's More panel; every change applies at once and undo takes it back.
///
/// Pages and Pageless are two tabs: Pageless hides the paper, margin and header rows (PDF export still
/// uses them). On a phone the choice shows disabled under one line: every document is pageless there and the stored
/// choice is left for iPad and Mac.
final class PageSetupController: UITableViewController {
    private weak var editor: TextDocumentViewController?

    /// Inches where the region measures in inches (US), centimetres elsewhere.
    static var usesInches: Bool { Locale.current.measurementSystem == .us }
    private static let sides: [(String, WritableKeyPath<TextPageMargins, Double>, String)] = [
        ("Top", \.top, "top"), ("Bottom", \.bottom, "bottom"), ("Left", \.left, "left"), ("Right", \.right, "right"),
    ]

    /// The panel with the page rows (the last footer runs to three lines), and pageless (the mode row and its note).
    static let height: CGFloat = 11 + 3 * 36.5 + 9 * PopoverMetrics.rowHeight + 3 * PopoverMetrics.cardToSection + 64
    /// Pageless: the mode row and its four-line note (12 pt captions do not grow with the text size).
    static let pagelessHeight: CGFloat = 11 + PopoverMetrics.rowHeight + 90
    private var panelHeight: CGFloat {
        (pageless ? Self.pagelessHeight : Self.height) + (PhoneLayout.isOn ? 20 : 0) + (tooNarrow ? 36 : 0)
    }
    /// Page view, but the window is too narrow for it (`TextPageView.minimumScale`): the document shows pageless.
    private var tooNarrow: Bool { !pageless && !PhoneLayout.isOn && editor?.pageTooNarrow == true }

    init(editor: TextDocumentViewController) {
        self.editor = editor
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var format: TextPageFormat { editor?.pageFormat ?? TextPageFormat() }
    private var writable: Bool { editor?.canEdit ?? false }
    private var pageless: Bool { format.pageless == true }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Page Setup"
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = EditorPalette.panel
        tableView.rowHeight = PopoverMetrics.rowHeight
        tableView.sectionHeaderTopPadding = 0
        tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 326, height: 11))
        tableView.accessibilityIdentifier = "textdoc.pageSetup"
    }

    private var observer: NSObjectProtocol?
    private var modeObserver: NSObjectProtocol?

    override func viewWillAppear(_ animated: Bool) {
        // Undo and redo (Cmd-Z while the panel is open) change the setup under it.
        observer = observer ?? NotificationCenter.default.addObserver(forName: TextDocumentViewController.pageFormatChanged, object: editor,
                                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        // The window crossed the width page view needs (a Mac resize, Split View): the note and the height follow.
        modeObserver = modeObserver ?? NotificationCenter.default.addObserver(forName: TextDocumentViewController.pageModeChanged,
                                                                              object: editor, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        super.viewWillAppear(animated)
        fitSize()
    }

    private func fitSize() {
        let size = CGSize(width: 326, height: panelHeight)
        if preferredContentSize != size { preferredContentSize = size }
        if navigationController?.topViewController === self, navigationController?.preferredContentSize != size {
            navigationController?.preferredContentSize = size
        }
    }

    private func reload() {
        tableView.reloadData()
        fitSize()
    }

    private func apply(reload: Bool = true, _ change: (inout TextPageFormat) -> Void) {
        guard let editor else { return }
        var f = editor.pageFormat
        change(&f)
        editor.setPageFormat(f)
        if reload { self.reload() }
    }

    // MARK: Values

    /// A margin in the display unit.
    static func display(_ points: Double) -> Double { usesInches ? points / 72 : points / 72 * 2.54 }
    static func points(_ value: Double) -> Double { usesInches ? value * 72 : value / 2.54 * 72 }
    static var step: Double { usesInches ? 0.25 : 0.5 }
    static func label(_ points: Double) -> String {
        let v = display(points)
        let text = v.formatted(.number.precision(.fractionLength(0...2)))
        return usesInches ? "\(text) in" : "\(text) cm"
    }

    // MARK: Table

    /// Section 0 is Pages or Pageless; the page sections follow it in page view only.
    override func numberOfSections(in tableView: UITableView) -> Int { pageless ? 1 : 4 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : section == 2 ? 4 : 2
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 ? .leastNonzeroMagnitude : 36.5
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section > 0 else { return nil }
        let header = UITableViewHeaderFooterView()
        var c = header.defaultContentConfiguration()
        c.text = ["Paper", "Margins", "Header and Footer"][section - 1]
        c.textProperties.font = PopoverMetrics.sectionFont
        c.textProperties.color = .secondaryLabel
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0)
        header.contentConfiguration = c
        return header
    }

    /// The mode's note: on a phone always, pageless always; in page view on iPad and Mac none, unless the window is too
    /// narrow for pages.
    private var modeNote: String? {
        let phone = PhoneLayout.isOn ? "Page view is on iPad and Mac." : nil
        let narrow = tooNarrow ? "Page view needs a wider window. This window shows the document pageless." : nil
        let note = pageless ? "One column that fills the window, without pages, headers or footers. Page breaks show as a line. PDF export still uses Pages' settings." : nil
        let both = [phone, narrow, note].compactMap { $0 }
        return both.isEmpty ? nil : both.joined(separator: " ")
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        if section == 0 { return modeNote == nil ? PopoverMetrics.cardToSection : UITableView.automaticDimension }
        return section < 3 ? PopoverMetrics.cardToSection : UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        let text: String
        if section == 0 {
            guard let note = modeNote else { return nil }
            text = note
        } else {
            guard section == 3 else { return nil }
            text = "For this document's pages in page view and in PDF export. \(InputStyleMode.isPointerFirst ? "Click" : "Tap") a page's top or bottom margin to write its header or footer."
        }
        let footer = UITableViewHeaderFooterView()
        var c = footer.defaultContentConfiguration()
        c.text = text
        c.textProperties.font = .systemFont(ofSize: PopoverMetrics.captionFont)
        c.textProperties.color = .secondaryLabel
        c.textProperties.numberOfLines = 0
        // The mode's note keeps a gap above the Paper caption that follows it in page view.
        let below: CGFloat = section == 0 && !pageless ? 12 : 0
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: below, trailing: 0)
        footer.contentConfiguration = c
        footer.accessibilityIdentifier = section == 0 ? "textdoc.pageSetup.modeNote" : nil
        return footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.backgroundColor = EditorPalette.panelRow
        cell.selectionStyle = .none
        var c = UIListContentConfiguration.valueCell()
        c.textProperties.font = .systemFont(ofSize: PopoverMetrics.rowFont)
        c.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: PopoverMetrics.rowFont, weight: .regular)
        c.secondaryTextProperties.color = .secondaryLabel
        // The Mac's 34 pt rows: the value cell's own top and bottom margins left the titles cut in half.
        if PopoverMetrics.isDense {
            c.directionalLayoutMargins.top = 0
            c.directionalLayoutMargins.bottom = 0
        }
        let f = format
        if indexPath.section == 0 {
            // The Pages and Pageless tabs, as one control over the rest.
            let seg = UISegmentedControl(items: ["Pages", "Pageless"])
            seg.selectedSegmentIndex = pageless ? 1 : 0
            // Phones show every document pageless; the choice is the document's, for iPad and Mac.
            seg.isEnabled = writable && !PhoneLayout.isOn
            seg.accessibilityIdentifier = "textdoc.pageSetup.mode"
            seg.addAction(UIAction { [weak self, weak seg] _ in
                guard let self, let seg else { return }
                editor?.setPageless(seg.selectedSegmentIndex == 1)
                reload()
            }, for: .valueChanged)
            seg.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(seg)
            NSLayoutConstraint.activate([
                seg.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                seg.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                seg.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
            ])
        } else if indexPath.section == 1, indexPath.row == 0 {
            c.text = "Size"
            cell.contentConfiguration = c
            cell.accessoryView = paperButton(f)
        } else if indexPath.section == 1 {
            c.text = "Orientation"
            cell.contentConfiguration = c
            // Paper icons rather than words: the words left "Orientation" no room in the 326 pt panel.
            let config = UIImage.SymbolConfiguration(pointSize: 15)
            let portrait = NibIcon.image("rectangle.portrait", configuration: config) ?? UIImage()
            let landscape = NibIcon.image("rectangle", configuration: config) ?? UIImage()
            portrait.accessibilityLabel = "Portrait"
            landscape.accessibilityLabel = "Landscape"
            let seg = UISegmentedControl(items: [portrait, landscape])
            seg.selectedSegmentIndex = f.orientation == .landscape ? 1 : 0
            seg.frame.size.width = 104
            seg.isEnabled = writable
            seg.accessibilityIdentifier = "textdoc.pageSetup.orientation"
            seg.addAction(UIAction { [weak self, weak seg] _ in
                let landscape = seg?.selectedSegmentIndex == 1
                self?.apply { $0.orientation = landscape ? .landscape : nil }
            }, for: .valueChanged)
            cell.accessoryView = seg
        } else if indexPath.section == 3, indexPath.row == 0 {
            c.text = "Page Numbers"
            cell.contentConfiguration = c
            cell.accessoryView = pageNumbersButton(f)
        } else if indexPath.section == 3 {
            c.text = "Different First Page"
            cell.contentConfiguration = c
            let sw = UISwitch()
            sw.isOn = f.differentFirstPage == true
            sw.isEnabled = writable
            sw.accessibilityIdentifier = "textdoc.pageSetup.firstPage"
            sw.addAction(UIAction { [weak self, weak sw] _ in
                let on = sw?.isOn == true
                self?.apply(reload: false) { $0.differentFirstPage = on ? true : nil }
            }, for: .valueChanged)
            cell.accessoryView = sw
        } else {
            let side = Self.sides[indexPath.row]
            let margins = f.margins ?? TextPageMargins(all: TextPageFormat.defaultMargin)
            let value = margins[keyPath: side.1]
            c.text = side.0
            cell.contentConfiguration = c
            // The value sits beside its stepper in the accessory: a value cell's secondary text was dropped at the
            // largest text sizes.
            let valueLabel = UILabel()
            valueLabel.text = Self.label(value)
            valueLabel.font = .monospacedDigitSystemFont(ofSize: PopoverMetrics.rowFont, weight: .regular)
            valueLabel.textColor = .secondaryLabel
            valueLabel.textAlignment = .right
            valueLabel.accessibilityIdentifier = "textdoc.pageSetup.value.\(side.2)"
            let stepper = UIStepper()
            stepper.minimumValue = 0
            stepper.maximumValue = Self.display(TextPageFormat.marginRange.upperBound)
            stepper.stepValue = Self.step
            stepper.value = Self.display(value)
            stepper.isEnabled = writable
            stepper.accessibilityIdentifier = "textdoc.pageSetup.margin.\(side.2)"
            stepper.addAction(UIAction { [weak self, weak stepper, weak valueLabel] _ in
                guard let self, let stepper else { return }
                // Snap to whole steps of the unit (2.54 cm and one step up reads 3 cm, not 3.04).
                let snapped = (stepper.value / Self.step).rounded() * Self.step
                let pts = min(TextPageFormat.marginRange.upperBound, max(0, Self.points(snapped)))
                // The row keeps its stepper (a reload would end a held press), only its value changes.
                apply(reload: false) { f in
                    var m = f.margins ?? TextPageMargins(all: TextPageFormat.defaultMargin)
                    m[keyPath: side.1] = (pts * 100).rounded() / 100
                    f.margins = m == TextPageMargins(all: TextPageFormat.defaultMargin) ? nil : m
                }
                let now = (format.margins ?? TextPageMargins(all: TextPageFormat.defaultMargin))[keyPath: side.1]
                stepper.value = Self.display(now)
                valueLabel?.text = Self.label(now)
            }, for: .valueChanged)
            let box = UIView(frame: CGRect(x: 0, y: 0, width: 70 + 8 + stepper.intrinsicContentSize.width, height: 32))
            valueLabel.frame = CGRect(x: 0, y: 0, width: 70, height: 32)
            stepper.frame.origin = CGPoint(x: 78, y: (32 - stepper.intrinsicContentSize.height) / 2)
            box.addSubview(valueLabel)
            box.addSubview(stepper)
            cell.accessoryView = box
            cell.accessibilityIdentifier = "textdoc.pageSetup.row.\(side.2)"
        }
        return cell
    }

    /// Where the page number stands: a `{page}` field in the header or footer.
    enum NumberPlace: CaseIterable { case none, bottomRight, bottomCenter, topRight, custom
        static let allCases: [NumberPlace] = [.none, .bottomRight, .bottomCenter, .topRight]
        var title: String {
            switch self {
            case .none: "None"
            case .bottomRight: "Bottom Right"
            case .bottomCenter: "Bottom Center"
            case .topRight: "Top Right"
            case .custom: "Custom"
            }
        }
    }

    /// A band that is just the page number (what this menu writes).
    static func isNumberOnly(_ b: TextPageBand?) -> Bool {
        b?.text.trimmingCharacters(in: .whitespacesAndNewlines) == TextPageBand.pageField
    }

    static func numberPlace(_ f: TextPageFormat) -> NumberPlace {
        if isNumberOnly(f.footer) { return f.footer?.align == .center ? .bottomCenter : f.footer?.align == .right ? .bottomRight : .custom }
        if isNumberOnly(f.header) { return f.header?.align == .right ? .topRight : .custom }
        // A number the user wrote into a band with other text (in the page view) is theirs: shown, never rewritten.
        let all = [f.header, f.footer, f.firstHeader, f.firstFooter].compactMap { $0 }
        return all.contains { $0.text.contains(TextPageBand.pageField) } ? .custom : .none
    }

    /// Puts the page number in the chosen place: a header or footer that is only the number moves there; a band with
    /// other text gets the number after it (its text and runs stay). Bands with other text are never shortened, and
    /// the first page's own bands are left alone.
    static func placeNumbers(_ place: NumberPlace, in f: inout TextPageFormat) {
        if isNumberOnly(f.header) { f.header = nil }
        if isNumberOnly(f.footer) { f.footer = nil }
        func add(_ b: TextPageBand?, align: TextAlign) -> TextPageBand {
            guard var b, !b.isBlank else { return TextPageBand(text: TextPageBand.pageField, align: align) }
            if !b.text.contains(TextPageBand.pageField) { b.text += "  " + TextPageBand.pageField }
            b.align = align
            return b
        }
        switch place {
        case .none, .custom: break
        case .bottomRight: f.footer = add(f.footer, align: .right)
        case .bottomCenter: f.footer = add(f.footer, align: .center)
        case .topRight: f.header = add(f.header, align: .right)
        }
    }

    private func pageNumbersButton(_ f: TextPageFormat) -> UIButton {
        let current = Self.numberPlace(f)
        var config = UIButton.Configuration.plain()
        config.title = current.title
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a; a.font = UIFont.systemFont(ofSize: PopoverMetrics.rowFont); return a
        }
        config.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0)
        let b = UIButton(configuration: config)
        b.showsMenuAsPrimaryAction = true
        b.isEnabled = writable
        b.accessibilityIdentifier = "textdoc.pageSetup.pageNumbers"
        b.menu = UIMenu(children: NumberPlace.allCases.map { place in
            UIAction(title: place.title, state: place == current ? .on : .off) { [weak self] _ in
                self?.apply { Self.placeNumbers(place, in: &$0) }
            }
        })
        Self.ownMenu(b)
        b.sizeToFit()
        return b
    }

    private func paperButton(_ f: TextPageFormat) -> UIButton {
        let current = f.paper ?? .a4
        var config = UIButton.Configuration.plain()
        config.title = current.name
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a; a.font = UIFont.systemFont(ofSize: PopoverMetrics.rowFont); return a
        }
        config.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0)
        let b = UIButton(configuration: config)
        b.showsMenuAsPrimaryAction = true
        b.isEnabled = writable
        b.accessibilityIdentifier = "textdoc.pageSetup.paper"
        b.menu = UIMenu(children: TextPaper.allCases.map { paper in
            let size = paper.size
            let subtitle = Self.usesInches
                ? "\((size.w / 72).formatted(.number.precision(.fractionLength(0...2)))) x \((size.h / 72).formatted(.number.precision(.fractionLength(0...2)))) in"
                : "\(Int((size.w / 72 * 25.4).rounded())) x \(Int((size.h / 72 * 25.4).rounded())) mm"
            return UIAction(title: paper.name, subtitle: subtitle, state: paper == current ? .on : .off) { [weak self] _ in
                self?.apply { $0.paper = paper == .a4 ? nil : paper }
            }
        })
        Self.ownMenu(b)
        b.sizeToFit()
        return b
    }

    /// The Mac: a click opens the app's own menu (`PointerMenu`) from the button's action. With the system's menu
    /// as the primary action, inside this panel the menu opened but a click on a row picked nothing.
    private static func ownMenu(_ b: UIButton) {
        guard PointerMenu.isOn, b.menu != nil else { return }
        b.showsMenuAsPrimaryAction = false
        b.addAction(UIAction { [weak b] _ in
            guard let b, let menu = b.menu else { return }
            PointerMenu.present(PointerMenuItem.items(from: menu), from: b, identifier: (b.accessibilityIdentifier ?? "") + ".menu")
        }, for: .primaryActionTriggered)
    }
}
