import UIKit
import NibEditing

/// The dark floating pill over or under a selection (measured): an opaque
/// #2A2D2E capsule 44 pt tall, the first icon centre 27 pt in from the end, a 44 pt pitch, icon ink about
/// 20 pt, 1 px dividers 32 pt tall that add 9 pt, Delete in red. One class for every object kind;
/// the controller fills it with the items of the current state.
/// The bar's scroll view: a drag that starts on a button still scrolls the bar (UIKit keeps a control's touch).
private final class BarScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

final class ObjectBar: UIView {
    enum Item {
        case button(id: String, symbol: String, label: String, style: Style = .normal, action: () -> Void)
        case menu(id: String, symbol: String, label: String, menu: () -> [UIMenuElement])
        /// A colour dot with a chevron (text and shapes) or colour wheel (lasso); opens the
        /// `Change Color` popover from itself.
        case color(id: String, label: String, color: UIColor?, wheel: Bool, action: (UIView) -> Void)
        /// A sticky note's colour square with a menu of the note colours.
        case square(id: String, label: String, color: UIColor, menu: () -> [UIMenuElement])
        /// The black size pill (`22`).
        case pill(id: String, title: String, label: String, action: (UIView) -> Void)
        /// A text title that opens a menu (full-page typing's paragraph style, `H1`).
        case titleMenu(id: String, title: String, label: String, menu: () -> [UIMenuElement])
        case divider
    }

    enum Style { case normal, destructive, selected, disabled }

    static let height: CGFloat = 44
    /// The bar colour, (42, 45, 46).
    static let background = UIColor(red: 42 / 255, green: 45 / 255, blue: 46 / 255, alpha: 1)
    /// The bar glyphs are 19 to 22 pt across (More 23). Nib's
    /// icons at 16 pt drew 12.5 to 16.5 (the SF-era size); at 20 they draw 16 to 20, More at 22 draws 23.
    static let iconPointSize: CGFloat = 20
    private let stack = UIStackView()
    /// A bar wider than its window (a phone, a narrow window) scrolls inside it (`fittedSize(in:)`); one that fits
    /// does not move. The scroll view keeps the stack's width while nothing narrows the bar.
    private let scroll = BarScrollView()
    private(set) var buttons: [String: UIButton] = [:]
    /// The bar's menus (More, the sticky colours, H1) open on
    /// this side of the bar, the side away from the selection, so the menu never covers the bar or
    /// the button that opened it. Asked when a menu opens; nil means the half of the screen with more
    /// room.
    var menuOpensAbove: (() -> Bool)?
    /// Title menus take their title's width instead of the 44 pt cell (set before `setItems`).
    var sizesTitlesToFit = false

    init(id: String) {
        super.init(frame: .zero)
        accessibilityIdentifier = id
        backgroundColor = Self.background
        layer.cornerRadius = Self.height / 2
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        overrideUserInterfaceStyle = .dark
        stack.alignment = .center
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.delaysContentTouches = false
        scroll.clipsToBounds = true
        addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            // The bar's own width is the stack's unless its frame (`fittedSize(in:)`) makes it narrower.
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).withPriority(.defaultHigh),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func button(_ id: String) -> UIButton? { buttons[id] }

    /// The bar's size in `host`: its content's, no wider than the host less 12 pt each side (`ObjectBarFit`); a
    /// narrower bar scrolls.
    func fittedSize(in host: UIView) -> CGSize {
        let size = systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(width: CGFloat(ObjectBarFit.width(content: Double(size.width), host: Double(host.bounds.width))),
                      height: size.height)
    }

    /// While a second capsule (Text Style, list) is open over the bar, the bar's other buttons dim.
    func dim(except keep: Set<String>, _ on: Bool) {
        for (id, b) in buttons { b.alpha = on && !keep.contains(id) ? 0.4 : 1 }
    }

