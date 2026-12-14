import UIKit

/// Where the tool sub-bar (the Active Tool
/// Menu) docks. The main toolbar never moves; the sub-bar can sit under it (top), at the bottom, or
/// as a vertical bar on the left or right. Remembered for the whole app.
enum SubBarEdge: String, CaseIterable, Sendable {
    case top, bottom, left, right

    var isVertical: Bool { self == .left || self == .right }

    /// UserDefaults key. DEBUG test launches (`-NibStorageRoot <name>`) keep their own, so one UI
    /// test's drag does not leak into the next; `-NibSubBarDockStart <edge>` starts them docked there
    /// (`keep` keeps the last place, for relaunch tests).
    static let key: String = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-NibStorageRoot"), i + 1 < args.count {
            let key = "nibSubBarDock." + args[i + 1]
            // Absent: the launch starts at home (scripted scenes share one root); `keep`: as left.
            let j = args.firstIndex(of: "-NibSubBarDockStart")
            let start = j.flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            if start != "keep" { UserDefaults.standard.set(start.flatMap(SubBarEdge.init(rawValue:))?.rawValue, forKey: key) }
            return key
        }
        #endif
        return "nibSubBarDock"
    }()
    static let changed = Notification.Name("nib.subBarDockChanged")

    /// The stored edge, nil when the user never moved the bar (it then follows the tool row).
    static var stored: SubBarEdge? {
        get { UserDefaults.standard.string(forKey: key).flatMap(SubBarEdge.init(rawValue:)) }
        set {
            UserDefaults.standard.set(newValue?.rawValue, forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
}

/// A sub-bar the dock places: it lays its controls out along `dockAxis`.
@MainActor
protocol DockableSubBar: UIView {
    var dockAxis: NSLayoutConstraint.Axis { get set }
    /// Set by `SubBarDock.add`; the bar asks it to animate when it shows, hides or changes tool.
    var dock: SubBarDock? { get set }
    /// The length the bar leaves out compared with its longest state; the dock keeps its leading end
    /// where that state puts it (no empty room in the capsule, no control moves).
    var heldRoom: CGFloat { get }
}

extension DockableSubBar {
    var heldRoom: CGFloat { 0 }
}

/// Places every sub-bar of one editor (the tool options capsule and the Text, Shapes and Sticky
/// Note bars) at the current edge, moves them by long press and drag, and runs their slide in and
/// out (the old bar slides behind the toolbar, the new one drops out from under it).
@MainActor
final class SubBarDock: NSObject, UIGestureRecognizerDelegate {
    private weak var host: UIView?
    /// The page area the bars float over (the page stack, the board).
    private weak var area: UIView?
    private var bars: [any DockableSubBar] = []
    private var placed: [ObjectIdentifier: [NSLayoutConstraint]] = [:]
    /// Extra constraints for a bar docked at the top (the undo capsule's clearance).
    var topExtras: (UIView) -> [NSLayoutConstraint] = { _ in [] }
    /// Tool Position Bottom: the tool row's top, which the bar sits above (nil: the screen's bottom).
    var bottomAnchor: () -> NSLayoutYAxisAnchor? = { nil }
    /// The tool row's selected button, shown on the chip while the bar is dragged.
    var chipSource: () -> UIView? = { nil }
    /// The edge changed (the host moves its own floating views: page number, zoom capsule).
    var onEdgeChange: ((SubBarEdge) -> Void)?
    var toolsAtBottom = false {
        didSet { if toolsAtBottom != oldValue { apply() } }
    }
    private(set) var edge: SubBarEdge = .top
    /// The row a bottom-docked bar takes (45 pt tall, on the safe area's bottom), for views that must
    /// stay clear of it (hints, the page number).
    let bottomRow = UILayoutGuide()
    private var rowConstraints: [NSLayoutConstraint] = []

    /// Gaps (points): bar to toolbar, to the bottom, to the side edges; the side bars start below
    /// the undo capsule's and Time Keeper pill's row and end above the page number.
    static let topGap: CGFloat = 8
    /// R9 (1210 x 834 pt window): the bottom bar ends
    /// at y 809 (the safe area's bottom on the iPad Pro 11), the side bars run x 8 to 52.
    static let bottomGap: CGFloat = 0
    static let sideGap: CGFloat = 8
    static let sideTopClear: CGFloat = 64
    static let sideBottomClear: CGFloat = 60

    init(host: UIView, area: UIView) {
        self.host = host
        self.area = area
        super.init()
        host.addLayoutGuide(bottomRow)
        // Another window's editor moved its bar: this one follows.
        NotificationCenter.default.addObserver(self, selector: #selector(edgeChanged), name: SubBarEdge.changed, object: nil)
    }

    @objc private func edgeChanged() { apply() }

    var resolvedEdge: SubBarEdge { SubBarEdge.stored ?? (toolsAtBottom ? .bottom : .top) }

    func add(_ bar: any DockableSubBar) {
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.dock = self
        bars.append(bar)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        press.minimumPressDuration = 0.5
        press.delegate = self
        press.name = "subBarDock"
        bar.addGestureRecognizer(press)
        place(bar)
    }

    /// Puts every bar at the stored edge (after a drag, a Settings change or another window's drag).
    func apply() {
        let new = resolvedEdge
        let changed = new != edge
        edge = new
        bars.forEach(place)
        placeRow()
        if changed { onEdgeChange?(edge) }
        host?.setNeedsLayout()
    }

    private func placeRow() {
        guard let host else { return }
        NSLayoutConstraint.deactivate(rowConstraints)
        let bottom = bottomAnchor() ?? host.safeAreaLayoutGuide.bottomAnchor
        rowConstraints = [
            bottomRow.bottomAnchor.constraint(equalTo: bottom, constant: toolsAtBottom ? -Self.topGap : -Self.bottomGap),
            bottomRow.heightAnchor.constraint(equalToConstant: 45),
            bottomRow.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            bottomRow.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ]
        NSLayoutConstraint.activate(rowConstraints)
    }

    private func place(_ bar: any DockableSubBar) {
        guard let host, let area, bar.superview != nil else { return }
        let id = ObjectIdentifier(bar)
        NSLayoutConstraint.deactivate(placed[id] ?? [])
        let axis: NSLayoutConstraint.Axis = edge.isVertical ? .vertical : .horizontal
        if bar.dockAxis != axis { bar.dockAxis = axis }
        var c: [NSLayoutConstraint] = []
        switch edge {
        case .top, .bottom:
            c += [bar.centerXAnchor.constraint(equalTo: area.centerXAnchor, constant: -bar.heldRoom / 2).withPriority(.defaultHigh),
                  bar.leadingAnchor.constraint(greaterThanOrEqualTo: area.leadingAnchor, constant: 12),
                  bar.trailingAnchor.constraint(lessThanOrEqualTo: area.trailingAnchor, constant: -12)]
            if edge == .top {
                c.append(bar.topAnchor.constraint(equalTo: area.topAnchor, constant: Self.topGap))
                c += topExtras(bar)
            } else {
                c.append(bar.bottomAnchor.constraint(equalTo: bottomRow.bottomAnchor))
            }
        case .left, .right:
            c += [bar.centerYAnchor.constraint(equalTo: area.centerYAnchor, constant: -bar.heldRoom / 2).withPriority(.defaultHigh),
                  bar.topAnchor.constraint(greaterThanOrEqualTo: area.topAnchor, constant: Self.sideTopClear),
                  bar.bottomAnchor.constraint(lessThanOrEqualTo: (bottomAnchor() ?? host.safeAreaLayoutGuide.bottomAnchor),
                                              constant: -Self.sideBottomClear)]
            c.append(edge == .left
                     ? bar.leadingAnchor.constraint(equalTo: area.safeAreaLayoutGuide.leadingAnchor, constant: Self.sideGap)
                     : bar.trailingAnchor.constraint(equalTo: area.safeAreaLayoutGuide.trailingAnchor, constant: -Self.sideGap))
        }
        NSLayoutConstraint.activate(c)
        placed[id] = c
    }

    /// The bar's held room changed (another tool or eraser type): its centre moves by half of it, so the
    /// leading end and every control stay where they were and only the trailing end follows the content.
    func heldRoomChanged(_ bar: any DockableSubBar) {
        guard let centre = placed[ObjectIdentifier(bar)]?.first else { return }
        centre.constant = -bar.heldRoom / 2
    }

    // MARK: Long press and drag (hold about 0.5 s, the bar lifts, then becomes a chip)

    private weak var dragged: UIView?
    private var chip: UIView?
    private var pressStart: CGPoint = .zero

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Colour slots keep their own long press (Remove Colour, reorder) and menu buttons their menu.
        var v: UIView? = touch.view
        while let view = v, view !== g.view {
            if view.interactions.contains(where: { $0 is UIContextMenuInteraction || $0 is UIDragInteraction }) {
                trace(g.view, "skip:\(type(of: view))")
                return false
            }
            v = view.superview
        }
        trace(g.view, "receive:\(touch.view.map { "\(type(of: $0))" } ?? "nil")")
        return true
    }

    /// The bar's scroll view and its buttons must not keep the hold from starting.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        trace(g.view, "with:\(type(of: other))")
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }

    /// DEBUG: the last steps of the drag gesture, readable by UI tests as the bar's label.
    private func trace(_ bar: UIView?, _ step: String) {
        #if DEBUG
        guard let bar else { return }
        let old = (bar.accessibilityLabel ?? "").split(separator: " ").suffix(5).joined(separator: " ")
        bar.accessibilityLabel = old.isEmpty ? step : old + " " + step
        #endif
    }

    @objc private func longPress(_ g: UILongPressGestureRecognizer) {
        guard let host, let bar = g.view else { return }
        let p = g.location(in: host)
        trace(bar, "state:\(g.state.rawValue)")
        switch g.state {
        case .began:
            dragged = bar
            pressStart = p
            UISelectionFeedbackGenerator().selectionChanged()
            // The bar lifts slightly (about 3 % larger).
            NibMotion.animate(NibMotion.panel, options: [.beginFromCurrentState]) {
                bar.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
            }
        case .changed:
            if chip == nil, hypot(p.x - pressStart.x, p.y - pressStart.y) > 8 { collapse(bar, at: p) }
            chip?.center = p
        case .ended:
            if chip == nil {
                NibMotion.animate(NibMotion.control, options: [.beginFromCurrentState]) { bar.transform = .identity }
                dragged = nil
            } else {
                drop(bar, at: p)
            }
        default:
            chip?.removeFromSuperview()
            chip = nil
            bar.alpha = 1
            bar.transform = .identity
            dragged = nil
        }
    }

    /// The bar turns into a 44 pt chip with the selected tool's icon that follows the finger.
    private func collapse(_ bar: UIView, at p: CGPoint) {
        guard let host else { return }
        // R9: the chip is 44 x 44 pt with about 11 pt corners.
        let chip = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        chip.accessibilityIdentifier = "subBar.chip"
        chip.isUserInteractionEnabled = false
        chip.backgroundColor = EditorPalette.selectedTool
        chip.layer.cornerRadius = 11
        chip.layer.cornerCurve = .continuous
        chip.layer.shadowColor = UIColor.black.cgColor
        chip.layer.shadowOpacity = 0.3
        chip.layer.shadowRadius = 8
        chip.layer.shadowOffset = CGSize(width: 0, height: 3)
        if let source = chipSource(), let snap = source.snapshotView(afterScreenUpdates: false) {
            snap.center = CGPoint(x: 22, y: 22)
            chip.addSubview(snap)
        }
        chip.center = p
        host.addSubview(chip)
        self.chip = chip
        bar.transform = .identity
        bar.alpha = 0
    }

    /// Release: the edge nearest the finger (the outer fifths of the page area are the sides), the
    /// bar grows out of the chip and slides into its dock in about 0.1 s.
    private func drop(_ bar: UIView, at p: CGPoint) {
        guard let host, let area else { return }
        let f = area.convert(area.bounds, to: host)
        let side = min(160, f.width * 0.2)
        let target: SubBarEdge = p.x < f.minX + side ? .left
            : p.x > f.maxX - side ? .right
            : p.y < f.midY ? .top : .bottom
        let chip = self.chip
        self.chip = nil
        dragged = nil
        SubBarEdge.stored = target
        apply()
        host.layoutIfNeeded()
        let reduce = UIAccessibility.isReduceMotionEnabled
        let offset = CGPoint(x: p.x - bar.center.x, y: p.y - bar.center.y)
        bar.transform = reduce ? .identity
            : CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: 0.4, y: 0.4)
        bar.alpha = 1
        NibMotion.animate(reduce ? 0 : 0.11, options: [.allowUserInteraction]) {
            bar.transform = .identity
            chip?.alpha = 0
        } completion: { _ in chip?.removeFromSuperview() }
        UIAccessibility.post(notification: .layoutChanged, argument: bar)
    }

    // MARK: Popovers from a docked bar

    /// A popover from a control in a sub-bar docked at the side or bottom opens away from that edge
    /// (beside a vertical bar, above a bottom bar); nil leaves `arrows` alone.
    static func arrows(for anchor: UIView) -> UIPopoverArrowDirection? {
        var v: UIView? = anchor
        while let view = v, !(view is any DockableSubBar) { v = view.superview }
        guard let bar = v as? any DockableSubBar, let dock = bar.dock else { return nil }
        switch dock.edge {
        case .top: return nil
        case .bottom: return .down
        case .left: return .left
        case .right: return .right
        }
    }

    // MARK: Slide in and out

    /// The old bar
    /// slides behind the toolbar while the new one comes out from under it, both at once, the new one over the
    /// old, on UIKit's ease-out (`NibMotion.subBarSlide`). It was 90 ms out, then 200 ms
    /// in after a 50 ms wait. A bar that is still sliding when the next change comes starts from where it shows.
    static let slideDuration: TimeInterval = NibMotion.subBarSlide
    /// How long the Elements and Image cards wait for the bar to be mostly behind the toolbar before they open
    /// (ObjectsController); about a third of the slide, as before.
    static let outDuration: TimeInterval = NibMotion.subBarSlide * 0.45
    /// Tags the slide's mask, so `SubBarClearance` still counts a sliding bar as shown.
    static let slideMaskTag = 0x5D0C

    private var animates: Bool { dragged == nil }
    private var dissolves: Bool { UIAccessibility.isReduceMotionEnabled }

    /// How far `frame` must move toward the edge to be fully behind it, and where the edge is in
    /// the bar's own coordinates (its clip line).
    /// `extra`: how far the bar draws past its frame away from the edge (`overhang`), so the slide takes that too.
    private func retract(for frame: CGRect, extra: CGFloat = 0) -> (CGVector, CGRect)? {
        guard let host, let area else { return nil }
        let a = area.convert(area.bounds, to: host)
        let big: CGFloat = 4000
        switch edge {
        case .top:
            let d = frame.maxY - a.minY + extra
            return (CGVector(dx: 0, dy: -d), CGRect(x: -big / 2, y: a.minY - frame.minY, width: big, height: big))
        case .bottom:
            let d = a.maxY - frame.minY + extra
            return (CGVector(dx: 0, dy: d), CGRect(x: -big / 2, y: a.maxY - frame.minY - big, width: big, height: big))
        case .left:
            let d = frame.maxX - a.minX + extra
            return (CGVector(dx: -d, dy: 0), CGRect(x: a.minX - frame.minX, y: -big / 2, width: big, height: big))
        case .right:
            let d = a.maxX - frame.minX + extra
            return (CGVector(dx: d, dy: 0), CGRect(x: a.maxX - frame.minX - big, y: -big / 2, width: big, height: big))
        }
    }

    /// How far `bar` draws past its frame on the side away from the edge: a control larger than the bar (the eraser's
    /// size preview) or its shadow. A slide of only the frame's depth left that part under the edge until the
    /// picture went (the eraser's circle popped off under the toolbar).
    private func overhang(_ bar: UIView) -> CGFloat {
        var far: CGFloat = 0
        func walk(_ view: UIView) {
            for sub in view.subviews where !sub.isHidden && sub.alpha > 0.01 {
                let r = sub.convert(sub.bounds, to: bar)
                switch edge {
                case .top: far = max(far, r.maxY - bar.bounds.maxY)
                case .bottom: far = max(far, bar.bounds.minY - r.minY)
                case .left: far = max(far, r.maxX - bar.bounds.maxX)
                case .right: far = max(far, bar.bounds.minX - r.minX)
                }
                walk(sub)
            }
        }
        walk(bar)
        let layer = bar.layer
        let shadow = layer.shadowOpacity > 0
            ? layer.shadowRadius + max(abs(layer.shadowOffset.width), abs(layer.shadowOffset.height)) : 0
        return ceil(max(far, shadow))
    }

    /// The fraction (0 to 1) of `move` a sliding bar still has to go to rest, from its presentation: 0 when it is
    /// not sliding in.
    private func remaining(_ bar: UIView, _ move: CGVector) -> CGFloat {
        guard bar.mask?.tag == Self.slideMaskTag, let shown = bar.layer.presentation()?.affineTransform() else { return 0 }
        let length = max(abs(move.dx), abs(move.dy))
        guard length > 0 else { return 0 }
        return min(1, max(0, max(abs(shown.tx), abs(shown.ty)) / length))
    }

    /// `bar` is about to hide or rebuild: a picture of it slides behind the toolbar (or the edge it
    /// docks to) and goes; it stays under the bar, so the next bar comes out over it. Call before the change.
    func slideOut(_ bar: UIView) {
        guard animates, bar.window != nil, !bar.isHidden, bar.alpha > 0.01, bar.bounds.width > 0,
              let superview = bar.superview, let (move, clip) = retract(for: bar.frame, extra: overhang(bar)) else { return }
        // Still coming in: it leaves from where it shows, not from its resting place (no jump on quick taps).
        let left = remaining(bar, move)
        if left > 0 {
            bar.layer.removeAllAnimations()
            bar.mask?.layer.removeAllAnimations()
            bar.transform = .identity
            bar.mask = nil
        }
        guard let picture = bar.snapshotView(afterScreenUpdates: left > 0) else { return }
        picture.frame = bar.frame
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        // Under its bar; the bar that comes out next takes it under itself (`slideIn`), so the new bar always
        // slides over the old one (the Text bar's picture went over the incoming pen bar).
        superview.insertSubview(picture, belowSubview: bar)
        sliding = sliding.filter { $0.superview != nil } + [picture]
        if dissolves {
            NibMotion.animate(NibMotion.subBarDissolve, options: [.beginFromCurrentState]) {
                picture.alpha = 0
            } completion: { _ in picture.removeFromSuperview() }
            return
        }
        let mask = UIView(frame: clip.offsetBy(dx: -move.dx * left, dy: -move.dy * left))
        mask.backgroundColor = .black
        mask.tag = Self.slideMaskTag
        picture.mask = mask
        picture.transform = CGAffineTransform(translationX: move.dx * left, y: move.dy * left)
        // From where it shows to fully behind the edge, on the same curve and speed as a whole slide.
        let duration = Self.slideDuration * Double(1 - left)
        NibMotion.animate(duration) {
            picture.transform = CGAffineTransform(translationX: move.dx, y: move.dy)
            mask.frame = clip.offsetBy(dx: -move.dx, dy: -move.dy)
        } completion: { _ in picture.removeFromSuperview() }
    }

    private var pendingIn = Set<ObjectIdentifier>()
    /// Pictures of bars still sliding out.
    private var sliding: [UIView] = []

    /// `bar` just showed (or rebuilt): it comes out from behind the toolbar or its edge.
    func slideIn(_ bar: UIView) {
        guard animates, bar.window != nil else { return }
        let id = ObjectIdentifier(bar)
        guard !pendingIn.contains(id) else { return }
        pendingIn.insert(id)
        // Hidden for the rest of this turn: the bar's frame is only known after layout, and a bar
        // that hides again in the same turn must not flash.
        bar.alpha = 0
        DispatchQueue.main.async { [weak self, weak bar] in
            guard let self, let bar else { return }
            pendingIn.remove(id)
            host?.setNeedsLayout()
            guard !bar.isHidden, bar.window != nil else {
                bar.alpha = 1
                return
            }
            bar.superview?.layoutIfNeeded()
            if dissolves {
                NibMotion.animate(NibMotion.subBarDissolve, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    bar.alpha = 1
                }
                return
            }
            bar.alpha = 1
            // The old bars' pictures go under this one, so it comes out over them.
            if let superview = bar.superview, let at = superview.subviews.firstIndex(of: bar) {
                for p in sliding where p.superview === superview && (superview.subviews.firstIndex(of: p) ?? 0) > at {
                    superview.insertSubview(p, belowSubview: bar)
                }
            }
            guard bar.mask == nil, let (move, clip) = retract(for: bar.frame, extra: overhang(bar)) else { return }
            let mask = UIView(frame: clip.offsetBy(dx: -move.dx, dy: -move.dy))
            mask.backgroundColor = .black
            mask.tag = Self.slideMaskTag
            bar.mask = mask
            bar.transform = CGAffineTransform(translationX: move.dx, y: move.dy)
            // Stays a plain UIKit animation: tool switching is approved as it is, and
            // `NibMotion.animate` would add `.beginFromCurrentState` to a bar's own slide.
            UIView.animate(withDuration: Self.slideDuration, delay: 0,
                           options: [.curveEaseOut, .allowUserInteraction]) {
                bar.transform = .identity
                mask.frame = clip
            } completion: { _ in
                if bar.mask === mask { bar.mask = nil }
                // Views placed against the bar (the Time Keeper pill) look again now it has landed.
                self.host?.setNeedsLayout()
            }
        }
    }
}
