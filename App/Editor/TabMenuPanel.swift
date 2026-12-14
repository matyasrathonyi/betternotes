import UIKit
import NibEditing

/// The active tab's menu: a popover under the tab's
/// chevron with three cards. The title (editable: renaming happens here), then Location,
/// Last Edit, Pages and Recognition Language, then Convert to Whiteboard, Move to a Different Folder,
/// Open in New Window and the red Close Other Tabs. On the 11 inch (points): 340 wide, cards 18 in from the sides, 24 from the top and
/// 16 apart, a 55.5 pt title card with an 18 pt semibold title, 50 pt rows with 15 pt text, radius 20.
final class TabMenuPanel: PopoverPage, UITextFieldDelegate {
    struct Info {
        var title: String
        var location: String
        var lastEdit: String
        var pages: String
        var canRename: Bool
        var canMove: Bool
        var canOpenInNewWindow: Bool
        var canConvert: Bool
        var hasOtherTabs: Bool
    }

    var info: Info
    var onRename: ((String) -> Void)?
    var onConvertToWhiteboard: (() -> Void)?
    var onMove: (() -> Void)?
    /// Tags...
    var onTags: (() -> Void)?
    var onOpenInNewWindow: (() -> Void)?
    var onCloseOtherTabs: (() -> Void)?

    override var pageWidth: CGFloat { 340 }

    init(info: Info) {
        self.info = info
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var stackSpacing: CGFloat { PopoverMetrics.isDense ? 10 : 16 }
    override var stackMargins: NSDirectionalEdgeInsets {
        PopoverMetrics.isDense ? NSDirectionalEdgeInsets(top: 14, leading: 12, bottom: 12, trailing: 12)
                               : NSDirectionalEdgeInsets(top: 24, leading: 18, bottom: 18, trailing: 18)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "tabMenu"
    }

    override func viewWillAppear(_ animated: Bool) {
        navigationController?.setNavigationBarHidden(true, animated: false)
        super.viewWillAppear(animated)
    }

    /// With the bar hidden, the popover's height counted its 13 pt arrow area
    /// as content: the navigation controller reports the body plus the arrow, while the page is laid out
    /// from the body's top (the cards sit 24 pt under it). `settleHeight` sized it
    /// to the content alone, so the last 13 pt were cut: the bottom card sat about 5 pt from the
    /// popover's edge instead of 18 (its side inset), and its corners could not be concentric with the
    /// popover's. The arrow area is counted as the bar.
    static let arrowArea: CGFloat = 13

    override func barHeight(_ nav: UINavigationController) -> CGFloat {
        guard nav.isNavigationBarHidden else { return super.barHeight(nav) }
        let arrow = nav.popoverPresentationController?.arrowDirection ?? .unknown
        return arrow == .up || arrow == .down ? Self.arrowArea : 0
    }

    override func build() {
        stack.addArrangedSubview(titleCard())
        stack.addArrangedSubview(roundedCard([
            infoRow("Location", info.location, id: "tabMenu.location"),
            infoRow("Last Edit", info.lastEdit, id: "tabMenu.lastEdit"),
            infoRow("Pages", info.pages, id: "tabMenu.pages"),
            languageRow(),
        ]))
        stack.addArrangedSubview(roundedCard([
            actionRow("Convert to Whiteboard", id: "tabMenu.convertToWhiteboard",
                      enabled: info.canConvert && onConvertToWhiteboard != nil) { [weak self] in self?.close(then: self?.onConvertToWhiteboard) },
            actionRow("Move to a Different Folder", id: "tabMenu.move", enabled: info.canMove) { [weak self] in
                self?.close(then: self?.onMove)
            },
            actionRow("Tags\u{2026}", id: "tabMenu.tags", enabled: info.canMove && onTags != nil) { [weak self] in
                self?.close(then: self?.onTags)
            },
            actionRow("Open in New Window", id: "tabMenu.newWindow", enabled: info.canOpenInNewWindow) { [weak self] in
                self?.close(then: self?.onOpenInNewWindow)
            },
            actionRow("Close Other Tabs", id: "tabMenu.closeOthers", enabled: info.hasOtherTabs, destructive: true) { [weak self] in
                self?.close(then: self?.onCloseOtherTabs)
            },
        ]))
    }

    /// A newer Last Edit read after the menu opened: the row's text changes in place (its size does not).
    func setLastEdit(_ text: String) {
        guard text != info.lastEdit else { return }
        info.lastEdit = text
        guard isViewLoaded, let value = view.findView(id: "tabMenu.lastEdit") as? UILabel else { return }
        value.text = text
        value.superview?.accessibilityValue = text
    }

    private func close(then action: (() -> Void)?) {
        commitTitle()
        PopoverMotion.dismiss(self) { action?() }
    }

    /// The popover's corners fit a 31.4 pt circle (iPadOS 26, measured at 2x)
    /// and the cards sit 18 pt in, so their corners should fit 13.4. Measured on the simulator, a 12 pt
    /// layer corner fitted 11.1, so 14.
    static let cardRadius: CGFloat = 14

    private func roundedCard(_ rows: [UIView]) -> UIView {
        let c = card(rows)
        c.layer.cornerRadius = Self.cardRadius
        return c
    }

    // MARK: Title

    private weak var titleField: UITextField?

    private func titleCard() -> UIView {
        let field = UITextField()
        field.text = info.title
        field.font = .systemFont(ofSize: 18, weight: .semibold)
        field.textColor = .label
        field.isEnabled = info.canRename
        field.returnKeyType = .done
        field.autocapitalizationType = .sentences
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.accessibilityIdentifier = "tabMenu.title"
        field.accessibilityLabel = "Title"
        field.heightAnchor.constraint(equalToConstant: 55).isActive = true
        titleField = field
        let c = roundedCard([field])
        return c
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) { commitTitle() }

    private func commitTitle() {
        guard let field = titleField else { return }
        let name = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            field.text = info.title
            return
        }
        guard name != info.title else { return }
        info.title = name
        onRename?(name)
    }

