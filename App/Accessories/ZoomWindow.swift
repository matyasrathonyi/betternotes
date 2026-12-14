import UIKit
import SwiftUI
import NibFormat
import NibEditing
import NibStroke
import NibInk
import NibInkFile
import NibTips

/// Zoom Window: a blue box on the page and a
/// full-width pane at the bottom that shows the box magnified. Writing in the pane writes on the
/// page: the pane is a second `PageSlotView` of the same page at the pane's magnification, so its
/// canvas works in page points and its ink is the page's own (no coordinate conversion; the paper
/// uses the tiled paper view and the canvas reports pen down to WorkScheduler).
///
/// Ink: the pane draws as the page does. Its slot shows the page's Nib Ink strokes on its
/// own Nib Ink surface (`EngineInkLayer`), Nib Ink's input takes the pen for every engine tool, Nib's three erasers
/// erase in it, and Nib's hover and tool shadow show over it. Each finished stroke and each erase gesture goes to the
/// notebook as one undoable change, and the page's slot shows it at once (`NotebookSession.commit`). The pane's canvas
/// is the page canvas's plain input view.
final class ZoomWindowController: NSObject, HoverShadowHost {
    private weak var editor: EditorViewController?
    private let boxView = ZoomBoxView()
    private let pane = ZoomPaneView()
    private let slot = PageSlotView()
    private(set) var isOpen = false
    private var pageID: PageID?
    private var box: ZoomBox?
    private var observations: [NSKeyValueObservation] = []
    private var undoObservers: [NSObjectProtocol] = []
    private var syncedRevision: UInt64 = .max
    private var dragStart: CGRect = .zero
    private var marginDragStart: CGFloat = 0
    private var heightDragStart: CGFloat = 0
    /// Scale of the pane's slot (screen points per page point), set when the box width settles.
    private var paneScale: CGFloat = 0
    /// The pane takes ink now (writable page, no lasso or text mode, not Read Only, not the laser); set by `syncInput`.
    private var paneTakesInk = false
    /// The eraser gesture in the pane (its Nib Ink part is nil when the pane had no strokes).
    private var paneErase: PaneErase?
    /// The open pane, for `takesInput` (plan C1: a remote page reload waits while the pane takes input).
    private(set) static weak var openPane: ZoomWindowController?
    private struct PaneErase { var engine: EngineInkLayer.EngineErase? }
    /// The last eraser gesture's grid, reused while the pane holds the same strokes (`EngineInkLayer.beginErase`).
    private var paneEraseCache: StrokeErasing.Session?

    /// The magnification at the default box on a board (no page): a 1202 pt writing area for a
    /// 175 pt box on screen. Notebook pages use `ZoomBox.defaultWidth` (a share of the page).
    static let defaultMagnification: CGFloat = 6.87

