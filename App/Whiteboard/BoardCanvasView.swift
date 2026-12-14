import UIKit
import NibFormat
import NibStore
import NibEditing
import NibStroke
import NibInk
import NibInkFile

/// The whiteboard surface: a large square of `2 * extent` points (the board's centre in the middle), the background
/// pattern behind it, the board's objects over that (sticky notes and template shapes sit under the ink), then
/// the ink.
///
/// Ink: the board draws as a notebook page does. Its strokes are Nib's own model
/// (`NibDrawing`, in `BoardInkLayer`) on a Metal surface, and Nib Ink's input takes the pen for every tool. The canvas
/// (`BoardInkCanvas`) is a plain scroll view: it scrolls and zooms and hosts Nib's recognisers; no PencilKit view is
/// left on a board.
///
/// Speed: the pattern is one layer filled with a tiny pattern image and moved by less than one cell
/// per scroll, so it costs the same at every zoom. Objects are views only for the ones near the screen, re-rendered
/// sharp when a zoom ends and scaled by a transform while it runs. The engine surface draws only the camera's part.
final class BoardCanvasView: UIView, UIScrollViewDelegate {
    /// True while a popover is up over the editor. The tap that closes a popover
    /// can reach the views under it (iPadOS 26 and later); here it must not ink or select.
    var blocksTouches: (() -> Bool)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if blocksTouches?() == true { return nil }
        return super.hitTest(point, with: event)
    }
    let canvas = BoardInkCanvas()
    /// Holds the engine surface and its highlighter layer in the canvas's content coordinates (its bounds origin
    /// follows the content offset), under the canvas.
    private let inkHost = UIView()
    let surface = InkSurfaceView()
    /// The board's ink (content points: board point + extent).
    private(set) lazy var ink = BoardInkLayer(surface: surface)
    private let patternHost = UIView()
    private let patternLayer = CALayer()
    private let objectsHost = UIView()
    let objectsLayer = ObjectsLayerView()
    /// The object tools' selection overlay: a subview of the canvas sized like its
    /// content, so it scrolls with the ink and the canvas's own pan and pinch still get its touches.
    let selectionOverlay = SelectionOverlayView()
    /// The board on screen, as the objects controller's page id.
    var pageID: PageID? { didSet { selectionOverlay.pageID = pageID } }
    var onReloadPage: (() -> Void)?
    var onSlotRecycle: ((PageID) -> Void)?
    /// Lasso, Text, Shapes and Sticky Note modes: the overlay takes input and the canvas draws nothing.
    var overlayMode: SelectionOverlayView.Mode = .off {
        didSet {
            selectionOverlay.mode = overlayMode
            applyInkGesture()
        }
    }
    /// The board can take ink (writable, not Read Only, not closing).
    var inkEnabled = true { didSet { applyInkGesture() } }
    /// One finger draws (and lassos); off: only the Pencil does and one finger scrolls.
    var fingerDraws = true {
        didSet {
            selectionOverlay.fingerInput = fingerDraws
            inkInput.fingerDraws = fingerDraws
            applyInkGesture()
        }
    }

    private(set) var extent: CGFloat = CGFloat(BoardMeta.defaultExtent)
    var background = BoardBackground() { didSet { if background != oldValue { applyBackground() } } }
    /// Objects back to front, board coordinates.
    private(set) var items: [PageItem] = []
    var assetRoot: URL?
    /// Zoom the object views were last rendered at.
    private(set) var renderScale: CGFloat = 1
    private var renderedRect: CGRect = .null
    private var patternKey = ""

    var onViewportChanged: (() -> Void)?
    var onReachedLimit: (() -> Void)?

    static let minZoom: CGFloat = 0.1
    static let maxZoom: CGFloat = 6

    // MARK: Nib Ink input

    /// The engine style of the current tool, or nil when the tool draws nothing (as `PageStackView.engineStyle`).
    var engineStyle: StrokeStyle? { didSet { if engineStyle != oldValue { applyInkGesture() } } }
    /// The eraser is the tool: Nib's eraser follows the touches (`onEraserTouches`).
    var nibErases = false { didSet { if nibErases != oldValue { applyInkGesture() } } }
    /// An engine stroke finished (nil: cancelled).
    var onEngineStroke: ((EngineStroke?) -> Void)?
    /// Touches on the board in content points (Nib's eraser follows them).
    var onEraserTouches: ((UITouch.Phase, [CGPoint]) -> Void)?

    /// Nib's engine input, on the canvas: canvas points (content offset included) over the zoom are content points.
    private(set) lazy var inkInput: InkInputRecognizer = {
        let g = InkInputRecognizer()
        g.toPage = { [weak self] p in
            let z = max(self?.canvas.zoomScale ?? 1, 0.0001)
            return CGPoint(x: p.x / z, y: p.y / z)
        }
        // A board has no page width: engine widths are those of the reference page (FORMAT.md section 10), so a
        // stroke is as wide at every zoom and as on a US Letter page.
        g.fixedPageWidth = InkEngine.referencePageWidth
        g.isEnabled = false
        g.styleProvider = { [weak self] in self?.engineStyle }
        g.onLive = { [weak self] builder, newest in
            guard let self, builder.style.color.a > 0 else { return }
            surface.strokeChanged(builder, newestTouch: newest)
        }
        g.onFinish = { [weak self] stroke in
            guard let self else { return }
            surface.strokeEnded(stroke)
            if let onEngineStroke { onEngineStroke(stroke) } else if stroke != nil { ink.dropLive() }
        }
        canvas.addGestureRecognizer(g)
        return g
    }()

    /// Passive: every touch on the canvas, for Nib's eraser (the page canvas's `TouchObserver`).
    private let touchObserver = TouchObserver()

    /// Nib's hover shadow on the board.
    private(set) lazy var hoverShadow: HoverShadow = {
        let h = HoverShadow(canvas: canvas)
        h.takesEngineInk = { [weak self] in self?.inkInput.isEnabled ?? false }
        h.engineObservation = inkInput.observe(\.isEnabled, options: [.old, .new]) { [weak h] _, change in
            guard change.oldValue != change.newValue else { return }
            MainActor.assumeIsolated { h?.applySystemHover() }
        }
        return h
    }()

    private func eraserTouches(_ phase: UITouch.Phase, _ touches: [UITouch]) {
        switch phase {
        case .began: WorkScheduler.shared.penDown(true)
        case .ended, .cancelled: WorkScheduler.shared.penDown(false)
        default: break
        }
        let z = max(canvas.zoomScale, 0.0001)
        onEraserTouches?(phase, touches.map { t in
            let p = t.location(in: canvas)
            return CGPoint(x: p.x / z, y: p.y / z)
        })
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        patternHost.isUserInteractionEnabled = false
        patternHost.layer.addSublayer(patternLayer)
        objectsHost.isUserInteractionEnabled = false
        objectsHost.clipsToBounds = true
        objectsHost.addSubview(objectsLayer)
        objectsLayer.clipsToBounds = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = self
        canvas.minimumZoomScale = Self.minZoom
        canvas.maximumZoomScale = Self.maxZoom
        canvas.saveScrollDefaults()
        canvas.bouncesZoom = true
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.accessibilityIdentifier = "board.canvas"
        inkHost.isUserInteractionEnabled = false
        inkHost.clipsToBounds = true
        for v in [patternHost, objectsHost, inkHost, canvas] {
            v.frame = bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(v)
        }
        // The highlighter's multiply layer right under the ink layer, in the surface's coordinates (the surface fills
        // the host's content space), over the pattern and the objects (as `PageSlotView` places it).
        inkHost.addSubview(surface)
        inkHost.layer.insertSublayer(surface.highlightLayer, below: surface.layer)
        touchObserver.onTouches = { [weak self] phase, touches in self?.eraserTouches(phase, touches) }
        canvas.addGestureRecognizer(touchObserver)
        _ = inkInput
        _ = hoverShadow
        canvas.addSubview(selectionOverlay)
        objectsLayer.markOverlay = selectionOverlay
        applyBackground()
        MacPointerEvents.track(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Coordinates

    var zoom: CGFloat { canvas.zoomScale }

    /// Board point to canvas drawing (content) point.
    func content(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + extent, y: p.y + extent) }
    /// Board point to this view's point.
    func screen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x + extent) * zoom - canvas.contentOffset.x, y: (p.y + extent) * zoom - canvas.contentOffset.y)
    }
    /// This view's point to a board point.
    func board(_ s: CGPoint) -> CGPoint {
        CGPoint(x: (s.x + canvas.contentOffset.x) / zoom - extent, y: (s.y + canvas.contentOffset.y) / zoom - extent)
    }
    func screenRect(_ r: CGRect) -> CGRect {
        let o = screen(r.origin)
        return CGRect(x: o.x, y: o.y, width: r.width * zoom, height: r.height * zoom)
    }
    /// The board rectangle on screen.
    var visibleBoardRect: CGRect {
        let o = board(.zero)
        return CGRect(x: o.x, y: o.y, width: bounds.width / zoom, height: bounds.height / zoom)
    }

    var viewport: BoardViewport {
        let o = board(.zero)
        return BoardViewport(x: Double(o.x), y: Double(o.y), zoom: Double(zoom))
    }

    func setExtent(_ e: Double) {
        extent = CGFloat(max(2000, e))
        updateContentSize()
    }

    /// The canvas's zoom view is the board's content square at 100% (`2 * extent`); the scroll view scales it.
    private func updateContentSize() {
        let side = 2 * extent
        let zv = canvas.zoomView
        if zv.bounds.size.width != side {
            zv.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            zv.center = CGPoint(x: side * zoom / 2, y: side * zoom / 2)
        }
        let scaled = side * zoom
        if canvas.contentSize.width != scaled { canvas.contentSize = CGSize(width: scaled, height: scaled) }
    }

    /// Shows board point `origin` at the top-left at `zoom`.
    ///
    /// Animated (zoom steps, Actual Size, fit, go to an object): frame by frame on Nib's zoom curve (`FrameAnimator`,
    /// `BoardZoomPath`), as the page snap zoom does, so every frame's zoom goes through `scrollViewDidZoom` and the
    /// ink, pattern and objects are drawn for that frame's camera. Before, a UIView animation stretched
    /// the old picture to the final zoom, everything was redrawn at once for the final camera, and touches were
    /// blocked while it ran. A pinch, a drag or another zoom takes over from the frame on screen.
    func show(origin: CGPoint, zoom z: CGFloat, animated: Bool = false) {
        let z = min(max(z, Self.minZoom), Self.maxZoom)
        let wasAnimating = stopZoomAnimation()
        let to = CGPoint(x: (origin.x + extent) * z, y: (origin.y + extent) * z)
        guard animated, bounds.width > 0, abs(z - zoom) > 0.0001 || hypot(to.x - canvas.contentOffset.x, to.y - canvas.contentOffset.y) > 0.5 else {
            canvas.setZoomScale(z, animated: false)
            updateContentSize()
            canvas.setContentOffset(clampedOffset(to), animated: false)
            if wasAnimating { endZoomAnimation() }
            refreshAll()
            return
        }
        let path = BoardZoomPath(fromZoom: zoom, fromOffset: canvas.contentOffset, toZoom: z, toOffset: to,
                                 side: 2 * extent, viewSize: bounds.size)
        zoomPath = path
        if !wasAnimating { surface.prepareForZoom() }
        InkSurfaceView.zooming = true
        zoomAnimator.run(duration: Self.zoomSeconds) { [self] p in
            canvas.setZoomScale(path.zoom(at: p), animated: false)
            updateContentSize()
            canvas.contentOffset = path.offset(at: p)
            #if DEBUG
            if Self.zoomLog.count < 600 {
                let c = BoardZoomPath.centre(of: canvas.contentOffset, zoom: zoom, viewSize: bounds.size)
                Self.zoomLog.append(String(format: "%.4f z%.5f c%.2f,%.2f", CACurrentMediaTime(), zoom, c.x - extent, c.y - extent))
            }
            #endif
        } completion: { [weak self] in
            self?.zoomPath = nil
            self?.endZoomAnimation()
        }
    }

    /// The board's animated zoom (`show(origin:zoom:animated:)`) and where it is going.
    private lazy var zoomAnimator = FrameAnimator()
    private var zoomPath: BoardZoomPath?

    /// The zoom the board comes to rest at: the running zoom animation's target, else the zoom on screen. Zoom
    /// steps count from it, so two quick taps on + go two steps.
    var restingZoom: CGFloat { zoomPath?.toZoom ?? zoom }

    #if DEBUG
    /// Test hook (`bzoomlog`): each zoom animation frame's zoom and the board point at the screen's centre.
    static var zoomLog: [String] = []
    /// Test hook: a slower board zoom animation (`-boardZoomSeconds 2`), so a touch lands inside it.
    static let zoomSeconds: TimeInterval = {
        let v = UserDefaults.standard.double(forKey: "boardZoomSeconds")
        return v > 0 ? v : NibMotion.zoom
    }()
    #else
    static let zoomSeconds = NibMotion.zoom
    #endif

    /// Stops a running zoom animation where it is. True when one was running.
    @discardableResult
    private func stopZoomAnimation() -> Bool {
        guard zoomAnimator.isRunning else { return false }
        zoomAnimator.cancel()
        zoomPath = nil
        return true
    }

    /// The zoom animation ended (finished, or a drag or a jump took over): full density, objects re-rendered sharp.
    private func endZoomAnimation() {
        InkSurfaceView.zooming = false
        InkSurfaceView.zoomEnded()
        updateInkCamera()
        refreshObjects(force: true)
        onViewportChanged?()
    }

    /// Centres board point `p` at zoom `z`.
    func center(on p: CGPoint, zoom z: CGFloat, animated: Bool = false) {
        let z = min(max(z, Self.minZoom), Self.maxZoom)
        show(origin: CGPoint(x: p.x - bounds.width / 2 / z, y: p.y - bounds.height / 2 / z), zoom: z, animated: animated)
    }

    /// Fits `rect` (board points) on screen with a margin, at most 100%.
    func fit(_ rect: CGRect, animated: Bool = true) {
        guard !rect.isNull, rect.width > 0 || rect.height > 0, bounds.width > 0 else {
            center(on: .zero, zoom: 1, animated: animated)
            return
        }
        let margin: CGFloat = 48
        let z = min((bounds.width - 2 * margin) / max(rect.width, 1), (bounds.height - 2 * margin) / max(rect.height, 1), 1)
        center(on: CGPoint(x: rect.midX, y: rect.midY), zoom: z, animated: animated)
    }

    /// Zooms about the screen centre (during a zoom animation, about the centre it is heading to).
    func zoom(to z: CGFloat, animated: Bool = true) {
        let c = zoomPath.map { CGPoint(x: $0.toCentre.x - extent, y: $0.toCentre.y - extent) }
            ?? board(CGPoint(x: bounds.midX, y: bounds.midY))
        center(on: c, zoom: z, animated: animated)
    }

    private func clampedOffset(_ o: CGPoint) -> CGPoint {
        let maxX = max(0, canvas.contentSize.width - bounds.width), maxY = max(0, canvas.contentSize.height - bounds.height)
        return CGPoint(x: min(max(0, o.x), maxX), y: min(max(0, o.y), maxY))
    }

    /// Board rect of everything on the board (ink and objects), or null when empty.
    var contentBounds: CGRect {
        var r = CGRect.null
        let d = ink.model.bounds
        if !d.isNull, !d.isEmpty { r = d.offsetBy(dx: -extent, dy: -extent) }
        for item in items {
            if let h = PageObjectEditing.header(of: item) { r = r.union(CGRect(h.frame)) }
        }
        return r
    }

    // MARK: Content

    /// The board's ink in board coordinates (search, minimap, Move to...). Copies of the model (copy on write); the
    /// shift by the extent is a transform on each stroke.
    var boardDrawing: NibDrawing {
        ink.model.transformed(using: CGAffineTransform(translationX: -extent, y: -extent))
    }

    /// Shows ink given in board coordinates (open, export).
    func setBoardDrawing(_ d: NibDrawing) {
        setDrawingQuietly(d.transformed(using: CGAffineTransform(translationX: extent, y: extent)), pageOpen: true)
    }

    /// Shows ink in content coordinates (previews, commits, undo).
    func setDrawingQuietly(_ d: NibDrawing, pageOpen: Bool = false) {
        ink.show(d, pageOpen: pageOpen)
    }

    /// Nib Ink's input takes the pen when the board takes ink and the tool draws, as on a page
    /// (`PageStackView.applyInkGesture`); Nib's eraser follows the touches when the eraser is the tool.
    private func applyInkGesture() {
        let inks = inkEnabled && overlayMode == .off
        inkInput.isEnabled = inks && engineStyle != nil
        applyScrollTouches(nibTakesPen: inks && (engineStyle != nil || nibErases), overlay: overlayMode != .off)
        hoverShadow.applySystemHover()
    }

    /// The canvas's own pan and pinch follow the page stack's rules while Nib takes the pen: the Pencil never scrolls
    /// or zooms, and one finger draws (two scroll) when fingers draw. With an object tool (the overlay takes input) one
    /// finger lassos when fingers draw, so two scroll, and the Pencil never scrolls. Otherwise (read only, the laser)
    /// the scroll view's own settings come back.
    private func applyScrollTouches(nibTakesPen: Bool, overlay: Bool) {
        let pan = canvas.panGestureRecognizer
        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        if nibTakesPen || overlay {
            let touches = fingerDraws ? 2 : 1
            if pan.minimumNumberOfTouches != touches { pan.minimumNumberOfTouches = touches }
            pan.allowedTouchTypes = direct
            #if !targetEnvironment(macCatalyst)
            canvas.pinchGestureRecognizer?.allowedTouchTypes = direct
            #endif
        } else {
            canvas.restoreScrollDefaults()
        }
    }

    /// The engine surface's camera: the host's bounds origin follows the content offset, so the surface (the whole
    /// content at this zoom) sits where the canvas's content is; the visible part in content points at the zoom.
    func updateInkCamera() {
        let o = canvas.contentOffset
        let hb = CGRect(origin: o, size: bounds.size)
        if inkHost.bounds != hb { inkHost.bounds = hb }
        let content = CGRect(origin: .zero, size: canvas.contentSize)
        if surface.frame != content { surface.frame = content }
        guard zoom > 0, bounds.width > 0 else { return }
        surface.setVisible(pageRect: CGRect(x: o.x / zoom, y: o.y / zoom, width: bounds.width / zoom, height: bounds.height / zoom),
                           scale: zoom)
    }

    /// The overlay covers the canvas's content at its zoom (page points are content points at 100%).
    func layoutOverlay() {
        let r = CGRect(origin: .zero, size: canvas.contentSize)
        if selectionOverlay.frame != r { selectionOverlay.frame = r }
        selectionOverlay.scale = zoom
        if canvas.subviews.last !== selectionOverlay { canvas.bringSubviewToFront(selectionOverlay) }
    }

    func setItems(_ new: [PageItem]) {
        items = new
        renderedRect = .null
        refreshObjects(force: true)
    }

    // MARK: Drawing the layers

    override func layoutSubviews() {
        super.layoutSubviews()
        updateContentSize()
        refreshAll()
    }

    func refreshAll() {
        updateInkCamera()
        layoutOverlay()
        refreshPattern()
        refreshObjects(force: false)
    }

    private func applyBackground() {
        backgroundColor = background.color.rgba.uiColor
        patternKey = ""
        refreshPattern()
        overrideUserInterfaceStyle = background.color.isDark ? .dark : .light
    }

    /// Spacing of the drawn pattern on screen: the board spacing doubled until it is at least 12 pt.
    var patternStep: CGFloat {
        var s = CGFloat(BoardBackground.spacing) * zoom
        while s < 12 { s *= 2 }
        return s
    }

    /// The pattern tile: `cells` x `cells` grid cells in a whole number of device pixels, so the
    /// tile repeats without seams and every dot or line lands on the same pixel phase. A cell is
    /// `size / cells` on screen, at most 0.05 px off the true spacing (a fractional tile left
    /// half and doubled dots at some zooms).
    private struct PatternTile { var size: CGFloat; var cells: Int }

    private func patternTileGeometry(step: CGFloat) -> PatternTile {
        let scale = max(1, traitCollection.displayScale)
        let cellPx = step * scale
        var best = PatternTile(size: max(1, cellPx.rounded()) / scale, cells: 1)
        var bestError = CGFloat.greatestFiniteMagnitude
        for k in 1...16 {
            let px = CGFloat(k) * cellPx
            let error = abs(px - px.rounded()) / CGFloat(k)
            if error < bestError - 0.001 {
                bestError = error
                best = PatternTile(size: px.rounded() / scale, cells: k)
            }
            if error < 0.02 { break }
        }
        return best
    }

    private func refreshPattern() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard background.pattern == .dots || background.pattern == .grid, bounds.width > 0 else {
            patternLayer.isHidden = true
            return
        }
        patternLayer.isHidden = false
        let step = patternStep
        let tile = patternTileGeometry(step: step)
        let key = "\(background.pattern.rawValue)-\(background.color.rawValue)-\(tile.size)-\(tile.cells)-\(traitCollection.displayScale)"
        if key != patternKey {
            patternKey = key
            patternLayer.backgroundColor = UIColor(patternImage: patternTile(tile, step: step)).cgColor
        }
        // Anchored at the board grid point at or before the screen's top-left corner (a whole number
        // of cells from the board origin, at this zoom's spacing), so the drawn dots stay on the
        // board's grid, and on whole pixels. Grid points sit half a cell into each tile cell.
        let boardStep = step / max(zoom, 0.0001)
        let visible = visibleBoardRect
        let g = CGPoint(x: (visible.minX / boardStep).rounded(.down) * boardStep,
                        y: (visible.minY / boardStep).rounded(.down) * boardStep)
        let s = screen(g)
        let cell = tile.size / CGFloat(tile.cells)
        let scale = max(1, traitCollection.displayScale)
        let x = ((s.x - cell / 2 - tile.size) * scale).rounded() / scale
        let y = ((s.y - cell / 2 - tile.size) * scale).rounded() / scale
        patternLayer.frame = CGRect(x: x, y: y, width: bounds.width - x + tile.size, height: bounds.height - y + tile.size)
    }

    private func patternTile(_ tile: PatternTile, step: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = max(1, traitCollection.displayScale)
        let color = background.color.patternRGBA.uiColor
        let cell = tile.size / CGFloat(tile.cells)
        let px = 1 / format.scale
        return UIGraphicsImageRenderer(size: CGSize(width: tile.size, height: tile.size), format: format).image { ctx in
            let c = ctx.cgContext
            c.setFillColor(color.cgColor)
            for i in 0..<tile.cells {
                // Centres snapped to the pixel grid so each dot renders the same.
                let centre = ((CGFloat(i) + 0.5) * cell / px).rounded() * px
                if background.pattern == .dots {
                    for j in 0..<tile.cells {
                        let cy = ((CGFloat(j) + 0.5) * cell / px).rounded() * px
                        let r: CGFloat = min(1.6, max(0.9, step / 18))
                        c.fillEllipse(in: CGRect(x: centre - r, y: cy - r, width: 2 * r, height: 2 * r))
                    }
                } else {
                    let w = max(px, (0.75 / px).rounded() * px)
                    c.fill(CGRect(x: 0, y: centre - w / 2, width: tile.size, height: w))
                    c.fill(CGRect(x: centre - w / 2, y: 0, width: w, height: tile.size))
                }
            }
        }
    }

    /// Object views follow the canvas with a transform; near-screen objects are re-rendered when a
    /// zoom ends or the screen leaves the rendered area.
    func refreshObjects(force: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let visible = visibleBoardRect
        if force || !renderedRect.contains(visible) {
            let area = visible.insetBy(dx: -visible.width * 0.5, dy: -visible.height * 0.5)
            renderedRect = area
            renderScale = min(max(zoom, 0.2), 3)
            let near = items.filter { item in
                guard let h = PageObjectEditing.header(of: item) else { return false }
                return CGRect(h.frame).insetBy(dx: -40, dy: -40).intersects(area)
            }
            objectsLayer.transform = .identity
            objectsLayer.frame = .zero
            // Drawn in content coordinates (board + extent), the objects controller's page points.
            let e = Double(extent)
            objectsLayer.update(near.map { BoardItems.offset($0, dx: e, dy: e) }, scale: renderScale, assetRoot: assetRoot)
        }
        let o = screen(CGPoint(x: -extent, y: -extent))
        objectsLayer.transform = CGAffineTransform(scaleX: zoom / renderScale, y: zoom / renderScale)
        objectsLayer.center = o
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas.zoomView }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        refreshAll()
        onViewportChanged?()
        let o = scrollView.contentOffset, maxX = scrollView.contentSize.width - bounds.width
        let maxY = scrollView.contentSize.height - bounds.height
        if scrollView.isDragging, o.x <= 0 || o.y <= 0 || o.x >= maxX - 1 || o.y >= maxY - 1 { onReachedLimit?() }
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        // A pinch takes over from a zoom animation where it is; the pinch's own end re-renders.
        stopZoomAnimation()
        // The surface keeps its drawable while the zoom runs (`InkSurfaceView.zooming`), as on pages.
        surface.prepareForZoom()
        InkSurfaceView.zooming = true
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateContentSize()
        updateInkCamera()
        layoutOverlay()
        refreshPattern()
        refreshObjects(force: false)
        onViewportChanged?()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        InkSurfaceView.zooming = false
        InkSurfaceView.zoomEnded()
        updateInkCamera()
        refreshObjects(force: true)
        onViewportChanged?()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        WorkScheduler.shared.scrolling(true)
        // A drag takes over from a zoom animation where it is.
        if stopZoomAnimation() { endZoomAnimation() }
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { WorkScheduler.shared.scrolling(false); refreshObjects(force: false); InkSurfaceView.rebalance() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        WorkScheduler.shared.scrolling(false)
        refreshObjects(force: false)
        InkSurfaceView.rebalance()
    }

    // MARK: Rendering (thumbnails, minimap, export)

    /// An image of `rect` (board points) at `scale` points per board point: background, objects, ink. `drawing` (board
    /// points) instead of the board's own ink.
    func render(_ rect: CGRect, scale: CGFloat, pattern: Bool = true, drawing: NibDrawing? = nil) -> UIImage {
        let size = CGSize(width: max(1, rect.width * scale), height: max(1, rect.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // The strokes as vectors (`EngineInk.drawVector`, as page thumbnails and export); the board's own ink is in
        // content points, so its rect moves by the extent.
        let inkImage = drawing.map { Self.inkImage($0.strokes, rect: rect, scale: scale) }
            ?? Self.inkImage(ink.model.strokes, rect: rect.offsetBy(dx: extent, dy: extent), scale: scale)
        let bg = background
        let items = self.items
        let root = assetRoot
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let c = ctx.cgContext
            c.setFillColor(bg.color.rgba.uiColor.cgColor)
            c.fill(CGRect(origin: .zero, size: size))
            if pattern, bg.pattern == .dots || bg.pattern == .grid {
                var step = CGFloat(BoardBackground.spacing) * scale
                while step < 6 { step *= 2 }
                c.setFillColor(bg.color.patternRGBA.uiColor.cgColor)
                let startX = (rect.minX * scale / step).rounded(.down) * step - rect.minX * scale
                let startY = (rect.minY * scale / step).rounded(.down) * step - rect.minY * scale
                var y = startY
                while y <= size.height {
                    var x = startX
                    while x <= size.width {
                        if bg.pattern == .dots {
                            c.fillEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
                        } else {
                            c.fill(CGRect(x: x, y: 0, width: 0.5, height: size.height))
                        }
                        x += step
                    }
                    if bg.pattern == .grid { c.fill(CGRect(x: 0, y: y, width: size.width, height: 0.5)) }
                    y += step
                }
            }
            PageObjectsRenderer.draw(items, in: c, scale: scale, offset: rect.origin, assetRoot: root)
            if let inkImage { UIImage(cgImage: inkImage).draw(in: CGRect(origin: .zero, size: size)) }
        }
    }
}

