import UIKit
import NibFormat
import NibEditing
import NibStroke

@MainActor
protocol SelectionOverlayDelegate: AnyObject {
    /// A one-finger (or Pencil, or mouse) drag on the overlay. `point` is in page points.
    func overlay(_ overlay: SelectionOverlayView, pan state: UIGestureRecognizer.State, at point: CGPoint)
    func overlay(_ overlay: SelectionOverlayView, tapAt point: CGPoint)
    func overlay(_ overlay: SelectionOverlayView, doubleTapAt point: CGPoint)
    /// A long press (Lasso): the paste menu at the point.
    func overlay(_ overlay: SelectionOverlayView, longPressAt point: CGPoint)
    /// A comment mark was tapped: show the object's comment.
    func overlay(_ overlay: SelectionOverlayView, commentTapped objectID: String, from mark: UIView)
    /// True when `point` (page points) is on the selection the overlay holds (`holdsSelection`).
    func overlay(_ overlay: SelectionOverlayView, selectionContains point: CGPoint) -> Bool
}

/// Lasso path, selection outline, transform handles and the lifted ink of a dragged selection for one
/// page slot. Sized like the slot (page points times the stack scale); works in page points.
final class SelectionOverlayView: UIView, UIGestureRecognizerDelegate {
    enum Mode { case off, lasso, text, shape, sticky }

    /// What the selection box offers.
    enum Handles: Equatable {
        case none
        /// Lasso transform mode: square corners, rotate handle below.
        case transform
        /// A selected shape or image: round corners, edge dots, rotate handle below.
        case object(edges: Bool)
        /// A selected text box: two pill handles on the side edges, width only.
        case textBox
        /// Edit Shape: a round handle on every vertex.
        case vertices([CGPoint])
        /// A selected sticky note: round corners, pills on the edges, rotate handle below.
        case sticky
        /// A locked object: the outline only, no handles.
        case locked
    }

    enum Grab: Equatable {
        case corner(SelectionTransform.Corner)
        case edge(SelectionTransform.Edge)
        case rotate
        case vertex(Int)
    }

    var pageID: PageID?
    weak var delegate: SelectionOverlayDelegate?
    var mode: Mode = .off { didSet { updateInteraction() } }
    /// A selection made while another tool
    /// is current (a finger tap, Circle to Lasso, Object Selection) is held with the overlay off. Only
    /// touches on the selection (its box, outline or handles) come to the overlay; every other touch goes
    /// to the page, so the pen writes instead of drawing a lasso loop.
    var holdsSelection = false { didSet { updateInteraction() } }
    /// The text view being typed in, while the overlay may be off (a box opened from a selection
    /// made with another tool keeps that tool's input): touches on it still reach it.
    weak var editorView: UIView? { didSet { updateInteraction() } }
    var scale: CGFloat = 1 { didSet { if scale != oldValue { redraw() } } }
    /// One finger draws (and so lassos); off means only the Pencil lassos and one finger scrolls.
    var fingerInput = true { didSet { applyTouchTypes() } }

    /// The lasso being drawn (page points), closed when drawn.
    var lasso: [CGPoint]? { didSet { redraw() } }
    /// The finished selection's outline (smoothed lasso, page points) and bounds.
    var outline: [CGPoint]? { didSet { redraw() } }
    var selectionBounds: CGRect? { didSet { redraw() } }
    var handles: Handles = .none { didSet { if handles != oldValue { redraw() } } }
    /// Compatibility with the lasso's transform toggle.
    var showsHandles: Bool {
        get { handles != .none }
        set { handles = newValue ? .transform : .none }
    }
    /// Applied to the outline, bounds and lifted ink while a selection is dragged.
    var previewTransform: CGAffineTransform = .identity { didSet { redraw() } }
    /// A shape being drawn with the Shapes tool (page points; already in its final geometry).
    var shapePreview: CGPath? { didSet { redraw() } }
    /// Alignment guides while an object is dragged, page points.
    var guides: [AlignmentGuides.Guide] = [] { didSet { if guides != oldValue { redraw() } } }
    /// A pending Circle to Lasso loop, page points: shown dashed until tapped or timed out.

