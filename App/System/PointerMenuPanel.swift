import UIKit
import NibEditing

/// One level of an open `PointerMenu`: the panel (the slash menu's colours, hairline border, soft shadow, 10 pt
/// corners) and its rows, headers and separators, scrolling when the window is shorter than the menu.
@MainActor
final class PointerMenuPanel: UIView {
    let items: [PointerMenuItem]
    private(set) var model: PointerMenuLevel
    /// The parent row that opened this submenu.
    var parentIndex: Int?

    private let metrics = PointerMenu.metrics
    private let scroll = UIScrollView()
    private let content = UIView()
    private var frames: [CGRect] = []
    private var rows: [Int: PointerMenuRowView] = [:]
    private let showsIcons: Bool
    private(set) var preferredWidth: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0

    static let separatorHeight: CGFloat = 9
    static let minWidth: CGFloat = 190
    static let maxWidth: CGFloat = 420

    init(items: [PointerMenuItem]) {
        self.items = items
        model = PointerMenuLevel(entries: items.map(\.entry))
        showsIcons = items.contains { $0.image != nil }
        super.init(frame: .zero)
        backgroundColor = PointerMenu.background
        layer.cornerRadius = metrics.corner
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 6)
        scroll.layer.cornerRadius = metrics.corner
        scroll.layer.cornerCurve = .continuous
        scroll.clipsToBounds = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        addSubview(scroll)
        scroll.addSubview(content)
        build()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (panel: PointerMenuPanel, _: UITraitCollection) in
            panel.layer.borderColor = UIColor.separator.resolvedColor(with: panel.traitCollection).cgColor
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Build