extension BoardCanvasView {
    /// `strokes` (in `rect`'s points) as one image of `rect.size * scale` pixels, sRGB, transparent where there is no
    /// ink: the strokes as vectors, as `EngineInk.image` draws engine strokes, with no PencilKit step.
    static func inkImage(_ strokes: [EngineStroke], rect: CGRect, scale: CGFloat) -> CGImage? {
        let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
        guard !strokes.isEmpty, w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let visible = strokes.filter { $0.bounds.intersects(rect) }
        guard !visible.isEmpty else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        EngineInk.drawVector(visible, in: ctx)
        return ctx.makeImage()
    }
}

/// The board's canvas: a plain scroll view that scrolls and zooms the board and hosts
/// Nib's recognisers (ink input, eraser touches, hover). `zoomView` is the content square the scroll view scales; it
/// draws nothing (the layers under the canvas follow its offset and zoom). Ink undo on a board is the board document's
/// (`BoardObjectsDocument.apply`, one step per stroke or erase gesture); undo and redo asked of the canvas's undo
/// manager (keyboard, three-finger swipe) go to the board through `sink`.
/// The board canvas's own undo manager (the responder chain's): undo and redo asked of it (keyboard, Edit menu,
/// three-finger swipe) go to the board's stack.
final class ForwardingUndoManager: UndoManager {
    weak var forward: UndoManager?
    override func undo() { forward?.undo() }
    override func redo() { forward?.redo() }
    override var canUndo: Bool { forward?.canUndo ?? false }
    override var canRedo: Bool { forward?.canRedo ?? false }
}