    private let lassoLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()
    private let boxLayer = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()
    private let rotateLayer = CAShapeLayer()
    private let rotateIcon = CALayer()
    private let shapeLayer = CAShapeLayer()
    private let guideLayer = CAShapeLayer()
    private let centerGuideLayer = CAShapeLayer()
    private let liftLayer = CALayer()
    private var liftRect: CGRect = .zero
    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let longPress = UILongPressGestureRecognizer()

    /// Selection chrome (box, handles, rotate handle, edge dots): (12, 139, 242) on the lasso transform
    /// box, a selected shape and a sticky note; the system blue measured (0, 136, 255) on the simulator
    /// (pixels at 2x).
    static let blue = UIColor(red: 12 / 255, green: 139 / 255, blue: 242 / 255, alpha: 1)
    /// The lasso's dashed loop and selection outline: darker than the box, (0, 115, 206), 2 pt wide, 7 pt
    /// dashes and 3 pt gaps (14 px on, 6 px off, 4 px across at 2x). Nib drew system blue
    /// with 6 and 4 pt.
    static let lassoBlue = UIColor(red: 0, green: 115 / 255, blue: 206 / 255, alpha: 1)
    static let lassoDash: [NSNumber] = [7, 3]
    /// A selected or edited text box's outline and side pills: lighter than the shape outline
    /// (about (105, 174, 230) over the page).
    static let lightBlue = UIColor.systemBlue.withAlphaComponent(0.58)
    private let textBoxLayer = CAShapeLayer()
    private let textPillLayer = CAShapeLayer()
    /// The rotate handle: 29 pt across, its centre this far below the box.
    static let rotateSize: CGFloat = 29
    /// A sticky note's rotate handle goes above the note (set by the objects controller when the
    /// note's bottom is too near the bottom of the screen for it).
    var stickyRotateAbove = false
    /// A shape's, image's or lasso transform's rotate handle goes above the box when
    /// there is no room for it under the box on the page (it was cut by the page's bottom edge).
    var objectRotateAbove = false { didSet { if objectRotateAbove != oldValue { redraw() } } }

    /// True when the rotate handle under `bounds` (page points) would run past the page's bottom edge.
    func rotateHandleLeavesPage(_ bounds: CGRect, handles h: Handles) -> Bool {
        let box = h == .transform ? view(bounds).insetBy(dx: -4, dy: -4) : view(bounds)
        return box.maxY + Self.rotateGap(h) + Self.rotateSize / 2 + 2 > self.bounds.maxY
    }
    /// Box edge to rotate-handle centre: 41 pt under the lasso's Transform box, 60 pt under an
    /// object so the handle clears the bottom edge dot.
    static func rotateGap(_ h: Handles) -> CGFloat {
        if case .object = h { return 60 }
        if h == .sticky { return 42 }
        return 41
    }

