import UIKit
import NibEditing

/// The Accessories popover: `Show Recordings`, `Zoom Window`, `Ruler`, `Time Keeper`
/// in one card, `Toolbar Customization` in a second. It was a native menu, which
/// opened over the right half of the tool row and hid it.
/// On the 11 inch (points): 320 wide, the card right under the title bar, rows 44.5 tall with
/// the icon 17 pt and the title 49 pt into the card, 16 pt between the cards, a 44 pt second card and
/// 15.5 pt under it.
final class AccessoriesPanel: PopoverPage {
    struct Row {
        var title: String
        var symbol: String
        var action: (() -> Void)?
    }

    private let rows: [Row]
    private let onCustomize: (() -> Void)?
    private let panelTitle: String
    private let idPrefix: String
    /// Rows with a check mark (the active tool in More Tools).
    private let checked: Set<String>

    /// `title` and `idPrefix`: Accessories, or the More Tools popover (a
    /// `Tools` card with the folded tools, then `Toolbar Customization`).
    init(rows: [Row], onCustomize: (() -> Void)?, title: String = "Accessories", idPrefix: String = "accessories",
         checked: Set<String> = []) {
        self.rows = rows
        self.onCustomize = onCustomize
        panelTitle = title
        self.idPrefix = idPrefix
        self.checked = checked
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var pageWidth: CGFloat { 320 }
    override var stackSpacing: CGFloat { 16 }
    override var stackMargins: NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: 0, leading: PopoverMetrics.sideInset, bottom: 15.5, trailing: PopoverMetrics.sideInset)
    }

    override func viewDidLoad() {
        title = panelTitle
        view.accessibilityIdentifier = "popover.\(idPrefix)"
        super.viewDidLoad()
    }

    override func build() {
        stack.addArrangedSubview(card(rows.map { row(title: $0.title, symbol: $0.symbol, height: 44.5, action: $0.action) },
                                      insets: .init(top: 0, leading: 17, bottom: 0, trailing: 16)))
        stack.addArrangedSubview(card([row(title: "Toolbar Customization", symbol: nil, height: 44, action: onCustomize)]))
    }

    private func row(title: String, symbol: String?, height: CGFloat, action: (() -> Void)?) -> UIView {
        var config = UIButton.Configuration.plain()
        var t = AttributedString(title)
        t.font = .systemFont(ofSize: PopoverMetrics.rowFont)
        config.attributedTitle = t
        if let symbol {
            config.image = NibIcon.image(symbol, pointSize: 17)
            config.imagePadding = 11
            config.imageReservedLayoutWidth(21)
        }
        config.baseForegroundColor = action == nil ? .tertiaryLabel : .label
        config.contentInsets = .zero
        let b = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            PopoverMotion.dismiss(self) { action?() }
        })
        b.contentHorizontalAlignment = .leading
        b.isEnabled = action != nil
        b.accessibilityLabel = title
        b.accessibilityIdentifier = "\(idPrefix).\(title)"
        if checked.contains(title) { b.accessibilityTraits.insert(.selected) }
        if action == nil { b.accessibilityHint = "Not available yet" }
        b.heightAnchor.constraint(equalToConstant: height).isActive = true
        return b
    }
}

private extension UIButton.Configuration {
    /// Keeps titles aligned when glyphs differ in width.
    mutating func imageReservedLayoutWidth(_ width: CGFloat) {
        guard let image else { return }
        let side = max(image.size.width, width)
        self.image = UIGraphicsImageRenderer(size: CGSize(width: side, height: image.size.height)).image { _ in
            image.draw(at: CGPoint(x: (side - image.size.width) / 2, y: 0))
        }.withRenderingMode(.alwaysTemplate)
    }
}
