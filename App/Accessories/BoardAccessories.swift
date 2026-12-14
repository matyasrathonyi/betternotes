import UIKit
import SwiftUI
import NibInkFile
import NibFormat
import NibEditing
import NibStore
import NibStroke
import NibInk

/// Zoom Window, Ruler and Time Keeper on whiteboards. The board tool row keeps its
/// Accessories button, and all three are live, with the notebook's rules:
/// opening the zoom window picks the Writing tool and puts away the sidebar, ruler and time keeper.
/// The ruler and the time keeper are the notebook's controllers (`AccessoryHost`); the zoom window
/// is `BoardZoomWindow`, the notebook's pane and box over the board's one canvas.
final class BoardAccessories {
    private weak var board: WhiteboardViewController?
    private(set) lazy var zoom = BoardZoomWindow(board: board)
    private(set) lazy var ruler = RulerController(host: board)
    private(set) lazy var timeKeeper = TimeKeeperController(host: board)
    private var zoomBuilt = false, rulerBuilt = false, timeKeeperBuilt = false

    init(board: WhiteboardViewController) {
        self.board = board
    }

    /// Hook (WhiteboardViewController.viewDidLoad): gives the accessory rows and buttons their actions.
    func install() {
        guard let board else { return }
        board.topBar.setAccessoryAction({ [weak self] in self?.toggleZoomWindow() }, for: .zoomWindow)
        board.topBar.setAccessoryAction({ [weak self] in self?.toggleRuler() }, for: .ruler)
        board.topBar.setAccessoryAction({ [weak self] in self?.toggleTimeKeeper() }, for: .timeKeeper)
        applyDebugArguments()
    }

    var isZoomWindowOpen: Bool { zoomBuilt && zoom.isOpen }
    var isRulerShown: Bool { rulerBuilt && ruler.isShown }
    var isTimeKeeperShown: Bool { timeKeeperBuilt && timeKeeper.isShown }

    func toggleZoomWindow() {
        if isZoomWindowOpen { zoom.close() } else { openZoomWindow() }
    }

    func openZoomWindow(around point: CGPoint? = nil) {
        // No ink input: the zoom window is a pane to write in, so it never opens.
        guard let board, board.isWritable, !board.isViewOnly, board.current != nil, InkInputMode.allowsInk else { return }
        if isRulerShown { ruler.hide() }
        if isTimeKeeperShown { timeKeeper.hide() }
        if board.isSidebarShown { board.setSidebar(shown: false) }
        if board.topBar.activeItem != nil || ![.pen, .pencil, .highlighter].contains(board.tools.tool) {
            board.toolRowTapped(.writing)
        }
        zoomBuilt = true
        zoom.open(around: point)
    }

    func toggleRuler() {
        rulerBuilt = true
        if ruler.isShown { ruler.hide() } else {
            // No ink input: the ruler is a straight edge to draw along, so it never shows.
            guard InkInputMode.allowsInk else { return }
            if isZoomWindowOpen { zoom.close() }
            ruler.show()
        }
    }

    func toggleTimeKeeper() {
        timeKeeperBuilt = true
        if timeKeeper.isShown { timeKeeper.hide() } else { timeKeeper.show() }
    }

    /// DEBUG: `-NibAccessory zoom|zoomInk|zoomTemplate|ruler|ruler30|rulerMenu|timer|zoomOptions` on a board scene.
    private func applyDebugArguments() {
        #if DEBUG
        guard let accessory = UserDefaults.standard.string(forKey: "NibAccessory") else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let board = self?.board else { return }
                if board.current != nil, board.boardView.bounds.width > 0 { break }
            }
            try? await Task.sleep(for: .milliseconds(600))
            guard let self else { return }
            switch accessory {
            case "zoom": openZoomWindow()
            case "zoomInk":
                // The box on the board's first stroke, so the pane shows ink.
                let b = board?.doc.committedInk.strokes.first?.bounds
                openZoomWindow(around: b.map { CGPoint(x: $0.minX + 8, y: $0.midY) })
            case "zoomTemplate":
                // The box over the sample template's Doing column (pattern, text, notes).
                if let e = board?.boardView.extent { openZoomWindow(around: CGPoint(x: e + 470, y: e + 150)) }
            case "zoomOptions":
                openZoomWindow()
                try? await Task.sleep(for: .milliseconds(400))
                zoom.showOptionsForScene()
            case "ruler": toggleRuler()
            case "ruler30":
                UserDefaults.standard.set(30.0, forKey: "ruler.angle")
                toggleRuler()
            case "rulerMenu":
                UserDefaults.standard.set(0.0, forKey: "ruler.angle")
                toggleRuler()
                try? await Task.sleep(for: .milliseconds(400))
                ruler.showMenuForScene()
            case "timer": toggleTimeKeeper()
            default: break
            }
        }
        #endif
    }
}