    /// Modifier keys held during the current drag (Option, Shift with a keyboard).
    var modifierFlags: UIKeyModifierFlags { pan.modifierFlags }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.addSublayer(liftLayer)
        shapeLayer.fillColor = Self.blue.withAlphaComponent(0.08).cgColor
        shapeLayer.strokeColor = Self.blue.cgColor
        shapeLayer.lineWidth = 1.5
        layer.addSublayer(shapeLayer)
        for l in [guideLayer, centerGuideLayer] {
            l.fillColor = nil
            l.strokeColor = UIColor.systemPink.cgColor
            l.lineWidth = 1
            layer.addSublayer(l)
        }
        centerGuideLayer.lineDashPattern = [5, 4]
        for l in [lassoLayer, outlineLayer] {
            l.fillColor = nil
            l.strokeColor = Self.lassoBlue.cgColor
            l.lineWidth = 2
            l.lineDashPattern = Self.lassoDash
            l.lineJoin = .round
            layer.addSublayer(l)
        }
        boxLayer.fillColor = nil
        boxLayer.strokeColor = Self.blue.cgColor
        boxLayer.lineWidth = 1.5
        layer.addSublayer(boxLayer)
        rotateLayer.fillColor = UIColor.white.cgColor
        rotateLayer.strokeColor = Self.blue.cgColor
        rotateLayer.lineWidth = 1.5
        layer.addSublayer(rotateLayer)
        let config = UIImage.SymbolConfiguration(pointSize: 14)
        rotateIcon.contents = NibIcon.image("arrow.trianglehead.2.clockwise", configuration: config)?
            .withTintColor(Self.blue, renderingMode: .alwaysOriginal).cgImage
        rotateIcon.contentsGravity = .resizeAspect
        rotateIcon.contentsScale = 3
        layer.addSublayer(rotateIcon)
        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = Self.blue.cgColor
        handleLayer.lineWidth = 1.5
        layer.addSublayer(handleLayer)
        dotLayer.fillColor = Self.blue.cgColor
        // Edge dots are 8 pt of blue with a 1.5 pt white ring outside.
        dotLayer.strokeColor = UIColor.white.cgColor
        dotLayer.lineWidth = 1.5
        layer.addSublayer(dotLayer)
        textBoxLayer.fillColor = nil
        textBoxLayer.strokeColor = Self.lightBlue.cgColor
        textBoxLayer.lineWidth = 1
        layer.addSublayer(textBoxLayer)
        textPillLayer.fillColor = Self.lightBlue.cgColor
        layer.addSublayer(textPillLayer)

        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.addTarget(self, action: #selector(panned(_:)))
        addGestureRecognizer(pan)
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        doubleTap.addTarget(self, action: #selector(doubleTapped(_:)))
        addGestureRecognizer(doubleTap)
        tap.delegate = self
        tap.addTarget(self, action: #selector(tapped(_:)))
        addGestureRecognizer(tap)
        longPress.minimumPressDuration = 0.5
        longPress.delegate = self
        longPress.addTarget(self, action: #selector(longPressed(_:)))
        addGestureRecognizer(longPress)
        applyTouchTypes()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func applyTouchTypes() {
        var types: [UITouch.TouchType] = [.pencil]
        #if targetEnvironment(macCatalyst)
        types += [.direct, .indirectPointer]
        #else
        if fingerInput { types += [.direct, .indirectPointer] }
        #endif
        let numbers = types.map { NSNumber(value: $0.rawValue) }
        pan.allowedTouchTypes = numbers
        tap.allowedTouchTypes = numbers + [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        doubleTap.allowedTouchTypes = tap.allowedTouchTypes
        longPress.allowedTouchTypes = tap.allowedTouchTypes
    }

    // MARK: Comment marks

    /// Comment marks by the object layer that reported them (below and above the ink).
    private var markSources: [ObjectIdentifier: [CommentMark]] = [:]
    private var markViews: [String: CommentMarkView] = [:]
    private var marksObserver: NSObjectProtocol?

    /// An object layer's commented objects (page points); the overlay shows their marks on top of
    /// everything in the page, where they take taps with any tool.
    func setCommentMarks(_ marks: [CommentMark], from source: ObjectsLayerView) {
        let key = ObjectIdentifier(source)
        guard markSources[key] != marks else { return }
        markSources[key] = marks.isEmpty ? nil : marks
        if marksObserver == nil {
            marksObserver = NotificationCenter.default.addObserver(forName: CommentMarks.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutMarks() }
            }
        }
        layoutMarks()
    }

    private func layoutMarks() {
        let shown = markSources.values.flatMap { $0 }.filter { !$0.resolved || CommentMarks.showResolved }
        var keep = Set<String>()
        for m in shown {
            keep.insert(m.id)
            let v = markViews[m.id] ?? {
                let v = CommentMarkView()
                v.addAction(UIAction { [weak self, weak v] _ in
                    guard let self, let v else { return }
                    delegate?.overlay(self, commentTapped: v.objectID, from: v)
                }, for: .primaryActionTriggered)
                addSubview(v)
                markViews[m.id] = v
                return v
            }()
            v.objectID = m.id
            v.resolved = m.resolved
            v.accessibilityValue = m.text
            let c = view(m.anchor)
            // While its object is selected with corner handles, the badge moves 8 pt
            // further out so the 13 pt top-right handle stays whole and takes its own touches.
            let onHandle: Bool = {
                guard let b = selectionBounds else { return false }
                switch handles {
                case .transform, .object, .sticky, .locked: break
                default: return false
                }
                return abs(b.maxX - m.anchor.x) < 1 && abs(b.minY - m.anchor.y) < 1
            }()
            let out = CommentMarkView.side / 2 + 2 + (onHandle ? 8 : 0)
            v.center = CGPoint(x: c.x + out, y: c.y - out)
        }
        for (id, v) in markViews where !keep.contains(id) {
            v.removeFromSuperview()
            markViews[id] = nil
        }
        updateInteraction()
    }

    private func updateInteraction() {
        isUserInteractionEnabled = mode != .off || !markViews.isEmpty || holdsSelection || editorView != nil
    }

    /// Off while a box is typed in: the touch at `point` (view points) is on the text view.
    private func takesEditorTouch(at point: CGPoint) -> Bool {
        guard mode == .off, let v = editorView, v.superview === self, !v.isHidden else { return false }
        return v.frame.contains(point)
    }

    /// Off with a held selection: the touch at `point` (view points) is on the selection.
    private func takesHeldSelectionTouch(at point: CGPoint) -> Bool {
        mode == .off && holdsSelection && delegate?.overlay(self, selectionContains: page(point)) == true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if mode != .off { return super.point(inside: point, with: event) }
        if takesHeldSelectionTouch(at: point) || takesEditorTouch(at: point) { return true }
        // Off: only the comment marks take touches; everything else goes to the canvas.
        return markViews.values.contains { $0.frame.insetBy(dx: -8, dy: -8).contains(point) }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for v in markViews.values where v.frame.insetBy(dx: -8, dy: -8).contains(point) { return v }
        if mode == .off {
            return takesHeldSelectionTouch(at: point) || takesEditorTouch(at: point) ? super.hitTest(point, with: event) : nil
        }
        return super.hitTest(point, with: event)
    }

    /// Clears everything (slot recycled, selection cleared).
    func reset() {
        holdsSelection = false
        lasso = nil
        outline = nil
        selectionBounds = nil
        handles = .none
        previewTransform = .identity
        shapePreview = nil
        guides = []
        setLifted(nil, rect: .zero)
        subviews.forEach { if !($0 is CommentMarkView) { $0.removeFromSuperview() } }
    }

    /// The ink of a dragged selection, rendered once; it follows `previewTransform`. Nil also takes away
    /// the lifted Nib Ink (`setLiftedInk`).
    func setLifted(_ image: CGImage?, rect: CGRect) {
        liftLayer.contents = image
        liftRect = rect
        if image == nil, rect == .zero { setLiftedInk([], visible: nil, ledgerPage: 0) }
        redraw()
    }

    /// Lasso on Nib Ink: the Nib Ink strokes of a dragged selection stay engine ink while they
    /// move. They leave the page's surface and show on a second engine surface here (the same shader and
    /// pieces, so the lift changes no pixel and the frame ledger sees them on screen throughout), which
    /// follows `previewTransform`; PencilKit strokes keep the rendered image. The surface is drawn once
    /// for `visible` (the lifted strokes' box in page points, on screen or not, so a stroke that ran past
    /// the screen edge is whole when dragged into view) and moved as a layer while dragged.
    private var liftSurface: InkSurfaceView?
    func setLiftedInk(_ strokes: [EngineStroke], visible: CGRect?, ledgerPage: UInt64) {
        liftSurface?.removeFromSuperview()
        liftSurface = nil
        guard !strokes.isEmpty, let visible, InkSurfaceView.isSupported else { return }
        let s = InkSurfaceView()
        s.isUserInteractionEnabled = false
        s.ledgerPage = ledgerPage
        s.layer.anchorPoint = .zero
        s.bounds = bounds
        s.layer.position = .zero
        insertSubview(s, at: 0)
        s.setStrokes(strokes)
        s.setVisible(pageRect: visible, scale: scale)
        liftSurface = s
        #if DEBUG
        Self.lastLift = (visible, strokes.reduce(CGRect.null) { $0.union($1.bounds) })
        #endif
        redraw()
    }

    #if DEBUG
    /// The last Nib Ink lift: the rect its surface drew and the lifted strokes' ink box (debug verb `lastlift`).
    static var lastLift: (drawn: CGRect, ink: CGRect)?
    #endif

    /// Lifted Nib Ink is on screen (tests, lift fallbacks).
    var hasLiftedInk: Bool { liftSurface != nil }

    func page(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / scale, y: p.y / scale) }
    func view(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale, y: p.y * scale) }
    func view(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
    }

    /// The box the handles sit on, in view points (the selection bounds, 4 pt out for the lasso).
    private func handleBox(_ b: CGRect) -> CGRect {
        switch handles {
        case .transform: view(b).insetBy(dx: -4, dy: -4)
        default: view(b)
        }
    }

    private var rotateCenter: CGPoint? {
        guard let b = selectionBounds else { return nil }
        switch handles {
        case .sticky:
            // Under the note, as under shapes; above it (between the bar
            // and the note) only when the note is too near the bottom of the screen.
            let r = handleBox(b)
            return stickyRotateAbove ? CGPoint(x: r.midX, y: r.minY - Self.rotateGap(handles))
                : CGPoint(x: r.midX, y: r.maxY + Self.rotateGap(handles))
        case .transform, .object:
            let r = handleBox(b)
            return objectRotateAbove ? CGPoint(x: r.midX, y: r.minY - Self.rotateGap(handles))
                : CGPoint(x: r.midX, y: r.maxY + Self.rotateGap(handles))
        default: return nil
        }
    }

    /// The handle under `point` (page points), with a 44 pt touch area.
    func grab(at point: CGPoint) -> Grab? {
        guard let b = selectionBounds else { return nil }
        let v = view(point)
        let reach: CGFloat = 22
        func near(_ q: CGPoint) -> Bool { abs(q.x - v.x) <= reach && abs(q.y - v.y) <= reach }
        if case .vertices(let pts) = handles {
            return pts.indices.first { near(view(pts[$0])) }.map { .vertex($0) }
        }
        if let rc = rotateCenter, near(rc) { return .rotate }
        let r = handleBox(b)
        switch handles {
        case .none, .vertices, .locked: return nil
        case .sticky:
            if let c = SelectionTransform.Corner.allCases.first(where: { near(SelectionTransform.point($0, of: r)) }) {
                return .corner(c)
            }
            for e in SelectionTransform.Edge.allCases where near(SelectionTransform.point(e, of: r)) { return .edge(e) }
            return nil
        case .textBox:
            if near(SelectionTransform.point(.left, of: r)) { return .edge(.left) }
            if near(SelectionTransform.point(.right, of: r)) { return .edge(.right) }
            return nil
        case .transform, .object:
            if let c = SelectionTransform.Corner.allCases.first(where: { near(SelectionTransform.point($0, of: r)) }) {
                return .corner(c)
            }
            // Edge dots sit 24 pt outside the box, which keeps them clear of the corners.
            for e in SelectionTransform.Edge.allCases where edgesShown {
                if near(edgeDot(e, of: r)) { return .edge(e) }
            }
            return nil
        }
    }

    #if DEBUG
    /// Fill audit: where handle `name` (a corner or edge name, or `rotate`) is, in window points.
    func debugHandle(_ name: String) -> CGPoint? {
        guard let b = selectionBounds else { return nil }
        let r = handleBox(b)
        let p: CGPoint?
        if name == "rotate" { p = rotateCenter }
        else if let c = SelectionTransform.Corner.allCases.first(where: { "\($0)" == name }) { p = SelectionTransform.point(c, of: r) }
        else if let e = SelectionTransform.Edge.allCases.first(where: { "\($0)" == name }) { p = edgesShown ? edgeDot(e, of: r) : SelectionTransform.point(e, of: r) }
        else { p = nil }
        return p.map { convert($0, to: nil) }
    }
    #endif

    private var edgesShown: Bool { if case .object(let e) = handles { e } else { false } }

    private func edgeDot(_ e: SelectionTransform.Edge, of r: CGRect) -> CGPoint {
        let p = SelectionTransform.point(e, of: r)
        // The dot centre sits 12 to 14 pt outside the outline.
        let d: CGFloat = 13
        switch e {
        case .top: return CGPoint(x: p.x, y: p.y - d)
        case .bottom: return CGPoint(x: p.x, y: p.y + d)
        case .left: return CGPoint(x: p.x - d, y: p.y)
        case .right: return CGPoint(x: p.x + d, y: p.y)
        }
    }

    /// The corner handle under `point` (page points).
    func handle(at point: CGPoint) -> SelectionTransform.Corner? {
        if case .corner(let c)? = grab(at: point) { c } else { nil }
    }

    private func path(_ points: [CGPoint], closed: Bool) -> CGPath? {
        guard let first = points.first else { return nil }
        let p = CGMutablePath()
        p.move(to: view(first.applying(previewTransform)))
        for q in points.dropFirst() { p.addLine(to: view(q.applying(previewTransform))) }
        if closed { p.closeSubpath() }
        return p
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        lassoLayer.path = lasso.flatMap { path($0, closed: false) }
        let solid = CGMutablePath(), dashed = CGMutablePath()
        for g in guides {
            let p = g.isCenter ? dashed : solid
            switch g.axis {
            case .vertical:
                p.move(to: view(CGPoint(x: g.position, y: g.from)))
                p.addLine(to: view(CGPoint(x: g.position, y: g.to)))
            case .horizontal:
                p.move(to: view(CGPoint(x: g.from, y: g.position)))
                p.addLine(to: view(CGPoint(x: g.to, y: g.position)))
            }
        }
        guideLayer.path = guides.isEmpty ? nil : solid
        centerGuideLayer.path = guides.isEmpty ? nil : dashed
        if let sp = shapePreview {
            var t = CGAffineTransform(scaleX: scale, y: scale)
            shapeLayer.path = sp.copy(using: &t)
        } else {
            shapeLayer.path = nil
        }
        boxLayer.path = nil
        handleLayer.path = nil
        dotLayer.path = nil
        textBoxLayer.path = nil
        textPillLayer.path = nil
        rotateLayer.path = nil
        rotateIcon.isHidden = true
        outlineLayer.path = handles == .none ? outline.flatMap { path($0, closed: true) } : nil
        if let b = selectionBounds {
            let r = handleBox(b)
            // The box under a preview transform: its four corners mapped (it may be turned).
            let t = previewTransform
            let pageCorners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                               CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
                .map { view(page($0).applying(t)) }
            func mapped(_ q: CGPoint) -> CGPoint { view(page(q).applying(t)) }
            let box = CGMutablePath()
            box.addLines(between: pageCorners)
            box.closeSubpath()
            switch handles {
            case .none:
                if outline == nil { outlineLayer.path = box }
            case .locked:
                boxLayer.path = box
            case .sticky:
                boxLayer.path = box
                let hp = CGMutablePath()
                for c in pageCorners { hp.addEllipse(in: CGRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)) }
                for e in SelectionTransform.Edge.allCases {
                    let c = mapped(SelectionTransform.point(e, of: r))
                    let vertical = e == .left || e == .right
                    // White 18 x 8 pt capsules with a blue ring on each edge.
                    let pill = vertical ? CGRect(x: c.x - 4, y: c.y - 9, width: 8, height: 18)
                        : CGRect(x: c.x - 9, y: c.y - 4, width: 18, height: 8)
                    hp.addRoundedRect(in: pill, cornerWidth: 4, cornerHeight: 4)
                }
                handleLayer.path = hp
                if let rc = rotateCenter {
                    let c = mapped(rc)
                    let s = Self.rotateSize
                    rotateLayer.path = CGPath(ellipseIn: CGRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s), transform: nil)
                    rotateIcon.frame = CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)
                    rotateIcon.isHidden = false
                }
            case .vertices(let pts):
                let hp = CGMutablePath()
                for q in pts {
                    let c = view(q.applying(t))
                    hp.addEllipse(in: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
                }
                handleLayer.path = hp
            case .textBox:
                // A 1 pt light-blue outline and 8 x 25 pt pills on the side edges.
                let hp = CGMutablePath()
                for e in [SelectionTransform.Edge.left, .right] {
                    let c = mapped(SelectionTransform.point(e, of: r))
                    hp.addRoundedRect(in: CGRect(x: c.x - 4, y: c.y - 12.5, width: 8, height: 25), cornerWidth: 4, cornerHeight: 4)
                }
                textBoxLayer.path = box
                textPillLayer.path = hp
            case .transform, .object:
                boxLayer.path = box
                let round = handles != .transform
                let hp = CGMutablePath()
                for c in pageCorners {
                    let rect = CGRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)
                    if round { hp.addEllipse(in: rect) } else { hp.addRect(rect) }
                }
                handleLayer.path = hp
                if edgesShown {
                    let dp = CGMutablePath()
                    for e in SelectionTransform.Edge.allCases {
                        let c = mapped(edgeDot(e, of: r))
                        // At 2x: 16 px of blue inside a 3 px white ring (8 pt dot, 11 pt with
                        // the ring). The ring is stroked on the path, half inside: a 9.5 pt path leaves 8 pt
                        // of blue (an 8 pt path left 6.5).
                        dp.addEllipse(in: CGRect(x: c.x - 4.75, y: c.y - 4.75, width: 9.5, height: 9.5))
                    }
                    dotLayer.path = dp
                }
                if let rc = rotateCenter {
                    let c = mapped(rc)
                    let s = Self.rotateSize
                    rotateLayer.path = CGPath(ellipseIn: CGRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s), transform: nil)
                    rotateIcon.frame = CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)
                    rotateIcon.isHidden = false
                }
            }
        }
        if !markViews.isEmpty { layoutMarks() }
        if let surface = liftSurface {
            // Page points to view points: the page transform between the slot's scale and its inverse.
            let k = max(scale, 0.0001)
            let t = CGAffineTransform(scaleX: 1 / k, y: 1 / k).concatenating(previewTransform).concatenating(CGAffineTransform(scaleX: k, y: k))
            if surface.layer.affineTransform() != t { surface.layer.setAffineTransform(t) }
        }
        if liftLayer.contents != nil {
            let (angle, sx, sy) = SelectionTransform.decompose(previewTransform)
            let r = view(liftRect)
            liftLayer.setAffineTransform(.identity)
            liftLayer.bounds = CGRect(origin: .zero, size: r.size)
            liftLayer.position = view(CGPoint(x: liftRect.midX, y: liftRect.midY).applying(previewTransform))
            liftLayer.setAffineTransform(CGAffineTransform(rotationAngle: angle).scaledBy(x: sx, y: sy))
        }
    }

    // MARK: Gestures

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        var p = g.location(in: self)
        if g.state == .began {
            // Where the finger went down, not where the pan was recognised, so handles keep their grab.
            let t = g.translation(in: self)
            p = CGPoint(x: p.x - t.x, y: p.y - t.y)
            // A held selection takes a drag only from its outline band or handles. The translation
            // leaves out the pan's slop (about 28 pt on the simulator), so a drag from the band of a selected
            // image began inside it and was dropped: use the touch-down point itself.
            if mode == .off, let down = heldTouchDown { p = down }
        }
        delegate?.overlay(self, pan: g.state, at: page(p))
    }

    /// When the finger went down for the last tap (`UITouch.timestamp`, the clock of
    /// `CACurrentMediaTime`): placement timing starts from it (`-NibPerfLog`).
    private(set) var tapTouchStart: TimeInterval = 0

    /// Where the touch on a held selection went down (view points), for its pan's start.
    private var heldTouchDown: CGPoint?

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        PerfLog.log("overlay.tap.\(mode)", since: tapTouchStart)
        delegate?.overlay(self, tapAt: page(g.location(in: self)))
    }

    @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        delegate?.overlay(self, longPressAt: page(g.location(in: self)))
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        delegate?.overlay(self, doubleTapAt: page(g.location(in: self)))
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // The text view being edited takes its own touches.
        if let v = touch.view, v !== self, v.isDescendant(of: self) { return false }
        if mode == .off {
            // A held selection takes drags and taps on itself (hit testing let only those through).
            guard holdsSelection else { return false }
            if g === tap { tapTouchStart = touch.timestamp }
            if g === pan { heldTouchDown = touch.location(in: self) }
            return g === pan || g === tap || g === doubleTap
        }
        if g === tap { tapTouchStart = touch.timestamp }
        if g === pan { return mode == .lasso || mode == .shape }
        if g === longPress { return mode == .lasso || mode == .text }
        // The Sticky Note tool places on a single tap; waiting for a possible double tap held
        // every note back by the double-tap interval (about 0.35 s).
        if g === doubleTap { return mode != .sticky }
        return true
    }

    /// A press held on the selection (its box or a handle) is the start of a slow
    /// drag, not the page's long-press menu (which opened across the shape's handles
    /// with empty-page items).
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === longPress, let b = selectionBounds {
            let p = page(g.location(in: self))
            if grab(at: p) != nil || b.insetBy(dx: -4, dy: -4).contains(p) { return false }
        }
        return super.gestureRecognizerShouldBegin(g)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        g === tap && other === doubleTap && mode != .sticky
    }
}