    init(editor: EditorViewController?) {
        self.editor = editor
        super.init()
        slot.canvas.accessibilityIdentifier = "zoomWindow.canvas"
        slot.overlay.mode = .off
        pane.canvasArea.addSubview(slot)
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

    private var stack: PageStackView? { editor?.stack }
    private var session: NotebookSession? { editor?.session }

    // MARK: Open and close

    /// Opens on `target` (long press > Zoom) or near the top left of the page in the middle of the screen.
    func open(at target: (PageID, CGPoint)?) {
        guard let editor, let stack, let session, !session.pages.isEmpty else { return }
        let index: Int
        if let target, let i = session.index(of: target.0) { index = i } else {
            index = min(stack.currentIndex, session.pages.count - 1)
        }
        let page = session.pages[index]
        let size = CGSize(width: page.size.w, height: page.size.h)
        let view = editor.view!
        if pane.superview == nil {
            pane.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                pane.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            view.insertSubview(boxView, aboveSubview: stack)
        }
        pane.isHidden = false
        boxView.isHidden = false
        view.layoutIfNeeded()
        let area = pane.canvasArea.bounds.size
        let aspect = area.width > 0 ? area.height / area.width : 0.2
        let visible = stack.visiblePageRect(index) ?? CGRect(origin: .zero, size: size)
        // A share of the page, not a screen size.
        let width = ZoomBox.defaultWidth(pageWidth: size.width, visibleWidth: visible.width)
        let returnHeight = ZoomWindowSettings.returnHeight(for: page)
        var b: ZoomBox
        if let target, session.index(of: target.0) == index {
            b = ZoomBox.around(target.1, pageSize: size, width: width, aspect: aspect, returnHeight: returnHeight)
        } else {
            let origin = CGPoint(x: max(visible.minX + 24, ZoomBox.defaultMargin), y: visible.minY + visible.height * 0.2)
            b = ZoomBox(pageSize: size, frame: CGRect(origin: origin, size: CGSize(width: width, height: width * aspect)),
                        returnHeight: returnHeight)
        }
        b.clamp()
        box = b
        pageID = page.id
        paneScale = 0
        syncedRevision = .max
        if !isOpen {
            isOpen = true
            observe()
            AppTips.center.used(.zoomWindow) // tip 5: the zoom window is in use (onboarding L3)
        }
        Self.openPane = self
        PerfLog.measure("zoomWindow.open") {
            applyBox(reloadScale: true)
            syncFromPage()
            revealBox(animated: false)
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        if Self.openPane === self { Self.openPane = nil }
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
        slot.canvas.inkInput.isEnabled = false
        slot.dropEngineLive()
        slot.show(ink: NibDrawing())
        pageID = nil
        box = nil
        if let stack { stack.scroll.contentInset.bottom = stack.bottomInset }
    }

    /// Follows the stack (scroll, zoom, rotation) and the notebook (undo, other changes to the page).
    private func observe() {
        guard let stack, let session else { return }
        let scroll = stack.scroll
        observations = [
            scroll.observe(\.contentOffset, options: []) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.layoutBox() }
            },
            scroll.observe(\.contentSize, options: []) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.keepBottomInset()
                    self?.layoutBox()
                }
            },
            stack.observe(\.bounds, options: []) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.layoutBox() }
            },
        ]
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            let undoes = name != .NSUndoManagerDidCloseUndoGroup
            undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: session.undoManager,
                                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // An undo or redo during an erase gesture in the pane wins: the gesture is dropped, not committed
                    // over the undone ink.
                    if undoes { self?.dropEraseInProgress() }
                    self?.syncFromPage()
                }
            })
        }
        keepBottomInset()
    }

    /// The last page can scroll up above the pane. The stack resets its insets when it relayouts,
    /// so this runs again after every content size change.
    private func keepBottomInset() {
        guard isOpen, let stack else { return }
        let want = pane.bounds.height + PageStackView.baseBottomInset
        if stack.scroll.contentInset.bottom != want { stack.scroll.contentInset.bottom = want }
    }

    // MARK: Page and pane

    private var pageIndex: Int? { pageID.flatMap { session?.index(of: $0) } }

    /// The pen or the eraser is down in the pane (Nib Ink's stroke or Nib's eraser).
    private var isPaneBusy: Bool { slot.isEnginePenDown || paneErase != nil }

    /// The pane is open and the pen or the eraser is down in it.
    var takesInput: Bool { isOpen && isPaneBusy }

    /// After the pane's own commit: the pane follows the page only if it already showed the page as it was before the
    /// commit. A page changed meanwhile (a remote reload, plan C1) is pulled into the pane instead, so the pane's next
    /// erase never commits ink that lacks it.
    private func paneCommitted(_ id: PageID, synced: Bool) {
        guard let session else { return }
        if synced { syncedRevision = session.revision(of: id) } else { syncFromPage() }
    }

    /// Pulls the page's ink and objects into the pane when the notebook changed them (undo, writing
    /// on the page itself, lasso). Never while the pen is down in the pane.
    private func syncFromPage() {
        guard isOpen, !isPaneBusy, let session, let id = pageID else { return }
        guard let i = session.index(of: id) else { return close() }
        let page = session.pages[i]
        if page.ink == nil {
            session.ensureLoaded(i)
            return
        }
        let revision = session.revision(of: page.id)
        guard revision != syncedRevision else { return }
        let opening = syncedRevision == .max
        syncedRevision = revision
        // The page's model on the pane's surface (as the page shows it).
        slot.show(ink: page.ink ?? NibDrawing(), pageOpen: opening)
        if paneScale > 0 { slot.showObjects(page, scale: paneScale) }
    }

    /// Puts the pane's slot and the box view where `box` says. `reloadScale` re-renders the paper
    /// at a new magnification (after the box was resized or the pane changed width).
    private func applyBox(reloadScale: Bool) {
        guard isOpen, let box, let session, let i = pageIndex else { return }
        let page = session.pages[i]
        let area = pane.canvasArea.bounds
        guard area.width > 0 else { return }
        let k = area.width / box.frame.width
        let size = CGSize(width: page.size.w * k, height: page.size.h * k)
        if reloadScale || abs(k - paneScale) > 0.0001 || slot.bounds.size != size {
            paneScale = k
            slot.assetRoot = stack?.assetRoot
            slot.frame = CGRect(origin: CGPoint(x: -box.frame.minX * k, y: -box.frame.minY * k), size: size)
            slot.apply(scale: k, page: page)
        } else {
            slot.frame.origin = CGPoint(x: -box.frame.minX * k, y: -box.frame.minY * k)
        }
        slot.updateViewport(visible: pane.canvasArea.convert(area, to: slot))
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
        keepBottomInset()
        applyBox(reloadScale: abs(area.width / b.frame.width - paneScale) > 0.0001)
    }

    /// The box on screen, in the editor view's coordinates (follows a live pinch).
    private func boxRectInView() -> CGRect? {
        guard let editor, let stack, let box, let i = pageIndex, i < stack.layout.rects.count else { return nil }
        let page = stack.layout.rects[i]
        let s = stack.bakedScale
        let r = CGRect(x: (page.minX + box.frame.minX) * s, y: (page.minY + box.frame.minY) * s,
                       width: box.frame.width * s, height: box.frame.height * s)
        return stack.content.convert(r, to: editor.view)
    }

    private func layoutBox() {
        guard isOpen, let r = boxRectInView() else {
            boxView.isHidden = true
            return
        }
        boxView.isHidden = false
        boxView.frame = r
    }

    /// Scrolls the page so the box is above the pane and below the tool capsule.
    private func revealBox(animated: Bool) {
        guard let editor, let stack, let r = boxRectInView() else { return }
        let inStack = editor.view.convert(r, to: stack)
        let top = stack.topInset + 8
        let bottom = editor.view.convert(pane.frame, to: stack).minY - 16
        var dy: CGFloat = 0
        if inStack.maxY > bottom { dy = inStack.maxY - bottom }
        if inStack.minY - dy < top { dy = inStack.minY - top }
        var dx: CGFloat = 0
        if inStack.maxX > stack.bounds.width - 16 { dx = inStack.maxX - stack.bounds.width + 16 }
        if inStack.minX - dx < 16 { dx = inStack.minX - 16 }
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return }
        let scroll = stack.scroll
        let inset = scroll.contentInset
        var o = scroll.contentOffset
        o.y = min(max(o.y + dy, -inset.top), max(-inset.top, scroll.contentSize.height + inset.bottom - scroll.bounds.height))
        o.x = min(max(o.x + dx, -inset.left), max(-inset.left, scroll.contentSize.width + inset.right - scroll.bounds.width))
        scroll.setContentOffset(o, animated: animated)
    }

    /// One of the pane's buttons (or Auto Advance) moved the box.
    private func change(_ edit: (inout ZoomBox) -> Void) {
        guard var b = box else { return }
        edit(&b)
        box = b
        moveBoxAnimated()
    }

    /// The box and the pane's page glide to the new place together (they jumped).
    private func moveBoxAnimated() {
        NibMotion.animate(NibMotion.panel) { self.applyBox(reloadScale: false) }
        revealBox(animated: true)
    }

    // MARK: Writing in the pane

    /// Before a touch reaches the pane: same tool and input rules as the page canvases.
    private func syncInput() {
        guard isOpen, let editor, let stack, let session, let i = pageIndex else { return }
        let page = session.pages[i]
        let canvas = slot.canvas
        #if targetEnvironment(macCatalyst)
        let fingers = true
        #else
        let fingers = stack.fingerDraws
        #endif
        canvas.pencilOnly = !fingers
        let input = canvas.inkInput
        input.fingerDraws = fingers
        input.usesPrediction = stack.enginePrediction
        // The pane's canvas spans only the box: engine widths follow the page's width, as on the page.
        input.fixedPageWidth = Double(page.size.w)
        let inks = page.isWritable && !stack.isInkBlocked && stack.overlayMode == .off
            && !editor.isViewOnly && !editor.laser.isActive
        paneTakesInk = inks
        // As on the page (`PageStackView.applyInkGesture`): Nib Ink's input takes the pen for an engine tool and Nib's
        // eraser erases in every mode.
        let engine = inks && stack.engineStyle != nil
        if input.isEnabled != engine { input.isEnabled = engine }
        if !isPaneBusy { syncFromPage() }
    }

    /// Auto Advance (Settings > Document Editing > Zoom Window, on by default).
    private func autoAdvance(afterStrokeEndingAt maxX: CGFloat) {
        guard EditorPreferences.current.zoomWindowAutoAdvance, var b = box else { return }
        if b.advance(afterStrokeEndingAt: maxX) {
            box = b
            moveBoxAnimated()
        }
    }

    // MARK: Nib Ink in the pane

    /// Wires the pane slot's Nib Ink input to its surface and to the notebook (as `PageStackView.connectEngine` does
    /// for the page slots).
    private func connectEngine() {
        let canvas = slot.canvas
        let input = canvas.inkInput
        input.styleProvider = { [weak self] in self?.stack?.engineStyle }
        input.onLive = { [weak self] builder, newest in
            // Tape's engine stroke is fully transparent (its strip is made at the lift): never drawn.
            guard let self, builder.style.color.a > 0 else { return }
            slot.surface.strokeChanged(builder, newestTouch: newest)
        }
        canvas.onPencilHover = { [weak self] near in
            guard let self, !near || slot.canvas.inkInput.isEnabled else { return }
            slot.surface.pencilHover(near)
        }
        canvas.onEraserTouches = { [weak self] phase, points in self?.paneEraserTouches(phase, points) }
        input.onFinish = { [weak self] stroke in
            guard let self else { return }
            // A cancelled stroke leaves the live view at once; a finished one stays until the pane's finished ink
            // shows it (`commitPaneStroke`) or is dropped.
            slot.surface.strokeEnded(stroke)
            commitPaneStroke(stroke)
        }
    }

    /// A finished Nib Ink stroke in the pane: the pane's surface keeps it (already drawn with the same pieces) and it
    /// lands on the page as one "Ink" step (the page's slot reloads and shows it). Tape becomes a strip on the page.
    private func commitPaneStroke(_ stroke: EngineStroke?) {
        guard let stroke, !stroke.points.isEmpty, isOpen, paneTakesInk, let editor, let stack, let session,
              let id = pageID, !stack.isInkBlocked else {
            if stroke != nil { slot.dropEngineLive() }
            return
        }
        // A page stroke lifted a moment ago lands first, so the pane's stroke is the page's last.
        editor.flushPendingEngineCommit()
        guard let i = session.index(of: id), session.pages[i].isWritable, let base = session.pages[i].ink else {
            slot.dropEngineLive()
            return
        }
        if editor.tools.tool == .tape {
            slot.dropEngineLive()
            editor.tape.engineStroke(id, points: stroke.pagePoints.map { CGPoint(x: $0.x, y: $0.y) })
            return
        }
        let created = Date()
        slot.appendEngineStroke(stroke, createdAt: created)
        // Budget: main-thread work when a stroke ends under 4 ms.
        PerfLog.measure("zoomWindow.strokeEnd") {
            let synced = syncedRevision == session.revision(of: id)
            session.commit(id, to: base.appending(stroke, createdAt: created), actionName: "Ink")
            paneCommitted(id, synced: synced)
            editor.scheduleThumbnailRefresh(id)
        }
        autoAdvance(afterStrokeEndingAt: stroke.bounds.maxX)
    }

    /// The eraser's radius in page points in the pane: its size on screen at the pane's magnification.
    private var paneEraserRadius: Double {
        (editor?.tools ?? ToolState()).eraserRadius(screenScale: Double(paneScale > 0 ? paneScale : 1))
    }

    /// Eraser touches in the pane (page points): Nib's circle on the pane's strokes,
    /// every mode, as on the page. The pane shows the result at once; the notebook takes the gesture at the lift as one
    /// "Ink" step and the page's slot shows it.
    private func paneEraserTouches(_ phase: UITouch.Phase, _ points: [CGPoint]) {
        guard isOpen, paneTakesInk, let editor, let session, let id = pageID, editor.tools.tool == .eraser else {
            if phase == .ended || phase == .cancelled { paneErase = nil }
            return
        }
        let layer = slot.ink
        switch phase {
        case .began:
            editor.flushPendingEngineCommit()
            syncFromPage()
            var engine = layer.beginErase(cached: paneEraseCache)
            paneEraseCache = nil
            engine?.last = points.last
            paneErase = PaneErase(engine: engine)
            erasePane(along: points)
        case .moved:
            erasePane(along: points)
        case .ended:
            erasePane(along: points)
            guard let e = paneErase else { return }
            paneErase = nil
            paneEraseCache = e.engine?.session
            if e.engine?.changed == true {
                PerfLog.measure("zoomWindow.eraseEnd") {
                    let synced = syncedRevision == session.revision(of: id)
                    session.commit(id, to: slot.model, actionName: "Ink")
                    paneCommitted(id, synced: synced)
                    editor.scheduleThumbnailRefresh(id)
                }
            }
            // Auto-Deselect: back to the tool before the eraser, as on the page.
            var t = editor.tools
            if t.finishedErasing() { DispatchQueue.main.async { [weak editor] in editor?.apply(t) } }
        default:
            dropEraseInProgress()
        }
    }

    /// An erase gesture in the pane that will not be committed: the pane shows what it had before it.
    private func dropEraseInProgress() {
        guard let e = paneErase else { return }
        paneErase = nil
        if let engine = e.engine { slot.ink.cancelErase(engine) }
    }

    private func erasePane(along points: [CGPoint]) {
        guard var e = paneErase, !points.isEmpty, let tools = editor?.tools else { return }
        paneErase = nil
        defer { paneErase = e }
        let layer = slot.ink
        let rule = EraserRule(tools)
        let radius = paneEraserRadius
        if var engine = e.engine {
            e.engine = nil
            layer.erase(&engine, along: points, radius: radius, mode: EngineInkLayer.eraseMode(tools), erases: { rule.takes($0) })
            e.engine = engine
        }
    }

    // MARK: Hover shadow (the pane's writing area asks here, `ZoomCanvasArea`)

    /// The editor's tool look, with the eraser's ring sized for the pane's magnification.
    var hoverShadowLook: HoverShadow.Look? {
        guard let editor else { return nil }
        return EditorViewController.hoverShadowLook(editor.tools, eraserRadius: paneEraserRadius,
                                                    engineLook: editor.inkState.hoverLook)
    }

    var toolShadowSilhouette: ToolSilhouette? { editor?.toolShadowSilhouette }

    #if DEBUG
    /// `debug.cmd zoompane?` (UI tests): the pane's engine strokes on its Nib Ink surface
    /// (`psurface`), the same for the page's own slot (`page`, -1 when the page has no live slot), and which input takes
    /// the pen in the pane (`pnib` Nib Ink). The canvases are plain views: `pcanvas`, `pagecanvas` and
    /// `ppk` (PencilKit strokes and drawing gesture) are always 0.
    var debugState: String {
        guard isOpen, let id = pageID else { return "open=0" }
        let page = stack?.slot(for: id)
        return "open=1;psurface=\(slot.model.count);pcanvas=0"
            + ";page=\(page?.model.count ?? -1);pagecanvas=\(page == nil ? -1 : 0)"
            + ";pnib=\(slot.canvas.inkInput.isEnabled ? 1 : 0);ppk=0"
    }
    #endif

    // MARK: Box and pane gestures

    private var screenScale: CGFloat {
        guard let stack else { return 1 }
        return max(0.01, stack.bakedScale * stack.scroll.zoomScale)
    }

    private func boxPanned(_ g: UIPanGestureRecognizer) {
        guard var b = box, let host = editor?.view else { return }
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
        guard var b = box, let host = editor?.view else { return }
        let area = pane.canvasArea.bounds
        let aspect = area.width > 0 ? area.height / area.width : 0.2
        switch g.state {
        case .began: dragStart = b.frame
        case .changed:
            b.resize(width: dragStart.width + g.translation(in: host).x / screenScale, aspect: aspect)
            box = b
            layoutBox()
        case .ended, .cancelled:
            // The paper re-renders once, at the new magnification.
            applyBox(reloadScale: true)
        default: break
        }
    }

    /// The grabber makes the writing area taller or shorter.
    private func grabberPanned(_ g: UIPanGestureRecognizer) {
        guard let host = editor?.view else { return }
        switch g.state {
        case .began: heightDragStart = pane.canvasHeight
        case .changed, .ended:
            let maxHeight = max(140, host.bounds.height * 0.55)
            pane.canvasHeight = min(max(heightDragStart - g.translation(in: host).y, 120), maxHeight)
            ZoomWindowSettings.canvasHeight = pane.canvasHeight
        default: break
        }
    }

    /// The short handles under the writing area are the margins: drag to move them.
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

    /// Each handle sits where its margin falls in the writing area, held at the edge when the margin
    /// is outside it.
    private func updateMarginHandles() {
        guard let box, paneScale > 0 else { return }
        let w = pane.canvasArea.bounds.width
        let left = (box.leftMargin - box.frame.minX) * paneScale
        let right = (box.pageSize.width - box.rightMargin - box.frame.minX) * paneScale
        pane.setMargins(left: min(max(left, 0), w), right: min(max(right, 0), w))
    }

    // MARK: Options

    private func showOptions(from anchor: UIView) {
        guard let editor else { return }
        let page = pageIndex.flatMap { session?.pages[$0] }
        let fallback = box?.frame.height ?? 30
        let options = ZoomWindowOptionsView(
            enabled: ZoomWindowSettings.returnHeightEnabled,
            height: ZoomWindowSettings.storedHeight ?? page.flatMap(ZoomWindowSettings.paperLineHeight) ?? Double(fallback),
            onDone: { [weak self, weak editor] enabled, height in
                ZoomWindowSettings.returnHeightEnabled = enabled
                if let height { ZoomWindowSettings.storedHeight = height }
                if var b = self?.box {
                    b.returnHeight = page.flatMap(ZoomWindowSettings.returnHeight(for:))
                    self?.box = b
                }
                if let editor { PopoverMotion.dismiss(editor) }
            },
            onCancel: { [weak editor] in if let editor { PopoverMotion.dismiss(editor) } })
        let host = UIHostingController(rootView: options)
        host.modalPresentationStyle = .popover
        host.preferredContentSize = CGSize(width: 388, height: 667)
        host.overrideUserInterfaceStyle = editor.chromeStyle
        host.popoverPresentationController?.sourceView = anchor
        host.popoverPresentationController?.sourceRect = anchor.bounds
        host.popoverPresentationController?.permittedArrowDirections = [.right, .left]  // left of `...` over the pane
        // One of Nib's popovers (`PopoverMotion`), not UIKit's 0.53 s.
        host.popoverPresentationController?.delegate = PopoverInstantDismiss.instant
        host.view.accessibilityIdentifier = "zoomWindow.options"
        editor.presentOnTop(host)
    }
}