// MARK: The board as the ruler's and time keeper's host

extension WhiteboardViewController: AccessoryHost {
    var accessoryRootView: UIView { view }
    var accessoryTopBar: UIView { topBar }
    var accessoryChromeStyle: UIUserInterfaceStyle { chromeStyle }
    func accessoryPresent(_ controller: UIViewController) { presentOnTop(controller) }
    var rulerSurface: UIView { boardView }
    var rulerScrollView: UIScrollView { boardView.canvas }
    /// Board points are page points: the ruler counts board centimetres at the board's zoom.
    var rulerScale: CGFloat { boardView.zoom }
    var rulerFingerDraws: Bool { tools.fingerDraws }

    func rulerInkStyle() -> RulerController.InkStyle? {
        // Tape strokes become tape strips (BoardObjects.swift), which a ruler line would skip.
        guard isWritable, !isViewOnly, !laser.isActive, boardView.inkEnabled, boardView.overlayMode == .off,
              tools.tool != .tape, let engine = boardView.engineStyle else { return nil }
        // The line is a Nib Ink stroke, at the reference page's widths as a stroke on the
        // board is (FORMAT.md section 10).
        return RulerController.InkStyle(engine: engine)
    }

    /// The line goes on the board as one "Ink" step, like a stroke drawn there.
    func rulerCommitLine(from a: CGPoint, to b: CGPoint, in view: UIView, style: RulerController.InkStyle) {
        guard let id = currentPageID else { return }
        let canvas = boardView.canvas
        let z = max(boardView.zoom, 0.0001)
        func content(_ p: CGPoint) -> CGPoint {
            let s = view.convert(p, to: boardView)
            return CGPoint(x: (s.x + canvas.contentOffset.x) / z, y: (s.y + canvas.contentOffset.y) / z)
        }
        // A Nib Ink line (the board holds only Nib Ink), added to the board's model.
        let line = RulerLine.engineStroke(from: content(a), to: content(b), style: style.engine)
        _ = doc.commitInk(doc.committedInk.appending(line), id: id, actionName: "Ink")
    }
}

// MARK: Zoom Window on a board

/// The notebook's zoom window (ZoomWindow.swift: `ZoomPaneView`, `ZoomBoxView`, `ZoomBox`) over a
/// board. The board is one large canvas, so the pane is a second canvas over the same content
/// coordinates at the pane's magnification; its ink is the board's committed ink, and each finished
/// stroke or erase gesture is committed through the board's document (one undo step, saved like a stroke).
///
/// Ink: the pane draws as the board does. The board's model (`NibDrawing`) shows on
/// the pane's own Nib Ink surface (`BoardInkLayer`, in `inkHost`, whose bounds follow the pane canvas's content offset),
/// Nib Ink's input takes the pen for every tool, Nib's three erasers erase in it, and Nib's hover and tool shadow show
/// over it. The pane's canvas (`PageCanvasView`: page points are content points here) holds no ink and never draws (its
/// PencilKit gesture stays off).
/// The box works in board content points; the margins start at the sides of the board on screen.
/// Behind the pane's ink, `BoardZoomBackdrop` draws
/// the board's colour, its dot or square grid and every object under the box (text, shapes, sticky
/// notes, images), redrawn only when the box moves or the board changes.
final class BoardZoomWindow: NSObject, HoverShadowHost {
    private weak var board: WhiteboardViewController?
    private let boxView = ZoomBoxView()
    private let pane = ZoomPaneView()
    /// The pane's input view: the plain page canvas, its bounds origin the pane's offset in the board's
    /// content at the pane's scale (no PencilKit canvas in the pane).
    private let canvas = PageCanvasView()
    /// The board's content at the pane's scale (the surface's frame).
    private var paneContentSize: CGSize = .zero
    private let backdrop = BoardZoomBackdrop()
    /// Holds the Nib Ink surface in the pane canvas's content coordinates (its bounds origin follows the content
    /// offset), under the canvas, as `BoardCanvasView` holds the board's.
    private let inkHost = UIView()
    private let surface = InkSurfaceView()
    private lazy var ink = BoardInkLayer(surface: surface)
    /// The pane takes ink now (set by `syncInput`).
    private var paneTakesInk = false
    /// The eraser gesture in the pane (its `BoardInkLayer.Erase` is nil when the pane had no strokes).
    private var paneErase: BoardErase?
    private var paneEraseCache: StrokeErasing.Session?
    private(set) var isOpen = false
    private var boardID: String?
    private var box: ZoomBox?
    private var observations: [NSKeyValueObservation] = []
    private var undoObservers: [NSObjectProtocol] = []
    private var syncedRevision: UInt64 = .max
    private var dragStart: CGRect = .zero
    private var marginDragStart: CGFloat = 0
    private var heightDragStart: CGFloat = 0
    private var paneScale: CGFloat = 0
    private var side: CGFloat = 0

