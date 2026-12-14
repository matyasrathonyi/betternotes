import UIKit
import NibShapes
import NibInk
import NibStroke

/// One tip for the whole app: a one-line hint, a coach (title and body) or an
/// illustrated tip (a Line and wash drawing on paper in a nested panel, title, body).
struct NibTip: Equatable {
    /// The card's accessibility identifier (Got it is always `tip.gotIt`), and the id field events use.
    var id: String
    /// Nil: a one-line hint.
    var title: String?
    var text: String
    /// A Line and wash drawing (`<name>.nibink` in the bundle). Needs a title.
    var drawing: String?

    init(id: String, title: String? = nil, text: String, drawing: String? = nil) {
        self.id = id
        self.title = title
        self.text = text
        self.drawing = drawing
    }
}

/// What a tip hangs from.
enum NibTipAnchor {
    case view(UIView)
    case barItem(UIBarButtonItem)
    /// Looked up again on every layout (bars that rebuild their buttons).
    case find(() -> UIView?)
    /// No control: hangs from the bottom of the bars at the top centre.
    case none
}

/// Why a tip went away.
enum NibTipDismissal: String {
    case gotIt, tapOutside, controlUsed, penDown
    /// Another tip took its place.
    case replaced
    /// The app took it away (the tool changed, the screen closed).
    case withdrawn
}

enum NibTipEvent: Equatable {
    case shown(id: String)
    case dismissed(id: String, reason: NibTipDismissal)
}

/// The tip on screen: a clear view over the whole host that only takes touches on its card, so everything else keeps
/// working under it. One tip per host. The card hangs from its control with an arrow (`TipPlacement`, NibKit, tested
/// there), stays on screen in every size and text size, and follows light and dark.
@MainActor
final class NibTipView: UIView, UIGestureRecognizerDelegate {
    // MARK: Public API

    let tip: NibTip

    /// Every show and dismissal in the app (field events).
    static var observer: ((NibTipEvent) -> Void)?

    /// Shows `tip` in `host`, hanging from `anchor`. `barsBottom` is the bottom of the bars in host coordinates (a
    /// tip with no anchor hangs from it; default: the top of the safe area). The card keeps clear of `avoiding`
    /// (host coordinates): it waits, hidden, while it has no room clear of them. `above`: over the control first.
    /// A tip already up in `host` goes away first (`.replaced`).
    @discardableResult
    static func show(_ tip: NibTip, anchor: NibTipAnchor, in host: UIView, above: Bool = false,
                     barsBottom: (() -> CGFloat)? = nil, avoiding: (() -> [CGRect])? = nil,
                     onEvent: ((NibTipEvent) -> Void)? = nil) -> NibTipView {
        current(in: host)?.dismiss(.replaced, animated: false)
        let view = NibTipView(tip: tip, anchor: anchor, above: above, barsBottom: barsBottom, avoiding: avoiding,
                              onEvent: onEvent)
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
        view.present()
        return view
    }

    static func current(in host: UIView) -> NibTipView? {
        host.subviews.last { ($0 as? NibTipView)?.isDismissing == false } as? NibTipView
    }

    /// The pen went down on the page: the tip goes away (it counts as seen).
    static func penDown(in host: UIView) { current(in: host)?.dismiss(.penDown) }

    /// The control the tip explains was used some other way than a tap on its anchor.
    static func controlUsed(_ id: String, in host: UIView) {
        guard let up = current(in: host), up.tip.id == id else { return }
        up.dismiss(.controlUsed)
    }

    static func dismiss(in host: UIView, reason: NibTipDismissal = .withdrawn) { current(in: host)?.dismiss(reason) }

    func dismiss(_ reason: NibTipDismissal) { dismiss(reason, animated: true) }

    /// Places the card again (the anchor moved without the host laying out).
    func reposition() {
        setNeedsLayout()
        layoutIfNeeded()
    }

    // MARK: Tool popovers