    func setItems(_ items: [Item]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttons = [:]
        for item in items {
            switch item {
            case .divider:
                let d = UIView()
                d.backgroundColor = UIColor(white: 1, alpha: 0.22)
                d.translatesAutoresizingMaskIntoConstraints = false
                let box = UIView()
                box.translatesAutoresizingMaskIntoConstraints = false
                box.addSubview(d)
                DisplayPixel.sizeLine(d, length: 32, flat: false)
                NSLayoutConstraint.activate([
                    box.widthAnchor.constraint(equalToConstant: 9), box.heightAnchor.constraint(equalToConstant: 32),
                    d.centerXAnchor.constraint(equalTo: box.centerXAnchor), d.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                ])
                stack.addArrangedSubview(box)
            case let .button(id, symbol, label, style, action):
                let b = Self.iconButton(symbol: symbol, label: label, id: id, style: style)
                b.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
                add(b, id)
            case let .menu(id, symbol, label, menu):
                let b = Self.iconButton(symbol: symbol, label: label, id: id, style: .normal, menuButton: true)
                b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { done in done(menu()) }])
                b.showsMenuAsPrimaryAction = true
                (b as? BarMenuButton)?.estimatedMenuHeight = id.hasSuffix(".more") ? 480 : 260
                (b as? BarMenuButton)?.menuElements = menu
                // The menu keeps its order whichever way it opens; UIKit would reverse a menu that
                // opens upward.
                b.preferredMenuElementOrder = .fixed
                add(b, id)
            case let .titleMenu(id, title, label, menu):
                let b = BarMenuButton(type: .system)
                var c = UIButton.Configuration.plain()
                var t = AttributedString(title)
                // `H1` in 17 pt medium, white.
                t.font = .systemFont(ofSize: 17, weight: .medium)
                c.attributedTitle = t
                c.baseForegroundColor = .white
                c.contentInsets = .zero
                b.configuration = c
                b.accessibilityLabel = label
                b.accessibilityValue = title
                b.accessibilityIdentifier = id
                b.toolTip = label
                b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { done in done(menu()) }])
                b.showsMenuAsPrimaryAction = true
                b.preferredMenuElementOrder = .fixed
                b.estimatedMenuHeight = 150
                // `sizesTitlesToFit` (the text document's format bar): as wide as the title (a font name), at least 44 pt.
                let titleWidth = (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .medium)]).width
                add(b, id, width: sizesTitlesToFit ? max(44, ceil(titleWidth) + 16) : 44)
            case let .color(id, label, color, wheel, action):
                let b = UIButton(type: .system)
                var c = UIButton.Configuration.plain()
                c.image = wheel ? Self.colorWheel() : Self.colorDot(color ?? .black)
                c.contentInsets = .zero
                b.configuration = c
                b.accessibilityLabel = label
                b.accessibilityIdentifier = id
                b.toolTip = label
                b.addAction(UIAction { [weak b] _ in if let b { action(b) } }, for: .primaryActionTriggered)
                add(b, id)
            case let .square(id, label, color, menu):
                let b = BarMenuButton(type: .system)
                var c = UIButton.Configuration.plain()
                c.image = ObjectsController.square(color)
                c.contentInsets = .zero
                b.configuration = c
                b.accessibilityLabel = label
                b.accessibilityIdentifier = id
                b.toolTip = label
                b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { done in done(menu()) }])
                b.showsMenuAsPrimaryAction = true
                b.preferredMenuElementOrder = .fixed
                b.estimatedMenuHeight = 440
                add(b, id)
            case let .pill(id, title, label, action):
                let b = UIButton(type: .system)
                var c = UIButton.Configuration.filled()
                c.baseBackgroundColor = .black
                c.baseForegroundColor = .white
                c.cornerStyle = .capsule
                var t = AttributedString(title)
                t.font = .systemFont(ofSize: 15, weight: .semibold)
                c.attributedTitle = t
                c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 9)
                b.configuration = c
                b.accessibilityLabel = label
                b.accessibilityValue = title
                b.accessibilityIdentifier = id
                b.toolTip = label
                b.translatesAutoresizingMaskIntoConstraints = false
                // The size pill is 40 x 30 pt.
                b.heightAnchor.constraint(equalToConstant: 30).isActive = true
                b.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
                PointerChrome.install(on: b, shape: .capsule(), deepen: true)
                b.addAction(UIAction { [weak b] _ in if let b { action(b) } }, for: .primaryActionTriggered)
                let box = UIView()
                box.translatesAutoresizingMaskIntoConstraints = false
                box.addSubview(b)
                NSLayoutConstraint.activate([
                    box.heightAnchor.constraint(equalToConstant: Self.height),
                    b.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
                    b.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
                    b.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                ])
                buttons[id] = b
                stack.addArrangedSubview(box)
            }
        }
        invalidateIntrinsicContentSize()
    }

    private func add(_ b: UIButton, _ id: String, width: CGFloat = 44) {
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: width), b.heightAnchor.constraint(equalToConstant: 44)])
        // The Mac: the hover fill where the selected highlight sits (37 pt inside the 44 pt cell).
        PointerChrome.install(on: b, corner: 10, inset: 3.5)
        buttons[id] = b
        stack.addArrangedSubview(b)
    }

    static func iconButton(symbol: String, label: String, id: String, style: Style, menuButton: Bool = false) -> UIButton {
        let b = menuButton ? BarMenuButton(type: .system) : UIButton(type: .system)
        var c = UIButton.Configuration.plain()
        // The More circle is drawn a little larger (23 pt of ink). Nib's scissors is
        // drawn on the set's keylines, so it takes the bar's size (SF's wide scissors needed 13 pt).
        let size: CGFloat = symbol == "ellipsis.circle" ? iconPointSize + 2 : iconPointSize
        // The selected (on) state shows the solid variant: a locked object's lock, Edit Shape while
        // editing, Text Style while its bar is open.
        c.image = icon(symbol, pointSize: size, selected: style == .selected)
        c.contentInsets = .zero
        c.baseForegroundColor = switch style {
        case .destructive: UIColor(red: 1, green: 0.36, blue: 0.33, alpha: 1)
        case .disabled: UIColor(white: 1, alpha: 0.3)
        default: .white
        }
        if style == .selected {
            c.background.backgroundColor = UIColor(white: 1, alpha: 0.16)
            c.background.cornerRadius = 10
            // The highlight is 37 pt inside the 44 pt cell.
            c.background.backgroundInsets = NSDirectionalEdgeInsets(top: 3.5, leading: 3.5, bottom: 3.5, trailing: 3.5)
        }
        b.configuration = c
        b.isEnabled = style != .disabled
        b.accessibilityLabel = label
        b.accessibilityIdentifier = id
        b.toolTip = label
        if style == .selected { b.accessibilityTraits.insert(.selected) }
        return b
    }

    /// Text Style (a bold B beside an italic I), Edit Shape and Change Stroke: Nib icons
    /// (Design/Icons/manifest.tsv `textStyle`, `editShape`, `stroke`).
    static let textStyleGlyph = "textStyle"
    static let editShapeGlyph = "editShape"
    static let strokeGlyph = "stroke"

    /// A Nib icon (solid while `selected`), or a keep-native SF Symbol at the light weight (a
    /// keep-native symbol has no solid variant, so `selected` leaves it as it is).
    static func icon(_ symbol: String, pointSize: CGFloat, selected: Bool = false) -> UIImage? {
        NibIcon.image(symbol, pointSize: pointSize, selected: selected && NibIcon.isIcon(symbol))
    }

    /// A dot in `color` with a small chevron, as on the text and shape bars.
    static func colorDot(_ color: UIColor) -> UIImage {
        // The colour well measures 20 pt across.
        let size = CGSize(width: 22, height: 22)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
            // The well is the object's colour,
            // filled, with no ring, and a small light chevron (the ring read as an outlined circle).
            color.setFill()
            UIBezierPath(ovalIn: r).fill()
            let light = color.cgColor.components.map { ($0.first ?? 0) > 0.6 } ?? false
            (light ? UIColor(white: 0, alpha: 0.7) : UIColor(white: 1, alpha: 0.85)).setStroke()
            let chevron = UIBezierPath()
            chevron.move(to: CGPoint(x: 8.25, y: 10))
            chevron.addLine(to: CGPoint(x: 11, y: 12.75))
            chevron.addLine(to: CGPoint(x: 13.75, y: 10))
            chevron.lineWidth = 1.2
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            chevron.stroke()
            _ = ctx
        }.withRenderingMode(.alwaysOriginal)
    }

    /// A small colour wheel (the lasso's colour button), drawn in code.
    static func colorWheel() -> UIImage {
        // The wheel is 20 pt across (40 px).
        let size = CGSize(width: 22, height: 22)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = CGPoint(x: 11, y: 11)
            let n = 12
            for i in 0..<n {
                let a0 = CGFloat(i) / CGFloat(n) * 2 * .pi - .pi / 2
                let a1 = CGFloat(i + 1) / CGFloat(n) * 2 * .pi - .pi / 2
                let p = UIBezierPath()
                p.move(to: c)
                p.addArc(withCenter: c, radius: 10, startAngle: a0, endAngle: a1 + 0.02, clockwise: true)
                p.close()
                UIColor(hue: CGFloat(i) / CGFloat(n), saturation: 0.75, brightness: 0.95, alpha: 1).setFill()
                p.fill()
            }
            UIColor(white: 0.11, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 7, y: 7, width: 8, height: 8)).fill()
            _ = ctx
        }.withRenderingMode(.alwaysOriginal)
    }
}