    init(board: WhiteboardViewController?) {
        self.board = board
        super.init()
        canvas.accessibilityIdentifier = "zoomWindow.canvas"
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        backdrop.isUserInteractionEnabled = false
        backdrop.accessibilityIdentifier = "zoomWindow.backdrop"
        inkHost.isUserInteractionEnabled = false
        inkHost.clipsToBounds = true
        inkHost.addSubview(surface)
        // The highlighter's multiply layer right under the ink layer, over the backdrop (as on the board).
        inkHost.layer.insertSublayer(surface.highlightLayer, below: surface.layer)
        pane.canvasArea.addSubview(backdrop)
        pane.canvasArea.addSubview(inkHost)
        pane.canvasArea.addSubview(canvas)
        pane.canvasArea.accessibilityIdentifier = "zoomWindow.area"
        pane.canvasArea.hoverHost = self
        connectEngine()
        pane.canvasArea.willHitTest = { [weak self] in self?.syncInput() }
        pane.onIndent = { [weak self] in self?.change { $0.indent() } }
        pane.onOutdent = { [weak self] in self?.change { $0.outdent() } }
        pane.onLeft = { [weak self] in self?.change { $0.moveLeft() } }
        pane.onRight = { [weak self] in self?.change { $0.moveRight() } }
        pane.onReturn = { [weak self] in self?.change { $0.newLine() } }
        pane.onClose = { [weak self] in self?.close() }
        pane.onMore = { [weak self] anchor in self?.showOptions(from: anchor) }
        pane.onLayout = { [weak self] in self?.paneDidLayout() }
        pane.onGrabber = { [weak self] g in self?.grabberPanned(g) }
        pane.onMarginHandle = { [weak self] g, left in self?.marginPanned(g, left: left) }
        boxView.onPan = { [weak self] g in self?.boxPanned(g) }
        boxView.onResize = { [weak self] g in self?.resizePanned(g) }
    }

    private var boardView: BoardCanvasView? { board?.boardView }

    /// `Zoom Window Return Height` on a board: the stored height, else one box height (boards
    /// have no ruled lines).
    private static var returnHeight: CGFloat? {
        ZoomWindowSettings.returnHeightEnabled ? ZoomWindowSettings.storedHeight.map { CGFloat($0) } : nil
    }

    // MARK: Open and close