final class BoardInkCanvas: UIScrollView {
    let sink = ForwardingUndoManager()
    override var undoManager: UndoManager? { sink }
    let zoomView = UIView()
    private var scrollDefaults: (touches: Int, pan: [NSNumber], pinch: [NSNumber]?)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        zoomView.isUserInteractionEnabled = false
        zoomView.backgroundColor = .clear
        addSubview(zoomView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Remembers the scroll view's own pan and pinch settings (after the zoom range is set, so the pinch exists).
    func saveScrollDefaults() {
        scrollDefaults = (panGestureRecognizer.minimumNumberOfTouches, panGestureRecognizer.allowedTouchTypes,
                          pinchGestureRecognizer?.allowedTouchTypes)
    }

    /// Puts the scroll view's own pan and pinch settings back.
    func restoreScrollDefaults() {
        guard let d = scrollDefaults else { return }
        if panGestureRecognizer.minimumNumberOfTouches != d.touches { panGestureRecognizer.minimumNumberOfTouches = d.touches }
        panGestureRecognizer.allowedTouchTypes = d.pan
        if let p = d.pinch { pinchGestureRecognizer?.allowedTouchTypes = p }
    }
}

// MARK: Mac pointer gestures (MacPointerEvents)

extension BoardCanvasView: PointerZoomTarget {
    var pointerView: UIView { self }