/// A bar button whose system menu opens on the far side of its bar from the selection
/// (`ObjectBar.menuOpensAbove`), instead of over the button.
/// UIKit lays a button's menu out against the button's own frame and slides it over the
/// bar when that is where the room is; the highlight preview is therefore a clear 1 pt source just
/// past the bar's edge on the chosen side, and the menu grows out of it.
final class BarMenuButton: UIButton {
    enum Side { case above, below, left, right }

    /// About how tall the menu is (a More menu about 480 pt at Small text), to pick a side it fits on.
    var estimatedMenuHeight: CGFloat = 200
    /// The menu's items, to estimate its height from what it will show. The fixed 480 pt
    /// guess for More menus was short of the lasso's (about 520 pt in portrait), so the side picked
    /// could not hold it and UIKit grew the menu back over the bar and its own button.
    var menuElements: (() -> [UIMenuElement])?

    /// About how tall the system menu with `elements` is: rows at the body text's line height plus
    /// 16 pt, a small or medium palette row 60 pt, 18 pt between inline groups, 12 pt above and below.
    static func estimatedHeight(of elements: [UIMenuElement]) -> CGFloat {
        let row = ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight) + 16
        var rows = 0, palettes = 0, groups = 0
        var loose = false
        func walk(_ items: [UIMenuElement]) {
            for e in items {
                if let m = e as? UIMenu, m.options.contains(.displayInline) {
                    if m.preferredElementSize == .small || m.preferredElementSize == .medium {
                        palettes += 1
                        groups += 1
                    } else {
                        groups += 1
                        walk(m.children)
                    }
                } else {
                    rows += 1
                    loose = true
                }
            }
        }
        walk(elements)
        if loose { groups += 1 }
        return 24 + CGFloat(rows) * row + CGFloat(palettes) * 60 + CGFloat(max(0, groups - 1)) * 18
    }

    private var neededHeight: CGFloat {
        guard let elements = menuElements?(), !elements.isEmpty else { return estimatedMenuHeight }
        return max(Self.estimatedHeight(of: elements), 120)
    }
    /// The system menu's width at Small text (measured 235 pt in the lasso More menu).
    static let menuWidth: CGFloat = 240
    private var region: UIView?

    private var bar: ObjectBar? {
        var v: UIView? = superview
        while let s = v, !(s is ObjectBar) { v = s.superview }
        return v as? ObjectBar
    }

    /// The side of the bar the menu opens on: the preferred vertical side when it fits, else the
    /// other, else beside the bar's end nearer the button, else the roomier vertical side.
    func menuSide() -> Side? {
        guard let bar, let window else { return nil }
        let inWindow = bar.convert(bar.bounds, to: window)
        let roomAbove = inWindow.minY - window.safeAreaInsets.top - 8
        let roomBelow = window.bounds.maxY - window.safeAreaInsets.bottom - inWindow.maxY - 8
        let preferAbove = bar.menuOpensAbove?() ?? (inWindow.midY > window.bounds.midY)
        let needed = neededHeight
        if (preferAbove ? roomAbove : roomBelow) >= needed { return preferAbove ? .above : .below }
        if (preferAbove ? roomBelow : roomAbove) >= needed { return preferAbove ? .below : .above }
        let nearRight = convert(bounds, to: bar).midX >= bar.bounds.midX
        let fitsRight = window.bounds.maxX - inWindow.maxX - 16 >= Self.menuWidth
        let fitsLeft = inWindow.minX - 16 >= Self.menuWidth
        if fitsRight && (nearRight || !fitsLeft) { return .right }
        if fitsLeft { return .left }
        return roomAbove > roomBelow ? .above : .below
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let bar, let host = bar.superview, let side = menuSide() else {
            return super.contextMenuInteraction(interaction, previewForHighlightingMenuWithConfiguration: configuration)
        }
        let b = bar.convert(bar.bounds, to: host), me = convert(bounds, to: host)
        // A 1 pt source just past the bar's edge: iOS 26 grows the menu out of its source, aligned
        // to it, so the menu starts beyond the bar instead of on the button.
        let frame: CGRect = switch side {
        case .above: CGRect(x: me.minX, y: b.minY - 7, width: me.width, height: 1)
        case .below: CGRect(x: me.minX, y: b.maxY + 6, width: me.width, height: 1)
        // Beside the bar: a source as wide as the menu past the bar's end, level with the bar.
        case .right: CGRect(x: b.maxX + 8, y: b.minY, width: Self.menuWidth, height: b.height)
        case .left: CGRect(x: b.minX - 8 - Self.menuWidth, y: b.minY, width: Self.menuWidth, height: b.height)
        }
        let v = region ?? UIView()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        v.frame = frame
        if v.superview !== host { host.addSubview(v) }
        region = v
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(rect: v.bounds)
        return UITargetedPreview(view: v, parameters: parameters)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let region, region.window != nil else {
            return super.contextMenuInteraction(interaction, previewForDismissingMenuWithConfiguration: configuration)
        }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(rect: region.bounds)
        return UITargetedPreview(view: region, parameters: parameters)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        PointerChrome.endHover(on: self)
        let done: () -> Void = { [weak self] in
            self?.region?.removeFromSuperview()
            self?.region = nil
        }
        if let animator { animator.addCompletion(done) } else { done() }
    }
}