// MARK: Settings

/// Zoom window values kept between sessions (per device).
enum ZoomWindowSettings {
    private static var defaults: UserDefaults { .standard }

    static var returnHeightEnabled: Bool {
        get { defaults.object(forKey: "zoomWindow.returnHeight.enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "zoomWindow.returnHeight.enabled") }
    }

    static var storedHeight: Double? {
        get { defaults.object(forKey: "zoomWindow.returnHeight.value") as? Double }
        set { defaults.set(newValue, forKey: "zoomWindow.returnHeight.value") }
    }

    static var canvasHeight: CGFloat {
        get { (defaults.object(forKey: "zoomWindow.canvasHeight") as? Double).map { CGFloat($0) } ?? 250 }
        set { defaults.set(Double(newValue), forKey: "zoomWindow.canvasHeight") }
    }

    /// The line spacing of lined paper (the return height is kept per template).
    static func paperLineHeight(_ page: EditorPage) -> Double? {
        page.paper.spacing.flatMap { $0 > 4 ? $0 : nil }
    }

    /// What `newLine` moves by on `page`: nil means one box height.
    static func returnHeight(for page: EditorPage) -> CGFloat? {
        guard returnHeightEnabled else { return nil }
        return (storedHeight ?? paperLineHeight(page)).map { CGFloat($0) }
    }
}

/// `Zoom Window Return Height` (388x667 with close and confirm): one card with the
/// switch (`Enabled`) and the height in points (`Height`).
struct ZoomWindowOptionsView: View {
    @State var enabled: Bool
    @State private var text: String
    let onDone: (Bool, Double?) -> Void
    let onCancel: () -> Void

    init(enabled: Bool, height: Double, onDone: @escaping (Bool, Double?) -> Void, onCancel: @escaping () -> Void) {
        _enabled = State(initialValue: enabled)
        _text = State(initialValue: ZoomWindowOptionsView.format(height))
        self.onDone = onDone
        self.onCancel = onCancel
    }

    static func format(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%.2f", v)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Enabled", isOn: $enabled)
                        .accessibilityIdentifier("zoomWindow.returnHeight.enabled")
                    HStack {
                        Text("Height")
                        Spacer()
                        TextField("Height", text: $text)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("zoomWindow.returnHeight.value")
                    }
                    .disabled(!enabled)
                } header: {
                    Text("Zoom Window Return Height").textCase(nil)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        let v = Double(text.replacingOccurrences(of: ",", with: "."))
                        onDone(enabled, v.flatMap { $0 > 0 && $0 < 2000 ? $0 : nil })
                    }
                }
            }
        }
    }
}