    /// Opens near the top left of the board on screen, as the notebook's opens on the page, or
    /// around `point` (content points).
    func open(around point: CGPoint? = nil) {
        guard let board, let bv = boardView, let current = board.current else { return }
        let view = board.view!
        if pane.superview == nil {
            pane.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                pane.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            view.insertSubview(boxView, aboveSubview: bv)
        }
        pane.isHidden = false
        boxView.isHidden = false
        view.layoutIfNeeded()
        side = 2 * bv.extent
        pane.canvasArea.backgroundColor = bv.background.color.rgba.uiColor
        canvas.overrideUserInterfaceStyle = bv.overrideUserInterfaceStyle
        let area = pane.canvasArea.bounds.size
        let aspect = area.width > 0 ? area.height / area.width : 0.2
        let z = max(bv.zoom, 0.01)
        let width = max(ZoomBox.minWidth, area.width / ZoomWindowController.defaultMagnification / z)
        let visible = visibleContent()
        let inset = 24 / z
        let origin = point.map { CGPoint(x: $0.x - width * ZoomBox.advanceLead, y: $0.y - width * aspect / 2) }
            ?? CGPoint(x: visible.minX + inset, y: visible.minY + visible.height * 0.2)
        var b = ZoomBox(pageSize: CGSize(width: side, height: side),
                        frame: CGRect(origin: origin, size: CGSize(width: width, height: width * aspect)),
                        leftMargin: visible.minX + inset, rightMargin: side - (visible.maxX - inset),
                        returnHeight: Self.returnHeight)
        b.clamp()
        box = b
        boardID = current.id
        paneScale = 0
        syncedRevision = .max
        if !isOpen {
            isOpen = true
            observe()
        }
        applyBox(reloadScale: true)
        syncFromBoard()
        revealBox(animated: false)
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        observations.forEach { $0.invalidate() }
        observations = []
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        undoObservers = []
        pane.isHidden = true
        boxView.isHidden = true
        // A stroke or erase still under the pen is dropped (its gesture ends with the pane closed and commits nothing).
        paneErase = nil
        paneEraseCache = nil
        paneTakesInk = false
        canvas.inkInput.isEnabled = false
        ink.dropLive()
        ink.show(NibDrawing())
        boardID = nil
        box = nil
    }

    /// The board on screen above the pane, in content points.
    private func visibleContent() -> CGRect {
        guard let board, let bv = boardView else { return .zero }
        let z = max(bv.zoom, 0.0001)
        let o = bv.canvas.contentOffset
        let paneTop = board.view.convert(pane.frame, to: bv).minY
        let height = max(80, min(bv.bounds.height, paneTop))
        return CGRect(x: o.x / z, y: o.y / z, width: bv.bounds.width / z, height: height / z)
    }