    // Kept from the old hint: no tip shows together with a tool popover. While one is
    // up the cards hide; they come back when it goes.
    private static var popoversUp = 0
    private static let live = NSHashTable<NibTipView>.weakObjects()

    /// A tool popover appeared (`PopoverPage`): tips hide until every popover is gone.
    static func popoverShown() {
        popoversUp += 1
        live.allObjects.forEach { $0.updateHidden() }
    }

    static func popoverHidden() {
        popoversUp = max(0, popoversUp - 1)
        live.allObjects.forEach { $0.updateHidden() }
    }

    // MARK: Look A

    enum Look {
        static let radius: CGFloat = 24
        static let padding: CGFloat = 12
        static let panelHeight: CGFloat = 140
        static let coachWidth: CGFloat = 320
        static let hintMaxWidth: CGFloat = 480
        static let fill = UIColor { $0.userInterfaceStyle == .dark ? hex(0x241A35) : hex(0xF4EFFE) }
        static let hairline = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 166 / 255, green: 122 / 255, blue: 1, alpha: 0.42)
            : UIColor(red: 142 / 255, green: 81 / 255, blue: 242 / 255, alpha: 0.30) }
        static let text = UIColor { $0.userInterfaceStyle == .dark ? hex(0xF3EEFF) : hex(0x1B1626) }
        static let secondaryText = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 232 / 255, green: 222 / 255, blue: 1, alpha: 0.72)
            : UIColor(red: 40 / 255, green: 28 / 255, blue: 64 / 255, alpha: 0.70) }
        /// The drawing's paper.
        static let paper = UIColor { $0.userInterfaceStyle == .dark ? .black : .white }
        /// Got it: Nib's purple at text contrast on the lilac card (#7A3FE0 is 5.5:1 on #F4EFFE; #A67AFF 5.6:1 on
        /// #241A35).
        static let action = NibPalette.accentTextOnGrey

        static func hex(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                    blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }

        /// 15 pt that grows with the text size, capped so the largest card still fits a phone-size window.
        static func font(_ weight: UIFont.Weight) -> UIFont {
            UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: weight),
                                                                 maximumPointSize: 26)
        }
    }

    /// Drawings L5 has not delivered yet show this still.
    static let placeholderDrawing = "study-board-tip"

    // MARK: Views

    private let anchor: NibTipAnchor
    private let above: Bool
    private var noRoom = false
    private let barsBottom: (() -> CGFloat)?
    private let avoiding: (() -> [CGRect])?
    private let onEvent: ((NibTipEvent) -> Void)?
    private let card = UIView()
    private let shape = CAShapeLayer()
    private let content = UIStackView()
    private let gotIt = UIButton(type: .system)
    private var textLabel: UILabel!
    private var titleLabel: UILabel?
    private var drawingPanel: NibTipDrawingView?
    private var textColumn: UIStackView?
    private var actionRow: UIStackView?
    private(set) var placement: TipPlacement?
    private var anchorMissing = false
    private var isDismissing = false
    private var settleScheduled = false
    private weak var tapWindow: UIWindow?

    private var isHint: Bool { tip.title == nil && tip.drawing == nil }

    private init(tip: NibTip, anchor: NibTipAnchor, above: Bool, barsBottom: (() -> CGFloat)?,
                 avoiding: (() -> [CGRect])?, onEvent: ((NibTipEvent) -> Void)?) {
        self.tip = tip
        self.anchor = anchor
        self.above = above
        self.barsBottom = barsBottom
        self.avoiding = avoiding
        self.onEvent = onEvent
        super.init(frame: .zero)
        backgroundColor = .clear
        build()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (v: NibTipView, _) in
            v.applyFonts()
            v.applyColors()
            v.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        card.accessibilityIdentifier = tip.id
        card.accessibilityLabel = [tip.title, tip.text].compactMap { $0 }.joined(separator: ". ")
        card.layer.addSublayer(shape)
        shape.lineWidth = 1
        shape.shadowOffset = CGSize(width: 0, height: 8)
        shape.shadowRadius = 14
        addSubview(card)

        let text = UILabel()
        text.text = tip.text
        text.numberOfLines = 0
        text.adjustsFontForContentSizeCategory = true
        textLabel = text

        var c = UIButton.Configuration.plain()
        c.title = "Got it"
        c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        c.baseForegroundColor = Look.action
        gotIt.configuration = c
        gotIt.accessibilityIdentifier = "tip.gotIt"
        gotIt.addAction(UIAction { [weak self] _ in self?.dismiss(.gotIt) }, for: .primaryActionTriggered)
        gotIt.setContentHuggingPriority(.required, for: .horizontal)
        gotIt.setContentCompressionResistancePriority(.required, for: .horizontal)
        gotIt.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true

        content.axis = .vertical
        content.alignment = .fill
        content.isLayoutMarginsRelativeArrangement = true
        card.addSubview(content)

        if let drawing = tip.drawing {
            let panel = NibTipDrawingView(asset: drawing)
            panel.heightAnchor.constraint(equalToConstant: Look.panelHeight).isActive = true
            content.addArrangedSubview(panel)
            content.setCustomSpacing(12, after: panel)
            drawingPanel = panel
        }
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 4
        if let title = tip.title {
            let t = UILabel()
            t.text = title
            t.numberOfLines = 0
            t.adjustsFontForContentSizeCategory = true
            column.addArrangedSubview(t)
            titleLabel = t
        }
        column.addArrangedSubview(text)
        textColumn = column
        let row = UIStackView()
        row.alignment = .center
        row.spacing = 14
        actionRow = row
        if isHint {
            row.addArrangedSubview(column)
            row.addArrangedSubview(gotIt)
            content.addArrangedSubview(row)
        } else {
            column.isLayoutMarginsRelativeArrangement = true
            column.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: tip.drawing == nil ? 0 : 6,
                                                                      bottom: 0, trailing: tip.drawing == nil ? 0 : 6)
            content.addArrangedSubview(column)
            let spacer = UIView()
            row.addArrangedSubview(spacer)
            row.addArrangedSubview(gotIt)
            content.addArrangedSubview(row)
            content.setCustomSpacing(6, after: column)
        }
        applyFonts()
        applyColors()
    }

    private func applyFonts() {
        titleLabel?.font = Look.font(.semibold)
        textLabel.font = Look.font(.regular)
        let font = Look.font(.semibold)
        gotIt.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a
            a.font = font
            return a
        }
    }

    private func applyColors() {
        let t = traitCollection
        shape.fillColor = Look.fill.resolvedColor(with: t).cgColor
        shape.strokeColor = Look.hairline.resolvedColor(with: t).cgColor
        let dark = t.userInterfaceStyle == .dark
        shape.shadowColor = (dark ? UIColor.black : UIColor(red: 40 / 255, green: 10 / 255, blue: 90 / 255, alpha: 1)).cgColor
        shape.shadowOpacity = dark ? 0.55 : 0.18
        titleLabel?.textColor = Look.text
        textLabel.textColor = isHint || tip.title == nil ? Look.text : Look.secondaryText
    }

    // MARK: Layout

    /// The visible area in this view: the host less the window's safe area (status bar, home indicator).
    private var visibleArea: CGRect {
        guard let window else { return bounds }
        let safe = window.bounds.inset(by: window.safeAreaInsets)
        let r = convert(safe, from: window).intersection(bounds)
        return r.isNull ? bounds : r
    }

    private func anchorRect() -> CGRect?? {
        let v: UIView?
        switch anchor {
        case .none: return .some(nil)
        case .view(let view): v = view
        case .find(let find): v = find()
        case .barItem(let item):
            v = item.customView
        }
        guard let v, v.window != nil, v.window === window, !v.isHidden, v.alpha > 0.01 else { return nil }
        return .some(v.convert(v.bounds, to: self))
    }

    /// The part of `rect` (this view's coordinates) not clipped away by the anchor's clipping ancestors (a scrolled
    /// or squeezed bar), or nil when none of it shows.
    private func visiblePart(of rect: CGRect) -> CGRect? {
        var r = rect
        var v: UIView? = {
            switch anchor {
            case .view(let view): return view.superview
            case .find(let find): return find()?.superview
            case .barItem(let item): return item.customView?.superview
            case .none: return nil
            }
        }()
        while let s = v, s !== self.superview {
            if s.clipsToBounds { r = r.intersection(s.convert(s.bounds, to: self)) }
            v = s.superview
        }
        r = r.intersection(visibleArea)
        return r.isNull || r.width < 8 || r.height < 8 ? nil : r
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
        // Bars lay out after the host on a rotation or resize: once more on the next turn, with their final frames.
        if !settleScheduled {
            settleScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.settleScheduled = false
                self.place()
            }
        }
    }

    /// While the tip is up: its control can move or come back without the host laying out (a bar fading to its new
    /// buttons, a sub-bar sliding in). Four times a second the anchor is looked up; the card moves only on a change.
    private var watch: Timer?
    private var lastAnchor: CGRect??
    private var lastArea: CGRect?

    private func startWatching() {
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                EnergyRegistry.fired("tipAnchor")
                guard let self, !self.isDismissing, self.window != nil else { return }
                let a = self.anchorRect()
                if a != self.lastAnchor || self.visibleArea != self.lastArea || self.card.isHidden { self.place() }
            }
        }
    }

    private func place() {
        guard !isDismissing else { return }
        let area = visibleArea
        lastAnchor = anchorRect()
        lastArea = area
        guard let a = lastAnchor else {
            // The control is not on screen (a bar rebuilding, a panel over it): the card waits.
            anchorMissing = true
            updateHidden()
            return
        }
        anchorMissing = false
        let m = TipPlacement.Metrics.nib
        let metrics = layoutMetrics()
        let width = TipPlacement.cardWidth(preferred: metrics.width, in: area, metrics: m)
        content.directionalLayoutMargins = metrics.padding
        layoutRow(width: width)
        let fit = content.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                  withHorizontalFittingPriority: .required,
                                                  verticalFittingPriority: .fittingSizeLevel)
        let size = CGSize(width: width, height: ceil(fit.height))
        let bars = barsBottom?() ?? area.minY
        var m2 = m
        m2.cornerRadius = cornerRadius(for: size)
        let avoid = avoiding?() ?? []
        // A control clipped off screen (a narrow window squeezes the bar): no arrow to nothing; the card hangs under
        // the control's row instead.
        let shown = a.flatMap { visiblePart(of: $0) }
        let p = TipPlacement.place(size: size, anchor: shown, in: area,
                                   barsBottom: a != nil && shown == nil ? a!.maxY : bars, avoiding: avoid,
                                   preferAbove: above, metrics: m2)
        placement = p
        noRoom = avoid.contains { $0.intersects(p.frame(arrowLength: m.arrowLength)) }
        // Bounds and centre, not the frame: the card may be mid scale-in (a transform).
        card.bounds = CGRect(origin: .zero, size: p.card.size)
        card.center = CGPoint(x: p.card.midX, y: p.card.midY)
        content.frame = card.bounds
        let path = Self.outline(card: CGRect(origin: .zero, size: p.card.size), radius: m2.cornerRadius,
                                edge: p.arrowEdge, offset: p.arrowOffset, length: m.arrowLength, width: m.arrowWidth)
        shape.path = path.cgPath
        shape.shadowPath = path.cgPath
        updateHidden()
    }

    /// The card's preferred width and padding for its kind and the text size.
    private func layoutMetrics() -> (width: CGFloat, padding: NSDirectionalEdgeInsets) {
        let scale = Look.font(.regular).pointSize / 15
        if isHint {
            let text = (tip.text as NSString).size(withAttributes: [.font: Look.font(.regular)]).width
            let button = gotIt.intrinsicContentSize.width
            let one = ceil(text) + 14 + button + 16 + 10 + 2
            return (min(one, Look.hintMaxWidth * max(1, min(scale, 1.4))),
                    NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 10))
        }
        let width = Look.coachWidth * max(1, min(scale, 1.5))
        if tip.drawing != nil {
            return (width, NSDirectionalEdgeInsets(top: Look.padding, leading: Look.padding, bottom: 8, trailing: Look.padding))
        }
        return (width, NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 8, trailing: 10))
    }

    /// A hint keeps text and Got it on one row while the text fits beside the button; otherwise Got it goes under the
    /// text on the trailing side, like a coach.
    private func layoutRow(width: CGFloat) {
        guard isHint, let row = actionRow, let column = textColumn else { return }
        let text = (tip.text as NSString).size(withAttributes: [.font: Look.font(.regular)]).width
        let room = width - 16 - 10 - 14 - gotIt.intrinsicContentSize.width
        // One row while the text column keeps a useful width (it wraps there); a narrow card or a large text size stacks.
        let oneRow = room >= min(180, text)
        let isOneRow = row.arrangedSubviews.first === column
        guard oneRow != isOneRow else { return }
        if oneRow {
            content.arrangedSubviews.forEach { content.removeArrangedSubview($0); $0.removeFromSuperview() }
            row.arrangedSubviews.forEach { row.removeArrangedSubview($0); $0.removeFromSuperview() }
            row.addArrangedSubview(column)
            row.addArrangedSubview(gotIt)
            content.addArrangedSubview(row)
        } else {
            content.arrangedSubviews.forEach { content.removeArrangedSubview($0); $0.removeFromSuperview() }
            row.arrangedSubviews.forEach { row.removeArrangedSubview($0); $0.removeFromSuperview() }
            row.addArrangedSubview(UIView())
            row.addArrangedSubview(gotIt)
            content.addArrangedSubview(column)
            content.addArrangedSubview(row)
            content.setCustomSpacing(4, after: column)
        }
    }

    /// 24 pt like Nib's popovers; a one-line hint shorter than 48 pt is a capsule.
    private func cornerRadius(for size: CGSize) -> CGFloat { min(Look.radius, size.height / 2) }

    /// The card's outline with its arrow (look A: a soft rounded arrow, feet blending into the edge).
    static func outline(card r: CGRect, radius: CGFloat, edge: TipPlacement.Edge, offset: CGFloat, length: CGFloat,
                        width: CGFloat) -> UIBezierPath {
        let p = UIBezierPath()
        let half = width / 2
        // Walks the card clockwise (y down); on the arrow's edge the arrow is inserted at its centre.
        func arrow(at c: CGPoint, along d: CGPoint, out n: CGPoint) {
            let b1 = CGPoint(x: c.x - d.x * half, y: c.y - d.y * half)
            let tip = CGPoint(x: c.x + n.x * length, y: c.y + n.y * length)
            let b2 = CGPoint(x: c.x + d.x * half, y: c.y + d.y * half)
            p.addLine(to: b1)
            p.addCurve(to: tip, controlPoint1: CGPoint(x: b1.x + d.x * width * 0.3, y: b1.y + d.y * width * 0.3),
                       controlPoint2: CGPoint(x: tip.x - d.x * width * 0.17, y: tip.y - d.y * width * 0.17))
            p.addCurve(to: b2, controlPoint1: CGPoint(x: tip.x + d.x * width * 0.17, y: tip.y + d.y * width * 0.17),
                       controlPoint2: CGPoint(x: b2.x - d.x * width * 0.3, y: b2.y - d.y * width * 0.3))
        }
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        if edge == .top { arrow(at: CGPoint(x: r.minX + offset, y: r.minY), along: CGPoint(x: 1, y: 0), out: CGPoint(x: 0, y: -1)) }
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addArc(withCenter: CGPoint(x: r.maxX - radius, y: r.minY + radius), radius: radius,
                 startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        if edge == .right { arrow(at: CGPoint(x: r.maxX, y: r.minY + offset), along: CGPoint(x: 0, y: 1), out: CGPoint(x: 1, y: 0)) }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addArc(withCenter: CGPoint(x: r.maxX - radius, y: r.maxY - radius), radius: radius,
                 startAngle: 0, endAngle: .pi / 2, clockwise: true)
        if edge == .bottom { arrow(at: CGPoint(x: r.minX + offset, y: r.maxY), along: CGPoint(x: -1, y: 0), out: CGPoint(x: 0, y: 1)) }
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addArc(withCenter: CGPoint(x: r.minX + radius, y: r.maxY - radius), radius: radius,
                 startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        if edge == .left { arrow(at: CGPoint(x: r.minX, y: r.minY + offset), along: CGPoint(x: 0, y: -1), out: CGPoint(x: -1, y: 0)) }
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(withCenter: CGPoint(x: r.minX + radius, y: r.minY + radius), radius: radius,
                 startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        p.close()
        return p
    }

    private func updateHidden() {
        card.isHidden = anchorMissing || noRoom || Self.popoversUp > 0
    }

    // MARK: Touches

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        !card.isHidden && !isDismissing && (placement?.card.contains(point) ?? false)
    }

    /// A tap anywhere outside the card puts the tip away and still reaches what is under it.
    private lazy var outsideTap: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        g.cancelsTouchesInView = false
        g.delaysTouchesEnded = false
        g.delegate = self
        return g
    }()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        tapWindow?.removeGestureRecognizer(outsideTap)
        if let token = windowStyleToken { tapWindow?.unregisterForTraitChanges(token) }
        windowStyleToken = nil
        tapWindow = window
        window?.addGestureRecognizer(outsideTap)
        if window == nil {
            watch?.invalidate()
            watch = nil
        }
        // The window's appearance, live: hosts may hold their own view dark for older views (the editor does), and a
        // tip must still follow light and dark.
        followWindowStyle()
        windowStyleToken = window?.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: UIWindow, _) in
            self?.followWindowStyle()
        }
    }

    private var windowStyleToken: (any UITraitChangeRegistration)?

    private func followWindowStyle() {
        guard let window else { return }
        overrideUserInterfaceStyle = window.traitCollection.userInterfaceStyle
        applyColors()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !card.isHidden && !card.bounds.contains(touch.location(in: card))
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard !isDismissing else { return }
        let onAnchor: Bool
        if case .some(.some(let a)) = anchorRect() { onAnchor = a.insetBy(dx: -4, dy: -4).contains(g.location(in: self)) } else { onAnchor = false }
        dismiss(onAnchor ? .controlUsed : .tapOutside)
    }

    // MARK: Showing and going

    private func present() {
        Self.live.add(self)
        startWatching()
        layoutIfNeeded()
        let reduce = InkAnimationView.reduceMotion
        card.alpha = 0
        if !reduce, let p = placement, let tip = p.arrowTip(length: TipPlacement.Metrics.nib.arrowLength) {
            let origin = CGPoint(x: tip.x - p.card.minX, y: tip.y - p.card.minY)
            card.transform = Self.scale(0.94, about: origin, in: p.card.size)
        }
        NibMotion.animate(NibMotion.panel) {
            self.card.alpha = 1
            self.card.transform = .identity
        }
        UIAccessibility.post(notification: .announcement, argument: card.accessibilityLabel)
        emit(.shown(id: tip.id))
    }

    private static func scale(_ k: CGFloat, about point: CGPoint, in size: CGSize) -> CGAffineTransform {
        let dx = point.x - size.width / 2, dy = point.y - size.height / 2
        return CGAffineTransform(translationX: dx, y: dy).scaledBy(x: k, y: k).translatedBy(x: -dx, y: -dy)
    }

    private func dismiss(_ reason: NibTipDismissal, animated: Bool) {
        guard !isDismissing else { return }
        isDismissing = true
        watch?.invalidate()
        watch = nil
        tapWindow?.removeGestureRecognizer(outsideTap)
        Self.live.remove(self)
        emit(.dismissed(id: tip.id, reason: reason))
        guard animated, superview != nil, !card.isHidden else { return removeFromSuperview() }
        // On its way out it takes no taps (animations take touches, `NibMotion.interruptible`).
        isUserInteractionEnabled = false
        NibMotion.animate(NibMotion.panel, animations: { self.card.alpha = 0 }) { _ in self.removeFromSuperview() }
    }

    private func emit(_ event: NibTipEvent) {
        onEvent?(event)
        Self.observer?(event)
    }
}