    /// The board point at the view's top-left once a running zoom animation lands (else the one on screen), so
    /// quick zoom events add up from where the board is going.
    private var restingOrigin: CGPoint {
        guard let path = zoomPath, path.toZoom > 0 else { return board(.zero) }
        return CGPoint(x: path.toOffset.x / path.toZoom - extent, y: path.toOffset.y / path.toZoom - extent)
    }

    /// Command-scroll or Option-scroll: on the board's animated zoom, keeping the board point under the pointer.
    func pointerZoom(by factor: CGFloat, at point: CGPoint) {
        let from = restingZoom
        let to = min(max(from * factor, Self.minZoom), Self.maxZoom)
        guard abs(to - from) > from * 0.0005 else { return }
        show(origin: PointerZoom.origin(keeping: point, origin: restingOrigin, from: from, to: to), zoom: to, animated: true)
    }

    /// Two-finger double tap: in to 100 % at the pointer, at 100 % out to the board's content (`PointerZoom`).
    func smartZoom(at point: CGPoint) {
        let content = contentBounds
        var fitZoom: CGFloat?
        if !content.isNull, content.width > 0 || content.height > 0, bounds.width > 0 {
            let margin: CGFloat = 48  // as `fit`
            fitZoom = min((bounds.width - 2 * margin) / max(content.width, 1), (bounds.height - 2 * margin) / max(content.height, 1), 1)
        }
        let from = restingZoom
        let next = PointerZoom.boardSmartZoom(zoom: from, fitZoom: fitZoom)
        if next.atPointer {
            show(origin: PointerZoom.origin(keeping: point, origin: restingOrigin, from: from, to: next.zoom), zoom: next.zoom,
                 animated: true)
        } else {
            fit(content)
        }
    }

    func wheelNotch(delta: CGFloat, at time: TimeInterval) -> Bool { false }
}