// MARK: Views

/// The blue box on the page with its resize handle (bottom right). A finger
/// moves it; the Pencil writes past it on the page.
final class ZoomBoxView: UIView, UIGestureRecognizerDelegate {
    var onPan: ((UIPanGestureRecognizer) -> Void)?
    var onResize: ((UIPanGestureRecognizer) -> Void)?
    private let handle = UIView()
    private let hatch = CAShapeLayer()
    // The accent instead of the old blue frame and grip (4.56:1 on white paper).
    static let frameBlue = NibPalette.accent
    static let gripBlue = NibPalette.accent

    override init(frame: CGRect) {
        super.init(frame: frame)
        // A 1 pt blue frame with 2.5 pt round corners; the grip is
        // three short parallel strokes in a lighter blue, round capped, inset from the corner, never
        // touching the frame (Nib's hatch ran into it and read as a crude filled corner).
        layer.borderColor = Self.frameBlue.cgColor
        layer.borderWidth = 1
        layer.cornerRadius = 2.5
        layer.cornerCurve = .continuous
        backgroundColor = .clear
        accessibilityIdentifier = "zoomWindow.box"
        isAccessibilityElement = true
        accessibilityLabel = "Zoom box"
        hatch.strokeColor = Self.gripBlue.cgColor
        hatch.lineWidth = 1.25
        hatch.lineCap = .round
        hatch.fillColor = nil
        DisplayPixel.follow(self) { [hatch] scale in hatch.contentsScale = scale }
        handle.layer.addSublayer(hatch)
        handle.accessibilityIdentifier = "zoomWindow.resize"
        addSubview(handle)
        let touch = [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = touch
        pan.delegate = self
        addGestureRecognizer(pan)
        let resize = UIPanGestureRecognizer(target: self, action: #selector(resized(_:)))
        resize.allowedTouchTypes = touch
        handle.addGestureRecognizer(resize)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 32 pt touch target over the grip in the corner (it reaches 8 pt past the box).
        handle.frame = CGRect(x: bounds.maxX - 24, y: bounds.maxY - 24, width: 32, height: 32)
        // The grip's corner 3.5 pt inside the frame's corner; strokes 2.5, 6 and 9.5 pt long.
        let corner = CGPoint(x: 24 - 3.5, y: 24 - 3.5)
        let p = UIBezierPath()
        for d: CGFloat in [2.5, 6, 9.5] {
            p.move(to: CGPoint(x: corner.x - d, y: corner.y))
            p.addLine(to: CGPoint(x: corner.x, y: corner.y - d))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hatch.frame = handle.bounds
        hatch.path = p.cgPath
        CATransaction.commit()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -6, dy: -6).contains(point) || handle.frame.contains(point)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !handle.frame.contains(touch.location(in: self))
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) { onPan?(g) }
    @objc private func resized(_ g: UIPanGestureRecognizer) { onResize?(g) }
}

/// The writing area: asks the controller to sync the tool before each touch lands. The pane's hover shadow finds its
/// look here (the first `HoverShadowHost` up the canvas's responder chain), sized for the pane, not the page.
final class ZoomCanvasArea: UIView, HoverShadowHost {
    var willHitTest: (() -> Void)?
    weak var hoverHost: HoverShadowHost?
    var hoverShadowLook: HoverShadow.Look? { hoverHost?.hoverShadowLook }
    var toolShadowSilhouette: ToolSilhouette? { hoverHost?.toolShadowSilhouette }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if self.point(inside: point, with: event) { willHitTest?() }
        return super.hitTest(point, with: event)
    }
}

/// The pane: header 42 tall with indent and outdent on the left, a grabber in the
/// middle, and the blue square arrows, return, close and more on the right; the writing area
/// 4 pt from the sides with an inner shadow; margin handles under it.
final class ZoomPaneView: UIView {
    let canvasArea = ZoomCanvasArea()
    var onIndent: (() -> Void)?
    var onOutdent: (() -> Void)?
    var onLeft: (() -> Void)?
    var onRight: (() -> Void)?
    var onReturn: (() -> Void)?
    var onClose: (() -> Void)?
    var onMore: ((UIView) -> Void)?
    var onLayout: (() -> Void)?
    var onGrabber: ((UIPanGestureRecognizer) -> Void)?
    var onMarginHandle: ((UIPanGestureRecognizer, Bool) -> Void)?

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let tint = UIView()
    private let hairline = UIView()
    private let header = UIView()
    private let grabber = UIView()
    private let grabberTarget = UIView()
    private let shadow = InnerShadowView()
    private let leftHandle = UIView(), rightHandle = UIView()
    private let leftTarget = UIView(), rightTarget = UIView()
    private var heightConstraint: NSLayoutConstraint!
    private var lastSize: CGSize = .zero
    private var lastAreaSize: CGSize = .zero
    private var marginX: (CGFloat, CGFloat) = (0, 0)