    /// Follows the board (scroll, zoom, rotation) and its ink (strokes on the board, undo, redo).
    private func observe() {
        guard let board, let bv = boardView else { return }
        let scroll = bv.canvas
        observations = [
            scroll.observe(\.contentOffset, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.layoutBox() } },
            scroll.observe(\.zoomScale, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.layoutBox() } },
            bv.observe(\.bounds, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.layoutBox() } },
        ]
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            let undoes = name != .NSUndoManagerDidCloseUndoGroup
            undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: board.ownUndo,
                                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // An undo or redo during an erase gesture in the pane wins: the gesture is dropped, not committed
                    // over the undone ink.
                    if undoes { self?.dropEraseInProgress() }
                    self?.syncFromBoard()
                }
            })
        }
    }

    // MARK: Board and pane

    /// Pulls the board's committed ink into the pane when it changed (a stroke on the board, undo).
    /// Never while the pen is down in the pane. Closes when another board is on screen.
    /// The pen or the eraser is down in the pane (Nib Ink's stroke or Nib's eraser).
    private var isPaneBusy: Bool { canvas.inkInput.builder != nil || surface.isDrawing || paneErase != nil }

    private func syncFromBoard() {
        guard isOpen, !isPaneBusy, let board else { return }
        guard board.current?.id == boardID, let id = board.currentPageID else { return close() }
        updateBackdrop()  // objects can change without the ink's revision
        let revision = board.doc.revision(of: id)
        guard revision != syncedRevision else { return }
        let opening = syncedRevision == .max
        syncedRevision = revision
        // The board's model itself (the same arrays, copy on write).
        ink.show(board.doc.committedInk, pageOpen: opening)
        updateBackdrop()
    }

    /// The board's paper, pattern and objects under the box, at the pane's scale.
    private func updateBackdrop() {
        guard isOpen, let bv = boardView, let box else { return }
        let area = pane.canvasArea.bounds
        if backdrop.frame != area { backdrop.frame = area }
        // Box frames are canvas content points; board points are those less the extent.
        let origin = CGPoint(x: box.frame.minX - bv.extent, y: box.frame.minY - bv.extent)
        let region = CGRect(origin: origin, size: box.frame.size)
        backdrop.update(BoardZoomBackdrop.Content(region: region, background: bv.background,
                                                  items: bv.items.filter { item in
                                                      BoardItems.frame(item).map { $0.intersects(region.insetBy(dx: -40, dy: -40)) } ?? false
                                                  }, assetRoot: bv.assetRoot))
    }

    private func applyBox(reloadScale: Bool) {
        guard isOpen, let box else { return }
        let area = pane.canvasArea.bounds
        guard area.width > 0 else { return }
        let k = area.width / box.frame.width
        if canvas.frame != area { canvas.frame = area }
        if reloadScale || abs(k - paneScale) > 0.0001 {
            paneScale = k
            canvas.hoverShadow.hide()   // the dot's size belongs to the old scale
            canvas.pin(zoom: k)
            paneContentSize = CGSize(width: side * k, height: side * k)
        }
        canvas.contentOffset = CGPoint(x: box.frame.minX * k, y: box.frame.minY * k)
        canvas.onScreenInSlot = canvas.frame
        updateInkCamera()
        updateBackdrop()
        updateMarginHandles()
        layoutBox()
    }

    private func paneDidLayout() {
        guard isOpen, var b = box else { return }
        let area = pane.canvasArea.bounds
        guard area.width > 0 else { return }
        let aspect = area.height / area.width
        if abs(b.frame.height - b.frame.width * aspect) > 0.01 {
            b.setAspect(aspect)
            box = b
        }
        applyBox(reloadScale: abs(area.width / b.frame.width - paneScale) > 0.0001)
    }

    /// The box on screen, in the board controller's view.
    private func boxRectInView() -> CGRect? {
        guard let board, let bv = boardView, let box else { return nil }
        let z = bv.zoom, o = bv.canvas.contentOffset
        let r = CGRect(x: box.frame.minX * z - o.x, y: box.frame.minY * z - o.y,
                       width: box.frame.width * z, height: box.frame.height * z)
        return bv.convert(r, to: board.view)
    }

    private func layoutBox() {
        guard isOpen, let r = boxRectInView() else {
            boxView.isHidden = true
            return
        }
        boxView.isHidden = false
        boxView.frame = r
    }

    /// Scrolls the board so the box is between the floating capsules and the pane.
    private func revealBox(animated: Bool) {
        guard let board, let bv = boardView, let r = boxRectInView() else { return }
        let inBoard = board.view.convert(r, to: bv)
        let top: CGFloat = 68
        let bottom = board.view.convert(pane.frame, to: bv).minY - 16
        var dy: CGFloat = 0
        if inBoard.maxY > bottom { dy = inBoard.maxY - bottom }
        if inBoard.minY - dy < top { dy = inBoard.minY - top }
        var dx: CGFloat = 0
        if inBoard.maxX > bv.bounds.width - 16 { dx = inBoard.maxX - bv.bounds.width + 16 }
        if inBoard.minX - dx < 16 { dx = inBoard.minX - 16 }
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return }
        let scroll = bv.canvas
        var o = scroll.contentOffset
        o.x = min(max(o.x + dx, 0), max(0, scroll.contentSize.width - scroll.bounds.width))
        o.y = min(max(o.y + dy, 0), max(0, scroll.contentSize.height - scroll.bounds.height))
        scroll.setContentOffset(o, animated: animated)
    }

    private func change(_ edit: (inout ZoomBox) -> Void) {
        guard var b = box else { return }
        edit(&b)
        box = b
        applyBox(reloadScale: false)
        revealBox(animated: true)
    }

    // MARK: Writing in the pane

    /// The Nib Ink surface's camera: the host covers the canvas and its bounds origin follows the content offset, so
    /// the surface (the whole content at the pane's scale) sits where the canvas's content is.
    private func updateInkCamera() {
        let k = paneScale
        guard k > 0 else { return }
        if inkHost.frame != canvas.frame { inkHost.frame = canvas.frame }
        let o = canvas.contentOffset
        let hb = CGRect(origin: o, size: canvas.bounds.size)
        if inkHost.bounds != hb { inkHost.bounds = hb }
        let content = CGRect(origin: .zero, size: paneContentSize)
        if surface.frame != content { surface.frame = content }
        surface.setVisible(pageRect: CGRect(x: o.x / k, y: o.y / k, width: canvas.bounds.width / k,
                                            height: canvas.bounds.height / k), scale: k)
    }

    /// Before a touch reaches the pane: the board's tool and input rules.
    private func syncInput() {
        guard isOpen, let board, let bv = boardView else { return }
        let tools = board.tools
        #if targetEnvironment(macCatalyst)
        let fingers = true
        #else
        let fingers = tools.fingerDraws
        #endif
        canvas.pencilOnly = !fingers
        let input = canvas.inkInput
        input.fingerDraws = fingers
        input.usesPrediction = tools.reducesLatency(.pen)
        // A board has no page width: engine widths are the reference page's, as on the board (FORMAT.md section 10).
        input.fixedPageWidth = InkEngine.referencePageWidth
        // Tape makes strips on the board only (the pane never took tape).
        let inks = board.isWritable && !board.isViewOnly && !board.laser.isActive && bv.inkEnabled
            && bv.overlayMode == .off && tools.tool != .tape
        paneTakesInk = inks
        // As on the board (`BoardCanvasView.applyInkGesture`): Nib Ink's input for an engine tool, Nib's eraser for every
        // eraser mode.
        let engine = inks && bv.engineStyle != nil
        if input.isEnabled != engine { input.isEnabled = engine }
        if !isPaneBusy { syncFromBoard() }
    }

    /// Auto Advance (Settings > Document Editing > Zoom Window, on by default).
    private func autoAdvance(afterStrokeEndingAt maxX: CGFloat) {
        guard EditorPreferences.current.zoomWindowAutoAdvance, var b = box else { return }
        if b.advance(afterStrokeEndingAt: maxX) {
            box = b
            applyBox(reloadScale: false)
            revealBox(animated: true)
        }
    }

    // MARK: Nib Ink in the pane

    /// Wires the pane canvas's Nib Ink input to its surface and to the board's document.
    private func connectEngine() {
        let input = canvas.inkInput
        input.styleProvider = { [weak self] in self?.boardView?.engineStyle }
        input.onLive = { [weak self] builder, newest in
            guard let self, builder.style.color.a > 0 else { return }
            surface.strokeChanged(builder, newestTouch: newest)
        }
        canvas.onPencilHover = { [weak self] near in
            guard let self, !near || canvas.inkInput.isEnabled else { return }
            surface.pencilHover(near)
        }
        canvas.onEraserTouches = { [weak self] phase, points in self?.paneEraserTouches(phase, points) }
        input.onFinish = { [weak self] stroke in
            guard let self else { return }
            surface.strokeEnded(stroke)
            commitPaneStroke(stroke)
        }
    }

    /// A finished Nib Ink stroke in the pane: the pane's surface keeps it and it lands on the board as one "Ink" step
    /// (the board shows it).
    private func commitPaneStroke(_ stroke: EngineStroke?) {
        guard let stroke, !stroke.points.isEmpty, isOpen, paneTakesInk, let board, board.current?.id == boardID,
              let id = board.currentPageID else {
            if stroke != nil { ink.dropLive() }
            return
        }
        let date = Date()
        ink.append(stroke, createdAt: date)
        guard board.doc.commitInk(board.doc.committedInk.appending(stroke, createdAt: date), id: id, actionName: "Ink") else {
            // The board did not take it (read only): the pane shows the board again.
            syncedRevision = .max - 1
            syncFromBoard()
            return
        }
        syncedRevision = board.doc.revision(of: id)
        autoAdvance(afterStrokeEndingAt: stroke.bounds.maxX)
    }

    /// The eraser's radius in content points in the pane: its size on screen at the pane's magnification.
    private var paneEraserRadius: Double {
        (board?.tools ?? ToolState()).eraserRadius(screenScale: Double(paneScale > 0 ? paneScale : 1))
    }

    /// Eraser touches in the pane (content points): Nib's circle, every mode, as on the board. The pane shows the result at once; the board's document takes the gesture at the lift as
    /// one "Erase" step and the board shows it.
    private func paneEraserTouches(_ phase: UITouch.Phase, _ points: [CGPoint]) {
        guard isOpen, paneTakesInk, let board, board.tools.tool == .eraser, board.current?.id == boardID,
              let id = board.currentPageID else {
            if phase == .ended || phase == .cancelled { paneErase = nil }
            return
        }
        switch phase {
        case .began:
            syncFromBoard()
            var e = ink.beginErase(cached: paneEraseCache)
            paneEraseCache = nil
            e?.last = points.last
            paneErase = BoardErase(ink: e)
            erasePane(along: points)
        case .moved:
            erasePane(along: points)
        case .ended:
            erasePane(along: points)
            guard let e = paneErase else { return }
            paneErase = nil
            paneEraseCache = e.ink?.session
            if e.ink?.changed == true {
                if board.doc.commitInk(ink.model, id: id, actionName: "Erase") {
                    syncedRevision = board.doc.revision(of: id)
                } else {
                    syncedRevision = .max - 1
                    syncFromBoard()
                }
            }
            // Auto-Deselect: back to the tool before the eraser, as on the board.
            var t = board.tools
            if t.finishedErasing() { DispatchQueue.main.async { [weak board] in board?.apply(t) } }
        default:
            dropEraseInProgress()
        }
    }

    /// An erase gesture in the pane that will not be committed: the pane shows what it had before it.
    private func dropEraseInProgress() {
        guard let e = paneErase else { return }
        paneErase = nil
        if let i = e.ink { ink.cancelErase(i) }
    }

    private func erasePane(along points: [CGPoint]) {
        guard var e = paneErase, !points.isEmpty, let tools = board?.tools else { return }
        paneErase = nil
        defer { paneErase = e }
        let rule = EraserRule(tools)
        let radius = paneEraserRadius
        if var i = e.ink {
            e.ink = nil
            ink.erase(&i, along: points, radius: radius, mode: EngineInkLayer.eraseMode(tools), erases: { rule.takes($0) })
            e.ink = i
        }
    }

    // MARK: Hover shadow (the pane's writing area asks here, `ZoomCanvasArea`)

    /// The board's tool look, with the eraser's ring sized for the pane's magnification.
    var hoverShadowLook: HoverShadow.Look? {
        guard let board else { return nil }
        return EditorViewController.hoverShadowLook(board.tools, eraserRadius: paneEraserRadius, engineLook: board.boardHoverLook)
    }

    var toolShadowSilhouette: ToolSilhouette? { board?.toolShadowSilhouette }

    #if DEBUG
    /// `debug.cmd zoompane?` on a board: the pane's engine strokes on its surface (`psurface`), and which input takes
    /// the pen (`pnib`). `pcanvas` and `ppk` are 0: the pane has no PencilKit canvas.
    var debugState: String {
        guard isOpen else { return "open=0" }
        return "open=1;psurface=\(ink.model.count);pcanvas=0"
            + ";pnib=\(canvas.inkInput.isEnabled ? 1 : 0);ppk=0"
    }
    #endif

    // MARK: Box and pane gestures

    private var screenScale: CGFloat { max(0.01, boardView?.zoom ?? 1) }

    private func boxPanned(_ g: UIPanGestureRecognizer) {
        guard var b = box, let host = board?.view else { return }
        switch g.state {
        case .began: dragStart = b.frame
        case .changed, .ended:
            let t = g.translation(in: host)
            b.move(to: CGPoint(x: dragStart.minX + t.x / screenScale, y: dragStart.minY + t.y / screenScale))
            box = b
            applyBox(reloadScale: false)
        default: break
        }
    }

    private func resizePanned(_ g: UIPanGestureRecognizer) {
        guard var b = box, let host = board?.view else { return }
        let area = pane.canvasArea.bounds
        let aspect = area.width > 0 ? area.height / area.width : 0.2
        switch g.state {
        case .began: dragStart = b.frame
        case .changed:
            b.resize(width: dragStart.width + g.translation(in: host).x / screenScale, aspect: aspect)
            box = b
            layoutBox()
        case .ended, .cancelled:
            applyBox(reloadScale: true)
        default: break
        }
    }

    private func grabberPanned(_ g: UIPanGestureRecognizer) {
        guard let host = board?.view else { return }
        switch g.state {
        case .began: heightDragStart = pane.canvasHeight
        case .changed, .ended:
            let maxHeight = max(140, host.bounds.height * 0.55)
            pane.canvasHeight = min(max(heightDragStart - g.translation(in: host).y, 120), maxHeight)
            ZoomWindowSettings.canvasHeight = pane.canvasHeight
        default: break
        }
    }

    private func marginPanned(_ g: UIPanGestureRecognizer, left: Bool) {
        guard var b = box, paneScale > 0 else { return }
        switch g.state {
        case .began: marginDragStart = left ? b.leftMargin : b.rightMargin
        case .changed, .ended:
            let d = g.translation(in: pane.canvasArea).x / paneScale
            if left { b.leftMargin = marginDragStart + d } else { b.rightMargin = marginDragStart - d }
            b.clamp()
            box = b
            updateMarginHandles()
        default: break
        }
    }

    private func updateMarginHandles() {
        guard let box, paneScale > 0 else { return }
        let w = pane.canvasArea.bounds.width
        let left = (box.leftMargin - box.frame.minX) * paneScale
        let right = (box.pageSize.width - box.rightMargin - box.frame.minX) * paneScale
        pane.setMargins(left: min(max(left, 0), w), right: min(max(right, 0), w))
    }

    // MARK: Options

    func showOptionsForScene() {
        guard let button = Self.find("zoomtool_dots", in: pane) else { return }
        showOptions(from: button)
    }

    private static func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for v in view.subviews { if let hit = find(id, in: v) { return hit } }
        return nil
    }

    private func showOptions(from anchor: UIView) {
        guard let board else { return }
        let options = ZoomWindowOptionsView(
            enabled: ZoomWindowSettings.returnHeightEnabled,
            height: ZoomWindowSettings.storedHeight ?? Double(box?.frame.height ?? 30),
            onDone: { [weak self, weak board] enabled, height in
                ZoomWindowSettings.returnHeightEnabled = enabled
                if let height { ZoomWindowSettings.storedHeight = height }
                if var b = self?.box {
                    b.returnHeight = Self.returnHeight
                    self?.box = b
                }
                if let board { PopoverMotion.dismiss(board) }
            },
            onCancel: { [weak board] in if let board { PopoverMotion.dismiss(board) } })
        let host = UIHostingController(rootView: options)
        host.modalPresentationStyle = .popover
        host.preferredContentSize = CGSize(width: 388, height: 667)
        host.overrideUserInterfaceStyle = board.chromeStyle
        host.popoverPresentationController?.sourceView = anchor
        host.popoverPresentationController?.sourceRect = anchor.bounds
        host.popoverPresentationController?.permittedArrowDirections = [.right, .left]  // left of `...` over the pane
        // One of Nib's popovers (`PopoverMotion`), not UIKit's 0.53 s.
        host.popoverPresentationController?.delegate = PopoverInstantDismiss.instant
        host.view.accessibilityIdentifier = "zoomWindow.options"
        board.presentOnTop(host)
    }
}