    private func build() {
        let font = UIFont.systemFont(ofSize: metrics.titleSize)
        let hint = PointerMenuRowView.shortcutFont
        var titleWidth: CGFloat = 0
        var trailing: CGFloat = 0
        for item in items {
            switch item.kind {
            case .action, .submenu:
                titleWidth = max(titleWidth, ceil((item.title as NSString).size(withAttributes: [.font: font]).width))
                var t: CGFloat = 0
                if let s = item.shortcut { t += ceil((s as NSString).size(withAttributes: [.font: hint]).width) }
                if item.checked || { if case .submenu = item.kind { true } else { false } }() {
                    t += PointerMenuRowView.accessoryWidth + (t > 0 ? PointerMenuRowView.accessoryGap : 0)
                }
                trailing = max(trailing, t)
            case .header:
                titleWidth = max(titleWidth, ceil((item.title as NSString).size(withAttributes:
                    [.font: UIFont.systemFont(ofSize: metrics.headerSize, weight: .semibold)]).width) - (showsIcons ? PointerMenuRowView.iconColumn : 0))
            case .separator: break
            }
        }
        let leading = PointerMenuRowView.padding + (showsIcons ? PointerMenuRowView.iconColumn : 0)
        let natural = 2 * metrics.inset + leading + titleWidth + (trailing > 0 ? PointerMenuRowView.trailingGap + trailing : 0)
            + PointerMenuRowView.padding + 4
        preferredWidth = min(Self.maxWidth, max(Self.minWidth, ceil(natural)))

        var y = metrics.inset
        let rowWidth = preferredWidth - 2 * metrics.inset
        for (i, item) in items.enumerated() {
            switch item.kind {
            case .action, .submenu:
                let f = CGRect(x: metrics.inset, y: y, width: rowWidth, height: metrics.rowHeight)
                let row = PointerMenuRowView(frame: f, item: item, metrics: metrics, showsIcon: showsIcons)
                content.addSubview(row)
                rows[i] = row
                frames.append(f)
                y += metrics.rowHeight
            case .header:
                let f = CGRect(x: metrics.inset, y: y, width: rowWidth, height: metrics.headerHeight)
                let label = UILabel(frame: f.insetBy(dx: PointerMenuRowView.padding, dy: 0).offsetBy(dx: 0, dy: 2))
                label.text = item.title
                label.font = .systemFont(ofSize: metrics.headerSize, weight: .semibold)
                label.textColor = .secondaryLabel
                label.accessibilityTraits = .header
                content.addSubview(label)
                frames.append(f)
                y += metrics.headerHeight
            case .separator:
                let f = CGRect(x: metrics.inset, y: y, width: rowWidth, height: Self.separatorHeight)
                let line = UIView(frame: CGRect(x: f.minX + PointerMenuRowView.padding, y: f.midY, width: f.width - 2 * PointerMenuRowView.padding,
                                                height: 1 / max(1, traitCollection.displayScale)))
                line.backgroundColor = .separator
                line.isAccessibilityElement = false
                content.addSubview(line)
                frames.append(f)
                y += Self.separatorHeight
            }
        }
        contentHeight = y + metrics.inset
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: contentHeight)
        scroll.contentSize = content.frame.size
        scroll.isScrollEnabled = contentHeight > bounds.height + 0.5
        scroll.showsVerticalScrollIndicator = scroll.isScrollEnabled
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: metrics.corner).cgPath
    }

    // MARK: Geometry

    /// The entry under `point` (panel coordinates), nil over the insets.
    func entryIndex(at point: CGPoint) -> Int? {
        let p = convert(point, to: content)
        return frames.firstIndex { $0.minX <= p.x && p.x <= $0.maxX && $0.minY <= p.y && p.y < $0.maxY }
    }

    /// Entry `i`'s frame in panel coordinates.
    func rowFrame(_ i: Int) -> CGRect { content.convert(frames[i], to: self) }

    func isSubmenu(_ i: Int) -> Bool {
        guard items.indices.contains(i), case .submenu = items[i].kind else { return false }
        return true
    }

    func isSelectableRow(_ i: Int) -> Bool { model.isSelectable(i) }

    var firstAccessibleRow: UIView? {
        model.selected.flatMap { rows[$0] } ?? rows.keys.sorted().first.flatMap { rows[$0] }
    }

    // MARK: Selection

    func hover(_ i: Int?) { model.hover(i); refresh() }
    func select(_ i: Int) { model.select(i); refresh() }
    func move(_ step: Int) { model.move(step); refresh(reveal: true) }
    func first() { model.first(); refresh(reveal: true) }
    func last() { model.last(); refresh(reveal: true) }

    func typeSelect(_ prefix: String) -> Bool {
        let hit = model.typeSelect(prefix)
        refresh(reveal: true)
        return hit
    }

    private func refresh(reveal: Bool = false) {
        for (i, row) in rows { row.isHighlighted = i == model.selected }
        guard reveal, let i = model.selected, scroll.isScrollEnabled else { return }
        scroll.scrollRectToVisible(frames[i].insetBy(dx: 0, dy: -metrics.inset), animated: false)
        if let row = rows[i] { UIAccessibility.post(notification: .layoutChanged, argument: row) }
    }

    /// The picked row blinks once before the menu goes, as on macOS.
    func flash(_ i: Int, then done: @escaping () -> Void) {
        guard let row = rows[i] else { return done() }
        row.isHighlighted = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            row.isHighlighted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { done() }
        }
    }
}

/// A menu row: highlight, icon, title, trailing shortcut, check mark or submenu chevron. The slash menu's rows are
/// these too (`PointerMenuView`).
@MainActor
final class PointerMenuRowView: UIView {
    static let padding: CGFloat = 8
    static let iconWidth: CGFloat = 18
    static let iconGap: CGFloat = 8
    static var iconColumn: CGFloat { iconWidth + iconGap }
    static let trailingGap: CGFloat = 20
    static let accessoryWidth: CGFloat = 14
    static let accessoryGap: CGFloat = 6
    static let shortcutFont = UIFont.systemFont(ofSize: 15)