    static let headerHeight: CGFloat = 42
    /// R9: 83 pt from the writing area to the screen's bottom (with the 25 pt inset).
    static let bottomHeight: CGFloat = 58
    static let handleSize = CGSize(width: 40, height: 5)
    static let paneColor = UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1)

    var canvasHeight: CGFloat {
        get { heightConstraint.constant }
        set { heightConstraint.constant = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .dark
        accessibilityIdentifier = "zoomWindow.pane"
        for v in [blur, tint, hairline, header, canvasArea, shadow, leftTarget, rightTarget] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        tint.backgroundColor = Self.paneColor.withAlphaComponent(0.86)
        tint.isUserInteractionEnabled = false
        hairline.backgroundColor = UIColor(red: 58 / 255, green: 58 / 255, blue: 60 / 255, alpha: 1)
        canvasArea.clipsToBounds = true
        canvasArea.backgroundColor = .white
        // The writing area's corners are round like the pane's.
        canvasArea.layer.cornerRadius = 8
        canvasArea.layer.cornerCurve = .continuous
        shadow.layer.cornerRadius = 8
        shadow.clipsToBounds = true
        shadow.isUserInteractionEnabled = false

        let left = UIStackView(arrangedSubviews: [
            button("increase.indent", id: "zoomtool_indent", label: "Indent", blue: false) { [weak self] _ in self?.onIndent?() },
            button("decrease.indent", id: "zoomtool_outdent", label: "Outdent", blue: false) { [weak self] _ in self?.onOutdent?() },
        ])
        let right = UIStackView(arrangedSubviews: [
            button("arrow.left.square", id: "zoomtool_left", label: "Move Left") { [weak self] _ in self?.onLeft?() },
            button("arrow.right.square", id: "zoomtool_right", label: "Move Right") { [weak self] _ in self?.onRight?() },
            button(nil, image: Self.returnSquare(), id: "zoomtool_enter", label: "New Line") { [weak self] _ in self?.onReturn?() },
            button("xmark", id: "zoomtool_close", label: "Close Zoom Window") { [weak self] _ in self?.onClose?() },
            button("ellipsis", id: "zoomtool_dots", label: "Zoom Window Options") { [weak self] b in self?.onMore?(b) },
        ])
        for s in [left, right] {
            s.axis = .horizontal
            s.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(s)
        }
        grabber.backgroundColor = UIColor(white: 222 / 255, alpha: 1)
        grabber.layer.cornerRadius = 2.5
        grabber.isUserInteractionEnabled = false
        grabberTarget.accessibilityIdentifier = "zoomWindow.grabber"
        grabberTarget.addSubview(grabber)
        grabberTarget.translatesAutoresizingMaskIntoConstraints = false
        grabber.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(grabberTarget)
        grabberTarget.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(grabberPanned(_:))))