/// The sub-bar under the tool row for an object tool (Text and Shapes): a dark
/// pill of 37 pt tiles, a colour well, value pills. Shown where the pen options capsule sits.
final class ObjectSubBar: UIView, DockableSubBar {
    enum Item {
        case tile(id: String, symbol: String, label: String, selected: Bool, action: (UIView) -> Void)
        case menuTile(id: String, symbol: String, label: String, menu: () -> [UIMenuElement])
        /// A black value pill with a chevron (`22`, `Modern`).
        case value(id: String, title: String, label: String, width: CGFloat, font: UIFont?, action: (UIView) -> Void)
        case color(id: String, label: String, color: UIColor, action: (UIView) -> Void)
        /// A colour square tile (the Sticky Note tool's pastels), ringed when selected.
        case swatch(id: String, label: String, color: UIColor, selected: Bool, action: (UIView) -> Void)
        /// Wider tile with an icon and a title (`Pin Text Tool`, tinted while on).
        case labeled(id: String, symbol: String, title: String, selected: Bool, action: (UIView) -> Void)
        case divider
    }

    private let stack = UIStackView()
    private(set) var views: [String: UIView] = [:]
    /// The dock that places the bar and slides it in and out.
    weak var dock: SubBarDock?
    private var items: [Item] = []
    private var axisConstraints: (horizontal: [NSLayoutConstraint], vertical: [NSLayoutConstraint]) = ([], [])