    private let highlight = UIView()
    private let iconView = UIImageView()
    private let label = UILabel()
    private let trailingLabel = UILabel()
    private let accessory = UIImageView()
    private let enabled: Bool
    private let destructive: Bool

    var isHighlighted = false {
        didSet {
            guard isHighlighted != oldValue else { return }
            highlight.isHidden = !isHighlighted
            applyColours()
            if isHighlighted { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
        }
    }

    convenience init(frame: CGRect, item: PointerMenuItem, metrics: MenuMetrics, showsIcon: Bool) {
        let isSubmenu: Bool = if case .submenu = item.kind { true } else { false }
        self.init(frame: frame, title: item.title, image: item.image, shortcut: item.shortcut, checked: item.checked,
                  submenu: isSubmenu, destructive: item.destructive, enabled: item.enabled, metrics: metrics, showsIcon: showsIcon)
        accessibilityIdentifier = item.identifier
    }

    init(frame: CGRect, title: String, image: UIImage?, shortcut: String? = nil, checked: Bool = false, submenu: Bool = false,
         destructive: Bool = false, enabled: Bool, metrics: MenuMetrics, showsIcon: Bool = true) {
        self.enabled = enabled
        self.destructive = destructive
        super.init(frame: frame)
        isUserInteractionEnabled = false
        highlight.frame = bounds
        highlight.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        highlight.backgroundColor = NibPalette.accent
        highlight.layer.cornerRadius = metrics.selectionCorner
        highlight.layer.cornerCurve = .continuous
        highlight.isHidden = true
        addSubview(highlight)
        var x = Self.padding
        if showsIcon {
            iconView.image = image
            iconView.contentMode = .center
            iconView.frame = CGRect(x: x, y: 0, width: Self.iconWidth, height: frame.height)
            addSubview(iconView)
            x += Self.iconColumn
        }
        // Trailing edge: the check mark or submenu chevron last, the shortcut before it.
        var trailingWidth: CGFloat = 0
        if checked || submenu {
            let name = submenu ? "chevron.right" : "checkmark"
            accessory.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: submenu ? 12 : 13,
                                                                                                         weight: .semibold))
            accessory.contentMode = .center
            trailingWidth = Self.accessoryWidth
            accessory.frame = CGRect(x: frame.width - Self.padding - trailingWidth, y: 0, width: trailingWidth, height: frame.height)
            addSubview(accessory)
        }
        if let shortcut {
            trailingLabel.text = shortcut
            trailingLabel.font = Self.shortcutFont
            trailingLabel.textAlignment = .right
            let w = ceil((shortcut as NSString).size(withAttributes: [.font: Self.shortcutFont]).width)
            if trailingWidth > 0 { trailingWidth += Self.accessoryGap }
            trailingLabel.frame = CGRect(x: frame.width - Self.padding - trailingWidth - w, y: 0, width: w, height: frame.height)
            trailingWidth += w
            addSubview(trailingLabel)
        }
        let end = frame.width - Self.padding - (trailingWidth > 0 ? trailingWidth + 12 : 0)
        label.frame = CGRect(x: x, y: 0, width: max(0, end - x), height: frame.height)
        label.text = title
        label.font = .systemFont(ofSize: metrics.titleSize)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        applyColours()
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .button
        if checked { accessibilityValue = "checked" }
        if submenu { accessibilityHint = "Opens a submenu" }
        if !enabled { accessibilityTraits.insert(.notEnabled) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func applyColours() {
        let fg: UIColor = isHighlighted ? .white
            : !enabled ? .tertiaryLabel
            : destructive ? .systemRed
            : .label
        label.textColor = fg
        iconView.tintColor = fg
        accessory.tintColor = isHighlighted ? .white : enabled ? .secondaryLabel : .tertiaryLabel
        trailingLabel.textColor = isHighlighted ? UIColor.white.withAlphaComponent(0.85) : .secondaryLabel
    }
}