    // MARK: Rows

    private func label(_ text: String, color: UIColor) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: Self.rowFont)
        l.textColor = color
        return l
    }

    private func infoRow(_ title: String, _ value: String, id: String) -> UIView {
        let name = label(title, color: .secondaryLabel)
        name.setContentHuggingPriority(.required, for: .horizontal)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        let v = label(value, color: .label)
        v.textAlignment = .right
        v.lineBreakMode = .byTruncatingMiddle
        v.accessibilityIdentifier = id
        let row = UIStackView(arrangedSubviews: [name, v])
        row.spacing = 12
        row.alignment = .center
        row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        row.isAccessibilityElement = true
        row.accessibilityLabel = title
        row.accessibilityValue = value
        return row
    }

    /// Recognition Language: the blue value opens the language list. Nib's on-device
    /// recognition detects the language itself, so the list has Auto Detect only.
    private func languageRow() -> UIView {
        let name = label("Recognition Language", color: .secondaryLabel)
        name.setContentHuggingPriority(.required, for: .horizontal)
        var config = UIButton.Configuration.plain()
        var t = AttributedString("Auto Detect")
        t.font = .systemFont(ofSize: Self.rowFont)
        config.attributedTitle = t
        config.baseForegroundColor = NibPalette.accentText
        config.contentInsets = .zero
        let value = UIButton(configuration: config)
        value.contentHorizontalAlignment = .trailing
        value.showsMenuAsPrimaryAction = true
        value.menu = UIMenu(children: [UIAction(title: "Auto Detect", state: .on) { _ in }])
        value.accessibilityIdentifier = "tabMenu.recognitionLanguage"
        value.accessibilityLabel = "Recognition Language, Auto Detect"
        let row = UIStackView(arrangedSubviews: [name, value])
        row.spacing = 12
        row.alignment = .center
        row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        return row
    }

    private func actionRow(_ title: String, id: String, enabled: Bool, destructive: Bool = false,
                           action: @escaping () -> Void) -> UIView {
        var config = UIButton.Configuration.plain()
        var t = AttributedString(title)
        t.font = .systemFont(ofSize: Self.rowFont)
        config.attributedTitle = t
        config.contentInsets = .zero
        let b = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        b.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.baseForegroundColor = !b.isEnabled ? .tertiaryLabel : destructive ? .systemRed : NibPalette.accentText
            b.configuration = c
        }
        b.isEnabled = enabled
        if !enabled { b.accessibilityHint = "Not available" }
        b.contentHorizontalAlignment = .leading
        b.accessibilityIdentifier = id
        b.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        // The Mac's dense rows light up under the pointer, as the panels' rows and the app's menus.
        if PopoverMetrics.isDense { PointerChrome.install(on: b, corner: 6, outset: 8) }
        return b
    }
}

private extension UIView {
    func findView(id: String) -> UIView? {
        if accessibilityIdentifier == id { return self }
        for v in subviews { if let hit = v.findView(id: id) { return hit } }
        return nil
    }
}