/// The zoom pane's paper: the board colour, its pattern at the board's 24 pt spacing (doubled
/// until at least 12 pt on screen, like the board) and the objects in `region`, drawn once per change.
final class BoardZoomBackdrop: UIView {
    struct Content {
        var region: CGRect
        var background: BoardBackground
        var items: [PageItem]
        var assetRoot: URL?
    }

    private var content: Content?
    private var itemsKey: [PageItem] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ new: Content) {
        if let old = content, old.region == new.region, old.background == new.background, itemsKey == new.items { return }
        content = new
        itemsKey = new.items
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let content, let ctx = UIGraphicsGetCurrentContext(), content.region.width > 0 else { return }
        let bg = content.background
        bg.color.rgba.uiColor.setFill()
        ctx.fill(bounds)
        let k = bounds.width / content.region.width
        let o = content.region.origin
        if bg.pattern == .dots || bg.pattern == .grid {
            var step = CGFloat(BoardBackground.spacing)
            while step * k < 12 { step *= 2 }
            ctx.setFillColor(bg.color.patternRGBA.uiColor.cgColor)
            let x0 = (o.x / step).rounded(.down) * step, y0 = (o.y / step).rounded(.down) * step
            let px = 1 / max(1, traitCollection.displayScale)
            if bg.pattern == .dots {
                let r = min(2.4, max(1, step * k / 18))
                var y = y0
                while y <= content.region.maxY {
                    var x = x0
                    while x <= content.region.maxX {
                        let cx = ((x - o.x) * k / px).rounded() * px, cy = ((y - o.y) * k / px).rounded() * px
                        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
                        x += step
                    }
                    y += step
                }
            } else {
                let w = max(px, (0.75 / px).rounded() * px)
                var x = x0
                while x <= content.region.maxX {
                    ctx.fill(CGRect(x: ((x - o.x) * k / px).rounded() * px - w / 2, y: 0, width: w, height: bounds.height))
                    x += step
                }
                var y = y0
                while y <= content.region.maxY {
                    ctx.fill(CGRect(x: 0, y: ((y - o.y) * k / px).rounded() * px - w / 2, width: bounds.width, height: w))
                    y += step
                }
            }
        }
        PageObjectsRenderer.draw(content.items, in: ctx, scale: k, offset: o, assetRoot: content.assetRoot)
    }
}