/// The editing text view keeps typing undo to itself, so it never lands on the notebook stack. When
/// editing ends the session registers one "Edit Text" step instead (spec 3.4).
final class NibTextView: UITextView {
    private let ownUndo = UndoManager()
    override var undoManager: UndoManager? { ownUndo }
    /// Esc ends editing (the text view would otherwise keep the key to itself); on the Mac the first Esc leaves the text.
    var onEscape: (() -> Void)?
    /// Tab and Shift-Tab in a list item (indent, outdent); true when handled.
    var onTab: ((_ shift: Bool) -> Bool)?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let onEscape, presses.contains(where: { $0.key?.keyCode == .keyboardEscape && $0.key?.modifierFlags.isEmpty == true }) {
            // The Mac: the first Escape leaves the text for the bar (`MacTabRing`); the next one ends editing.
            if !MacTabRing.leaveTextOnEscape(self) { onEscape() }
            return
        }
        if let onTab, let key = presses.first?.key, key.keyCode == .keyboardTab,
           key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty,
           onTab(key.modifierFlags.contains(.shift)) {
            return
        }
        super.pressesBegan(presses, with: event)
    }
}

/// A commented object as the overlay shows it: where its mark goes (the frame's top-right corner,
/// page points) and whether the comment is resolved.
struct CommentMark: Equatable {
    var id: String
    var anchor: CGPoint
    var resolved: Bool
    var text: String
}