        for (target, handle, isLeft) in [(leftTarget, leftHandle, true), (rightTarget, rightHandle, false)] {
            handle.backgroundColor = UIColor(white: 222 / 255, alpha: 1)
            handle.layer.cornerRadius = 2.5
            handle.isUserInteractionEnabled = false
            target.addSubview(handle)
            target.accessibilityIdentifier = isLeft ? "zoomWindow.leftMargin" : "zoomWindow.rightMargin"
            target.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: isLeft ? #selector(leftPanned(_:))
                                                                                            : #selector(rightPanned(_:))))
        }

        heightConstraint = canvasArea.heightAnchor.constraint(equalToConstant: ZoomWindowSettings.canvasHeight)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor), blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor), blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            tint.topAnchor.constraint(equalTo: topAnchor), tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: leadingAnchor), tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.topAnchor.constraint(equalTo: topAnchor), hairline.heightAnchor.constraint(equalToConstant: 0.5),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor), hairline.trailingAnchor.constraint(equalTo: trailingAnchor),

            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            left.leadingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.leadingAnchor, constant: 10),
            left.topAnchor.constraint(equalTo: header.topAnchor),
            left.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            right.trailingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            right.topAnchor.constraint(equalTo: header.topAnchor),
            right.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            grabberTarget.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            grabberTarget.topAnchor.constraint(equalTo: header.topAnchor),
            grabberTarget.widthAnchor.constraint(equalToConstant: 120),
            grabberTarget.heightAnchor.constraint(equalToConstant: 30),
            grabber.centerXAnchor.constraint(equalTo: grabberTarget.centerXAnchor),
            // R9: 78 x 5, 6 pt under the pane's top edge.
            grabber.topAnchor.constraint(equalTo: grabberTarget.topAnchor, constant: 6),
            grabber.widthAnchor.constraint(equalToConstant: 78),
            grabber.heightAnchor.constraint(equalToConstant: 5),

            canvasArea.topAnchor.constraint(equalTo: header.bottomAnchor),
            canvasArea.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            canvasArea.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            heightConstraint,
            canvasArea.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -Self.bottomHeight),
            shadow.topAnchor.constraint(equalTo: canvasArea.topAnchor),
            shadow.bottomAnchor.constraint(equalTo: canvasArea.bottomAnchor),
            shadow.leadingAnchor.constraint(equalTo: canvasArea.leadingAnchor),
            shadow.trailingAnchor.constraint(equalTo: canvasArea.trailingAnchor),
        ])
        setMargins(left: 0, right: .greatestFiniteMagnitude)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Margin positions in the writing area's coordinates.
    func setMargins(left: CGFloat, right: CGFloat) {
        marginX = (left, right)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // R9 (at 2 px per pt): handles 40 x 5, 6 pt under the writing area (y 757..762).
        let area = canvasArea.frame
        let l = area.minX + min(max(marginX.0, 0), area.width)
        let r = area.minX + min(max(marginX.1, 0), area.width)
        let w = Self.handleSize.width, target: CGFloat = w + 16
        leftTarget.frame = CGRect(x: min(max(l - 8, 0), bounds.width - target), y: area.maxY, width: target, height: 24)
        rightTarget.frame = CGRect(x: min(max(r - w - 8, 0), bounds.width - target), y: area.maxY, width: target, height: 24)
        leftHandle.frame = CGRect(origin: CGPoint(x: l - leftTarget.frame.minX, y: 6), size: Self.handleSize)
        rightHandle.frame = CGRect(origin: CGPoint(x: r - w - rightTarget.frame.minX, y: 6), size: Self.handleSize)
        if bounds.size != lastSize || canvasArea.bounds.size != lastAreaSize {
            lastSize = bounds.size
            lastAreaSize = canvasArea.bounds.size
            onLayout?()
        }
    }

    private func button(_ symbol: String?, image: UIImage? = nil, id: String, label: String, blue: Bool = true,
                        action: @escaping (UIButton) -> Void) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.image = image ?? symbol.flatMap {
            NibIcon.image($0, configuration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
        }
        c.baseForegroundColor = blue ? NibPalette.accentText : .white // #A67AFF on the dark pane, 5.55:1
        c.contentInsets = .zero
        let b = UIButton(configuration: c)
        b.addAction(UIAction { a in if let b = a.sender as? UIButton { action(b) } }, for: .primaryActionTriggered)
        b.accessibilityIdentifier = id
        b.accessibilityLabel = label
        b.toolTip = label
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 44), b.heightAnchor.constraint(equalToConstant: 42)])
        return b
    }

    /// A return arrow in a rounded square, Nib's `returnSquare` icon.
    static func returnSquare() -> UIImage? {
        NibIcon.image("returnSquare", configuration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
    }

    @objc private func grabberPanned(_ g: UIPanGestureRecognizer) { onGrabber?(g) }
    @objc private func leftPanned(_ g: UIPanGestureRecognizer) { onMarginHandle?(g, true) }
    @objc private func rightPanned(_ g: UIPanGestureRecognizer) { onMarginHandle?(g, false) }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The pane takes every touch on it, so nothing under it (the page) is written on.
        super.hitTest(point, with: event) ?? (self.point(inside: point, with: event) ? self : nil)
    }
}

/// The writing area's inner shadow (about 4 pt fading in from each edge).
final class InnerShadowView: UIView {
    private let shade = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        shade.fillRule = .evenOdd
        shade.fillColor = UIColor.black.cgColor
        shade.shadowColor = UIColor.black.cgColor
        shade.shadowOpacity = 0.35
        shade.shadowRadius = 3
        shade.shadowOffset = .zero
        layer.addSublayer(shade)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let outer = UIBezierPath(rect: bounds.insetBy(dx: -20, dy: -20))
        outer.append(UIBezierPath(rect: bounds))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        shade.path = outer.cgPath
        CATransaction.commit()
    }
}