    /// Horizontal under the toolbar or at the bottom, vertical (45 pt wide) on the sides: titles
    /// give way to their icons and value pills to compact ones.
    var dockAxis: NSLayoutConstraint.Axis = .horizontal {
        didSet {
            guard dockAxis != oldValue else { return }
            let vertical = dockAxis == .vertical
            NSLayoutConstraint.deactivate(vertical ? axisConstraints.horizontal : axisConstraints.vertical)
            NSLayoutConstraint.activate(vertical ? axisConstraints.vertical : axisConstraints.horizontal)
            stack.axis = dockAxis
            accessibilityValue = vertical ? "vertical" : nil
            setItems(items)
        }
    }

    private var isVertical: Bool { dockAxis == .vertical }

    override var isHidden: Bool {
        get { super.isHidden }
        set {
            guard newValue != super.isHidden else { return }
            // Slides behind the toolbar as it goes, drops out from it as it comes.
            if newValue { dock?.slideOut(self) }
            super.isHidden = newValue
            if !newValue { dock?.slideIn(self) }
        }
    }

    init(id: String) {
        super.init(frame: .zero)
        accessibilityIdentifier = id
        // The same #2A2D2E as the floating bars.
        backgroundColor = ObjectBar.background
        layer.cornerRadius = ToolOptionsBar.cornerRadius
        layer.cornerCurve = .continuous
        layer.borderColor = UIColor(white: 1, alpha: 0.08).cgColor
        layer.borderWidth = 1
        overrideUserInterfaceStyle = .dark
        stack.alignment = .center
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        axisConstraints = (
            horizontal: [stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                         stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                         stack.topAnchor.constraint(equalTo: topAnchor),
                         stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                         heightAnchor.constraint(equalToConstant: 45)],
            vertical: [stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                       stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                       stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                       stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
                       widthAnchor.constraint(equalToConstant: 45)])
        NSLayoutConstraint.activate(axisConstraints.horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setItems(_ items: [Item]) {
        self.items = items
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views = [:]
        let vertical = isVertical
        for item in items {
            let v: UIView
            var key: String?
            switch item {
            case .divider:
                // One device pixel of #515356, 28 pt long (a 1 pt line of 61,64,65 carries the same light).
                // Nib's was 1 pt of white at 18 %.
                let d = UIView()
                d.backgroundColor = EditorPalette.toolRowHairline
                d.translatesAutoresizingMaskIntoConstraints = false
                DisplayPixel.sizeLine(d, length: 28, flat: vertical)
                v = d
            case let .tile(id, symbol, label, selected, action):
                let b = Self.tile(symbol: symbol, label: label, id: id, selected: selected)
                b.addAction(UIAction { [weak b] _ in if let b { action(b) } }, for: .primaryActionTriggered)
                v = b; key = id
            case let .menuTile(id, symbol, label, menu):
                let b = Self.tile(symbol: symbol, label: label, id: id, selected: false)
                b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { done in done(menu()) }])
                b.showsMenuAsPrimaryAction = true
                v = b; key = id
            case let .value(id, title, label, width, font, action):
                let b = UIButton(type: .system)
                var c = UIButton.Configuration.filled()
                c.baseBackgroundColor = .black
                c.baseForegroundColor = .white
                c.background.cornerRadius = 9
                // On a vertical bar the pill is 37 pt square: a number stays, a font family
                // shows "Aa" in that family; no chevron.
                let compact = vertical && title.count > 3 ? "Aa" : title
                var t = AttributedString(vertical ? compact : title)
                // The values are 13 pt (digits 9 pt tall), the chevron 9 pt.
                t.font = font ?? .systemFont(ofSize: 13, weight: .semibold)
                c.attributedTitle = t
                if !vertical {
                    c.image = NibIcon.native("chevron.down", configuration: UIImage.SymbolConfiguration(pointSize: 9))
                    c.imagePlacement = .trailing
                    c.imagePadding = 4
                }
                c.titleLineBreakMode = .byClipping
                c.contentInsets = vertical ? .zero : NSDirectionalEdgeInsets(top: 0, leading: 9, bottom: 0, trailing: 8)
                b.configuration = c
                b.titleLabel?.numberOfLines = 1
                b.accessibilityLabel = label
                b.accessibilityValue = title
                PointerChrome.install(on: b, shape: .bounds(corner: 9), deepen: true)
                b.accessibilityIdentifier = id
                b.toolTip = label
                b.translatesAutoresizingMaskIntoConstraints = false
                // One line always (`22` in 61 pt, `Modern` in 98 pt); a longer family name widens it.
                // The black value pills are 34 pt tall (size 49.5 wide, family 86).
                NSLayoutConstraint.activate(vertical
                    ? [b.widthAnchor.constraint(equalToConstant: 37), b.heightAnchor.constraint(equalToConstant: 34)]
                    : [b.widthAnchor.constraint(greaterThanOrEqualToConstant: width),
                       b.heightAnchor.constraint(equalToConstant: 34)])
                b.addAction(UIAction { [weak b] _ in if let b { action(b) } }, for: .primaryActionTriggered)
                v = b; key = id
            case let .color(id, label, color, action):
                let b = UIButton(type: .system)
                var c = UIButton.Configuration.plain()
                c.image = ObjectBar.colorDot(color)
                c.contentInsets = .zero
                b.configuration = c
                b.accessibilityLabel = label
                b.accessibilityIdentifier = id
                b.toolTip = label
                b.translatesAutoresizingMaskIntoConstraints = false
                // The well is centred 21 pt from the bar's edge and the next item starts 27 pt after its
                // centre; a 45 pt slot put it at 25.5 and 29.5 (the bars 9 and
                // 3 pt wider). 36 wide with 9 after (`setCustomSpacing` below) gives 22 and 27.
                NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: vertical ? 40 : 36),
                                             b.heightAnchor.constraint(equalToConstant: vertical ? 40 : 45)])
                // Hover: the 37 pt square of the swatches beside it, not the full 45 pt bar height.
                PointerChrome.install(on: b, shape: .centered(width: vertical ? 37 : 36, height: 37, corner: 9))
                b.addAction(UIAction { [weak b] _ in if let b { action(b) } }, for: .primaryActionTriggered)
                v = b; key = id
                if !vertical { stack.addArrangedSubview(v); stack.setCustomSpacing(9, after: v); views[id] = v; continue }
            case let .swatch(id, label, color, selected, action):
                let b = UIButton(type: .system)
                var c = UIButton.Configuration.plain()
                c.image = ObjectsController.square(color)
                c.contentInsets = .zero
                if selected {
                    c.background.backgroundColor = UIColor(white: 1, alpha: 0.18)
                    c.background.cornerRadius = 9
                }
                b.configuration = c
                b.accessibilityLabel = label
                b.accessibilityIdentifier = id
                b.accessibilityValue = selected ? "1" : "0"
                if selected { b.accessibilityTraits.insert(.selected) }
                b.toolTip = label
                b.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 37),
                                             b.heightAnchor.constraint(equalToConstant: 37)])
                PointerChrome.install(on: b, corner: 9)
                b.addAction(UIAction { [weak b] _ in if let b { action(b) } }, for: .primaryActionTriggered)
                v = b; key = id
            case let .labeled(id, symbol, title, selected, action):
                let b = UIButton(type: .system)
                var c = UIButton.Configuration.plain()
                // A 13 pt label beside the pin. The capsule is 121 x 36 (corner 12.75), its pin 21 x 20.5
                // from 7.5 pt in, the label 77.5 wide from 34.5 pt in and 9 pt before the end; Nib's was
                // 124 x 37 (corner 10), pin 9 x 15, label 74.5 from 36 in, 13.5 before the end.
                c.image = ObjectBar.icon(symbol, pointSize: vertical ? 15 : 20, selected: selected)
                if vertical {
                    // The icon alone on a vertical bar; the title stays its spoken label.
                    b.accessibilityLabel = title
                } else {
                    var t = AttributedString(title)
                    t.font = .systemFont(ofSize: 13.5)
                    c.attributedTitle = t
                    c.imagePadding = 3
                }
                // Pinned was blue text on a blue-grey fill. On, the
                // capsule takes the toolbar's selected look (light fill, dark glyph and label).
                c.baseForegroundColor = selected ? EditorPalette.selectedToolIcon : .white
                c.background.backgroundColor = selected ? EditorPalette.selectedTool : UIColor(white: 1, alpha: 0.08)
                c.background.cornerRadius = vertical ? 10 : 12.5
                c.contentInsets = vertical ? .zero : NSDirectionalEdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 9)
                b.configuration = c
                b.accessibilityIdentifier = id
                b.accessibilityValue = selected ? "1" : "0"
                b.translatesAutoresizingMaskIntoConstraints = false
                b.heightAnchor.constraint(equalToConstant: vertical ? 37 : 36).isActive = true
                if vertical { b.widthAnchor.constraint(equalToConstant: 37).isActive = true }
                PointerChrome.install(on: b, shape: .bounds(corner: vertical ? 10 : 12.5), deepen: true)
                b.addAction(UIAction { [weak b] _ in if let b { action(b) } }, for: .primaryActionTriggered)
                v = b; key = id
            }
            if let key { views[key] = v }
            stack.addArrangedSubview(v)
        }
    }

    /// At 18 pt the Text tool sub-bar's glyphs drew 1 to 10 pt too small (alignment 17.5 x 13.5 for
    /// 19.5 x 14, line height 17.5 for 20.5 x 18, box style 17.5 for 28 x 28, save as default 17.5 for
    /// 22.5 x 22). By item id, so the Shapes and Sticky Note bars keep 18. Text Style stays at 18: its
    /// "BI" drawing (24 x 14 against 18.5 x 15.5) fits no single size.
    static let tileGlyphSizes: [String: CGFloat] = [
        "textTool.align": 20, "textTool.lineHeight": 19.5, "textTool.boxStyle": 28.5, "textTool.saveDefault": 23,
    ]

    static func tile(symbol: String, label: String, id: String, selected: Bool) -> UIButton {
        let b = UIButton(type: .system)
        var c = UIButton.Configuration.plain()
        // The chosen shape is marked with a faint
        // tile only; the shape keeps its outline (the solid shape read as a white block).
        let keepsLine = symbol.hasPrefix("shape")
        c.image = ObjectBar.icon(symbol, pointSize: tileGlyphSizes[id] ?? 18, selected: selected && !keepsLine)
        c.baseForegroundColor = .white
        c.contentInsets = .zero
        if selected {
            // (70, 74, 75) on the bar's (42, 45, 46): white at 13%.
            c.background.backgroundColor = UIColor(white: 1, alpha: 0.13)
            // The chip is 36 x 36, corner 13.5, inside a 37 pt tile (the items' pitch is 44); 13 with a
            // 0.5 inset draws the same. 9 drew 8.
            c.background.cornerRadius = 13
            c.background.backgroundInsets = NSDirectionalEdgeInsets(top: 0.5, leading: 0.5, bottom: 0.5, trailing: 0.5)
        }
        b.configuration = c
        b.accessibilityLabel = label
        b.accessibilityIdentifier = id
        b.accessibilityValue = selected ? "1" : "0"
        b.toolTip = label
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 37),
                                     b.heightAnchor.constraint(equalToConstant: 37)])
        PointerChrome.install(on: b, corner: 13)
        return b
    }
}