/// Show Resolved Comments (the More panels): resolved comments keep a mark
/// only while it is on. One setting for notebooks and boards.
enum CommentMarks {
    static let showResolvedKey = "showResolvedComments"
    static let changed = Notification.Name("NibCommentMarksChanged")
    static var showResolved: Bool {
        get { UserDefaults.standard.bool(forKey: showResolvedKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: showResolvedKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// The marks for `items` (page points).
    static func marks(_ items: [PageItem]) -> [CommentMark] {
        items.compactMap { item in
            guard let h = PageObjectEditing.header(of: item), let text = h.comment else { return nil }
            let f = PageObjectEditing.hitFrame(of: item)
            return CommentMark(id: h.id, anchor: CGPoint(x: f.maxX, y: f.minY), resolved: h.commentResolved, text: text)
        }
    }
}

/// The mark of a commented object: a 24 pt round badge, a blue disc with a white speech bubble in a
/// white border and a soft shadow so it reads on any paper; grey with a check when resolved.
final class CommentMarkView: UIButton {
    static let side: CGFloat = 24
    var objectID = ""
    var resolved = false { didSet { if resolved != oldValue { style() } } }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        // A white disc vanished on white paper and only the 12 pt
        // bubble read (about 8 pt of ink). Now a 20 pt tinted disc inside a 2 pt white border.
        layer.cornerRadius = Self.side / 2
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.borderWidth = 2
        layer.borderColor = UIColor.white.cgColor
        accessibilityIdentifier = "comment.mark"
        accessibilityLabel = "Comment"
        pointerStyleProvider = { button, effect, _ in UIPointerStyle(effect: .highlight(effect.preview)) }
        style()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func style() {
        let config = UIImage.SymbolConfiguration(pointSize: 12)
        setImage(NibIcon.image(resolved ? "checkmark.bubble.fill" : "text.bubble.fill", configuration: config), for: .normal)
        backgroundColor = resolved ? .systemGray : .systemBlue
        tintColor = .white
        accessibilityLabel = resolved ? "Resolved Comment" : "Comment"
    }
}