/// The illustrated tip's panel: the drawing on paper, drawn in once when the tip appears, then still. Reduce Motion:
/// shown finished at once.
@MainActor
final class NibTipDrawingView: UIView {
    let asset: String
    private let still: InkStillView
    private var animation: InkAnimationView?

    init(asset requested: String) {
        asset = InkStillCache.drawing(requested) != nil ? requested : NibTipView.placeholderDrawing
        still = InkStillView(asset: asset, inset: 8, accessibilityLabel: "")
        super.init(frame: .zero)
        layer.cornerRadius = NibTipView.Look.radius - NibTipView.Look.padding
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundColor = NibTipView.Look.paper
        isAccessibilityElement = false
        accessibilityIdentifier = "tip.drawing"
        still.frame = bounds
        still.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(still)
        if InkAnimationView.reduceMotion {
            // Reduce Motion: the still is drawn on the main thread at the first layout, so it is in the card's first
            // frame (the shared still view renders off the main thread and would arrive a moment later).
            still.isHidden = true
            stillNow.actions = InkSurfaceView.noActions
            stillNow.contentsGravity = .resize
            layer.addSublayer(stillNow)
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: NibTipDrawingView, _) in
                v.stillNowKey = nil
                v.setNeedsLayout()
            }
        } else {
            let a = InkAnimationView(asset: asset, palette: .lineWash(asset), speed: 1.4, accessibilityLabel: "")
            a.isAccessibilityElement = false
            a.onFinished = { [weak self] in self?.finished() }
            still.isHidden = true
            addSubview(a)
            animation = a
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Reduce Motion's still, drawn here at once (`renderStillNow`).
    private let stillNow = CALayer()
    private var stillNowKey: String?

    override func layoutSubviews() {
        super.layoutSubviews()
        // Laid out here, not by autoresizing from the zero frame the panel has at init: from that the draw-in view kept
        // no size, drew nothing, and the still only showed once the invisible run ended (seconds later).
        // The draw-in view keeps its own 16 pt inset (InkAnimationView, panels under 400 pt): framed 8 pt outside the
        // panel, its drawing sits where the still's does (8 pt inset), so the hand-over to the still does not move.
        animation?.frame = bounds.insetBy(dx: -8, dy: -8)
        if InkAnimationView.reduceMotion, still.isHidden, animation == nil { renderStillNow() }
    }

    /// The drawing fitted in the panel (8 pt inset, whole-pixel origin, as `InkStillView` places it), rendered now.
    private func renderStillNow() {
        guard let d = InkStillCache.drawing(asset) else { return }
        let room = bounds.insetBy(dx: 8, dy: 8)
        guard room.width > 0, room.height > 0, d.size.width > 0, d.size.height > 0 else { return }
        let k = min(room.width / d.size.width, room.height / d.size.height)
        let fitted = CGSize(width: d.size.width * k, height: d.size.height * k)
        let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
        let origin = CGPoint(x: ((room.midX - fitted.width / 2) * scale).rounded() / scale,
                             y: ((room.midY - fitted.height / 2) * scale).rounded() / scale)
        stillNow.frame = CGRect(origin: origin, size: fitted)
        let dark = traitCollection.userInterfaceStyle == .dark
        let key = "\(Int((fitted.width * scale).rounded()))x\(Int((fitted.height * scale).rounded()))\(dark ? "d" : "l")"
        guard key != stillNowKey else { return }
        stillNowKey = key
        let inks = dark ? d.dark : d.light
        var strokes = d.strokes
        for i in strokes.indices where d.slots[i] < inks.count { strokes[i].color = inks[d.slots[i]] }
        stillNow.contents = LineWashRender.image(of: strokes, rect: CGRect(origin: .zero, size: d.size),
                                                 scale: fitted.width * scale / d.size.width)
        #if DEBUG
        // UI tests: the still was drawn in this layout pass (before the card's first frame).
        var tipView: UIView? = superview
        while let up = tipView, !(up is NibTipView) { tipView = up.superview }
        tipView?.tipFind("tip.gotIt")?.accessibilityValue = stillNow.contents == nil ? "still missing" : "still drawn"
        #endif
    }

    #if DEBUG
    /// DEBUG timing (UI tests read `tip.drawing`'s value): when the panel entered the window, the main thread's first
    /// frame after that and its longest frame gap in the first second, and the draw-in's own meter when it ends.
    private var timing: (start: CFTimeInterval, first: CFTimeInterval?, last: CFTimeInterval?, worst: CFTimeInterval)?
    private var timingLink: CADisplayLink?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, timing == nil, !InkAnimationView.reduceMotion else { return }
        timing = (CACurrentMediaTime(), nil, nil, 0)
        let link = CADisplayLink(target: self, selector: #selector(timingFrame(_:)))
        link.add(to: .main, forMode: .common)
        timingLink = link
    }

    @objc private func timingFrame(_ link: CADisplayLink) {
        guard var t = timing else { return }
        let now = CACurrentMediaTime()
        if t.first == nil { t.first = now - t.start }
        if let last = t.last { t.worst = max(t.worst, now - last) } else { t.worst = now - t.start }
        t.last = now
        timing = t
        if now - t.start > 1 {
            link.invalidate()
            timingLink = nil
        }
        updateTimingValue(meter: nil)
    }

    private func updateTimingValue(meter: String?) {
        guard let t = timing else { return }
        var v = String(format: "firstFrame %.0f ms, worstGap %.0f ms", (t.first ?? -1) * 1000, t.worst * 1000)
        if let meter { v += "; " + meter } else if let old = accessibilityValue, let r = old.range(of: "; ") {
            v += String(old[r.lowerBound...])
        }
        // The panel is not an accessibility element: the card's Got it carries the value for UI tests (DEBUG).
        var tipView: UIView? = superview
        while let v = tipView, !(v is NibTipView) { tipView = v.superview }
        tipView?.tipFind("tip.gotIt")?.accessibilityValue = v
    }
    #endif

    /// Drawn in: the still (the same renderer, the same picture) takes over, so nothing moves afterwards.
    private func finished() {
        #if DEBUG
        updateTimingValue(meter: InkAnimationView.lastMeter)
        #endif
        DispatchQueue.main.async { [weak self] in
            guard let self, let a = self.animation else { return }
            self.still.isHidden = false
            a.removeFromSuperview()
            self.animation = nil
        }
    }

    /// True once the drawing is still.
    var isStill: Bool { animation == nil }
}

extension UIView {
    /// The first visible view under this one with accessibility identifier `id` (a tip's control in a bar).
    func nibTipDescendant(_ id: String) -> UIView? {
        var queue: [UIView] = [self]
        while !queue.isEmpty {
            let v = queue.removeFirst()
            if v.accessibilityIdentifier == id, !v.isHidden, v.window != nil { return v }
            if v is NibTipView { continue }
            queue.append(contentsOf: v.subviews.filter { !$0.isHidden })
        }
        return nil
    }
}
