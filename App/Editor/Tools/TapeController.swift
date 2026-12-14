import UIKit
import NibFormat
import NibEditing
import NibTips
import NibShapes
import NibStroke
import NibInkFile

/// Tape:
/// - The Tape sub-tool draws a live PencilKit monoline stroke; when the pen lifts, the stroke leaves the
///   ink and becomes a square-ended strip (`TapeStrip`) in the page's objects, one undo step.
/// - Strips are `tape` page items drawn by the objects layer (`TapeObjectView`), so the
///   lasso selects, moves and deletes them like other objects; this controller only sets their
///   revealed and erased opacity there. `TapeLayerView` stays as the page's tape summary for
///   accessibility and draws nothing.
/// - A finger tap on a strip reveals it (35% opacity) or covers it again, with any tool and in Read Only.
///   Revealed is a view state of the open notebook, never saved.
/// - The eraser removes strips it passes over unless the eraser filter turns Tape off.
/// - `Remove All Tape` removes this page's strips.
///
/// Thumbnails and PDF export draw tape through `TapeDrawing`; the model is `NibEditing/Tape.swift`.
@MainActor
final class TapeController: NSObject, UIGestureRecognizerDelegate {
    struct Host {
        var session: () -> NotebookSession?
        var tools: () -> ToolState
        var isReadOnly: () -> Bool
        var refresh: () -> Void
        /// The eraser passed over these ink-shape fills and no ink change took them; erase them
        /// (with the outline for the Stroke eraser) as one step.
        var eraseFills: (PageID, Set<String>) -> Void = { _, _ in }
        /// The eraser took these strips in a movement whose ink erase is waiting to land;
        /// they join it (one commit, one undo step). False when no ink erase of the page is waiting.
        var joinErase: (PageID, Set<String>) -> Bool = { _, _ in false }
    }

    private let stack: PageStackView
    private let host: Host
    /// Strip ids revealed in this window; cleared when the notebook closes.
    private var revealed = Set<String>()
    /// Strips the eraser has passed over in the gesture going on (hidden at once, removed at its end).
    private var erasing: [PageID: Set<String>] = [:]
    /// Ink-shape fills the eraser has passed over in the gesture going on (hidden at once).
    private var erasingFills: [PageID: Set<String>] = [:]
    /// Strips the eraser took at the lift, landing on the next run loop turn.
    private var landing: [PageID: Set<String>] = [:]
    /// Strips a finished movement took that are
    /// still in the model. They stay hidden until they are out of it: alone a turn after the lift, or 0.12 s later with
    /// the ink erase they joined (`erasedStripsLanded`). Before, the lift showed them again at once, and over ink they
    /// were back on screen for those 0.12 s (in a screen recording: every strip of the movement, 4 frames).
    private var leaving: [PageID: Set<String>] = [:]
    #if DEBUG
    /// Test hooks: times a strip on its way out of the model was drawn (`debug.cmd tapeflash`). `-tapeFlashOld YES`
    /// shows them again at the lift, as before, in the same binary.
    static var flashes = 0
    private static let flashOld = UserDefaults.standard.bool(forKey: "tapeFlashOld")
    #endif
    /// Parsed strips per page, dropped when the page changes.
    private var cache: [PageID: [TapeStrip]] = [:]
    private let tap = UITapGestureRecognizer()
    private let eraserObserver = TouchObserver()

    init(stack: PageStackView, host: Host) {
        self.stack = stack
        self.host = host
        super.init()
        tap.addTarget(self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        tap.cancelsTouchesInView = false
        tap.delegate = self
        stack.addGestureRecognizer(tap)
        eraserObserver.onTouches = { [weak self] phase, touches in self?.eraserTouches(phase, touches) }
        // The same input as the canvas: with fingers not drawing, a resting hand is not a touch of the eraser.
        eraserObserver.fingersIgnored = { [weak self] in self.map { !$0.host.tools().fingerDraws } ?? false }
        stack.addGestureRecognizer(eraserObserver)
    }

    // MARK: Model

    func strips(_ page: EditorPage) -> [TapeStrip] {
        if let hit = cache[page.id] { return hit }
        let list = TapeEditing.strips(in: page.objects)
        cache[page.id] = list
        return list
    }

    private func page(_ id: PageID) -> (index: Int, page: EditorPage)? {
        guard let s = host.session(), let i = s.index(of: id) else { return nil }
        return (i, s.pages[i])
    }

    /// A page's model changed (an edit, undo, reload): forget its strips and redraw.
    func pageChanged(_ id: PageID?) {
        if let id { cache[id] = nil } else { cache.removeAll() }
        sync(force: true)
    }

    // MARK: Drawing a strip

    /// Tape drawn with Nib Ink: the engine's stroke ended. The strip is the live strip at the lift
    /// (drawn from this controller's own touches). When the engine hands its
    /// stroke over before this controller saw the lift (same event), the strip is made at the lift; with no
    /// live strip (it was cancelled), from the engine's points (page points).
    func engineStroke(_ id: PageID, points: [CGPoint]) {
        if previewTape != nil, previewSlot?.canvas.pageID == id {
            if previewLifted { finishEngine(id) } else { pendingEngine = id }
            return
        }
        let tools = host.tools()
        commitStrip(id, line: TapeEditing.centerLine(points, straight: tools.straightTape, width: tools.tape.width))
        endPreview()
    }

    /// The live strip at the lift becomes the page's strip, and the preview goes in the same turn (no frame
    /// without tape).
    private func finishEngine(_ id: PageID) {
        let tools = host.tools()
        let line = previewTape?.strip(straight: tools.straightTape)
        #if DEBUG
        // The gate "the live preview equals the final strip": how far the last preview's centre line is
        // from the strip's (page points), for the test hooks.
        if let line {
            Self.lastPreviewDelta = Self.distance(previewLine, line)
            Self.lastStripTurn = Self.maxTurn(line)
        }
        #endif
        commitStrip(id, line: line)
        endPreview()
    }

    private func commitStrip(_ id: PageID, line: [CGPoint]?) {
        guard let (_, page) = page(id), page.objectsWritable, var objects = page.objects, let session = host.session(),
              add(line, tools: host.tools(), to: &objects) else { return }
        commit(id, objects: objects, session: session)
        AppTips.request(.tape) // tip 10: the first tape strip ended (onboarding L3)
    }

    /// A strip along `line` (page space, a `TapeEditing.centerLine`) with the Tape preset, added to `objects`.
    private func add(_ line: [CGPoint]?, tools: ToolState, to objects: inout PageObjects) -> Bool {
        guard let line else { return false }
        let strip = TapeStrip(points: line, width: tools.tape.width, rgba: tools.tape.color)
        do { try TapeEditing.add(strip, to: &objects); return true } catch { return false }
    }

    private func commit(_ id: PageID, objects: PageObjects, session: NotebookSession) {
        let start = CACurrentMediaTime()
        session.commitPage(id, ink: nil, objects: objects, actionName: "Tape")
        PerfLog.log("tape.commit", since: start)
    }

    // MARK: Remove All Tape

    /// Every strip on page `index`, one undo step. Returns how many went.
    @discardableResult
    func removeAll(onPage index: Int) -> Int {
        guard let session = host.session(), session.pages.indices.contains(index) else { return 0 }
        let page = session.pages[index]
        guard page.objectsWritable, var objects = page.objects else { return 0 }
        let n = TapeEditing.removeAll(from: &objects)
        guard n > 0 else { return 0 }
        session.commitPage(page.id, ink: nil, objects: objects, actionName: "Remove All Tape")
        return n
    }

    // MARK: Reveal (a finger tap)

    /// Only taps that start on a strip reach the recogniser, so other finger taps and strokes are untouched.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === tap else { return true }
        return strip(at: touch.location(in: stack.content)) != nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let (slot, strip) = strip(at: g.location(in: stack.content)) else { return }
        if revealed.remove(strip.id) == nil { revealed.insert(strip.id) }
        AppTips.center.used(.tape)
        slot.tapeView?.update(revealed: revealed)
        applyTapeAlpha(slot)
        // A finger that draws left a dot under the tap: drop strokes the tap made.
        if let id = slot.canvas.pageID, let (_, page) = page(id),
           slot.model.count > (page.ink?.count ?? 0) {
            stack.setCanvasPreview(page.ink ?? NibDrawing(), for: id)
        }
    }

    /// The front-most strip under a point of the stack's content view, with its slot.
    private func strip(at point: CGPoint) -> (PageSlotView, TapeStrip)? {
        for slot in liveSlots() where slot.frame.contains(point) {
            guard let id = slot.canvas.pageID, let (_, page) = page(id), page.size.w > 0 else { continue }
            let list = strips(page)
            guard !list.isEmpty else { return nil }
            let scale = slot.bounds.width / CGFloat(page.size.w)
            let p = slot.convert(point, from: stack.content)
            let pagePoint = CGPoint(x: p.x / scale, y: p.y / scale)
            return TapeEditing.strip(at: pagePoint, in: list).map { (slot, $0) }
        }
        return nil
    }

    // MARK: Eraser

    private var eraserLast: (PageID, CGPoint)?

    /// The eraser gesture may take ink fills (Erase Shapes and Highlighter on), read when it began.
    private var fillsErasable = true

    private func eraserTouches(_ phase: UITouch.Phase, _ touches: [UITouch]) {
        let tools = host.tools()
        if tools.tool == .tape { return previewTouches(phase, touches, tools: tools) }
        guard tools.tool == .eraser, !host.isReadOnly(), let touch = touches.last else {
            if phase == .ended || phase == .cancelled { finishErasing(commit: phase == .ended) }
            return
        }
        // The same input as the canvas: the Pencil always, a finger only when fingers draw.
        if touch.type == .direct, !tools.fingerDraws { return }
        // Read once per gesture (Settings > Pen Gestures > Erase Shapes and Highlighter).
        if phase == .began { fillsErasable = PenGestureSettings.load().eraseShapesAndHighlighter }
        switch phase {
        case .began, .moved:
            for t in touches { erase(at: t.location(in: stack.content), tools: tools) }
        case .ended:
            for t in touches { erase(at: t.location(in: stack.content), tools: tools) }
            finishErasing(commit: true)
        default:
            finishErasing(commit: false)
        }
    }

    private func erase(at point: CGPoint, tools: ToolState) {
        guard let slot = liveSlots().first(where: { $0.frame.contains(point) }), let id = slot.canvas.pageID,
              let (_, page) = page(id), page.size.w > 0 else { return }
        let list = tools.eraserErases(.tape) ? strips(page) : []
        // Erase Shapes and Highlighter off: ink fills are shapes, the eraser passes over them.
        let fills = page.objectsWritable && fillsErasable ? InkFills.fills(in: page.objects) : []
        guard !list.isEmpty || !fills.isEmpty else { return }
        let scale = slot.bounds.width / CGFloat(page.size.w)
        let p = slot.convert(point, from: stack.content)
        let here = CGPoint(x: p.x / scale, y: p.y / scale)
        let from = eraserLast.flatMap { $0.0 == id ? $0.1 : nil } ?? here
        eraserLast = (id, here)
        // The eraser's radius on screen, in page points (the stroke eraser takes a thin line).
        let radius = (tools.eraserMode.hasSizes ? tools.eraserSize / 2 : 3) / Double(scale)
        // Fills of ink shapes under the eraser (inside them, or on their edge) are hidden now
        // and erased with the gesture. Sampled along the move so a fast pass does not skip one.
        var fillHits = erasingFills[id] ?? []
        if !fills.isEmpty {
            let steps = max(1, Int(hypot(here.x - from.x, here.y - from.y) / max(radius, 1)))
            for f in fills where !fillHits.contains(f.header.id) {
                for k in 0...steps {
                    let t = CGFloat(k) / CGFloat(steps)
                    let q = CGPoint(x: from.x + (here.x - from.x) * t, y: from.y + (here.y - from.y) * t)
                    if ShapeGeometry.hit(f, at: q, tolerance: radius) { fillHits.insert(f.header.id); break }
                }
            }
            if fillHits != erasingFills[id] ?? [] {
                erasingFills[id] = fillHits
                applyTapeAlpha(slot)
            }
        }
        var hit = erasing[id] ?? []
        for strip in list where !hit.contains(strip.id) && strip.touches(from: from, to: here, radius: radius) {
            hit.insert(strip.id)
        }
        guard hit != erasing[id] ?? [] else { return }
        erasing[id] = hit
        slot.tapeView?.erased = hit
        applyTapeAlpha(slot)
    }

    /// The fills the eraser has passed over on page `id` so far; the ink change of the same gesture
    /// takes them into its undo step (`commitEraseWithFills`).
    func takeErasedFills(_ id: PageID) -> Set<String> {
        erasingFills.removeValue(forKey: id) ?? []
    }

    private func finishErasing(commit: Bool) {
        eraserLast = nil
        // Fills no ink change took: erased on their own once PencilKit has finished the gesture.
        let fills = erasingFills
        erasingFills = [:]
        if commit {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for (id, ids) in fills where !ids.isEmpty { host.eraseFills(id, ids) }
                for slot in liveSlots() { applyTapeAlpha(slot) }
            }
        } else {
            for slot in liveSlots() { applyTapeAlpha(slot) }
        }
        let pending = erasing
        erasing = [:]
        #if DEBUG
        let joinOff = ProcessInfo.processInfo.arguments.contains("-mixedEraseJoinOff")
        #else
        let joinOff = false
        #endif
        // When one movement erases tape and pencil ink, a commit of the strips alone, at the lift, reloads the
        // page from the model while the ink erase of the same movement has not reached it yet (it lands 0.12 s later and reads the reloaded page), so the ink came
        // back and the erase was lost. The strips now wait for the ink erase's touch handling (the next run loop
        // turn) and land with it; with no ink erase waiting they land alone, as before.
        if commit, !joinOff {
            for (id, ids) in pending where !ids.isEmpty {
                landing[id, default: []].formUnion(ids)
                leaving[id, default: []].formUnion(ids)
            }
            DispatchQueue.main.async { [weak self] in self?.landErasedStrips() }
            return
        }
        guard let session = host.session() else { return }
        for (id, ids) in pending where !ids.isEmpty {
            if commit, let (_, page) = page(id), page.objectsWritable, var objects = page.objects,
               TapeEditing.remove(ids, from: &objects) > 0 {
                session.commitPage(id, ink: nil, objects: objects, actionName: "Erase Tape")
                    } else if let slot = stack.slot(for: id) {
                slot.tapeView?.erased = []
                applyTapeAlpha(slot)
            }
        }
    }

    /// The strips one eraser movement took: with the ink erase of the same movement when one is waiting, else alone.
    /// A PencilKit change of the movement that came first took its page's strips already (`takeLandingStrips`).
    private func landErasedStrips() {
        let pending = landing
        landing = [:]
        guard let session = host.session() else {
            for id in pending.keys { erasedStripsLanded(id) }
            return
        }
        for (id, ids) in pending where !ids.isEmpty {
            if host.joinErase(id, ids) { continue }
            if let (_, page) = page(id), page.objectsWritable, var objects = page.objects,
               TapeEditing.remove(ids, from: &objects) > 0 {
                session.commitPage(id, ink: nil, objects: objects, actionName: "Erase Tape")
                    }
            // Out of the model, or kept (the objects cannot be written): either way no longer hidden by hand.
            leaving[id] = nil
            if let slot = stack.slot(for: id) {
                slot.tapeView?.erased = erasing[id] ?? []
                applyTapeAlpha(slot)
            }
        }
    }

    /// Strips the eraser took at the lift that have not landed yet; a PencilKit change of the same movement that comes
    /// before they land takes them into its own commit (one undo step).
    func takeLandingStrips(_ id: PageID) -> Set<String> {
        landing.removeValue(forKey: id) ?? []
    }

    /// Strips that joined an ink erase landed with it (`joinErase`): they are out of the model, so they stop being
    /// hidden by hand (an undo brings them back shown), and the canvas draws again as after a tape commit.
    func erasedStripsLanded(_ id: PageID) {
        leaving[id] = nil
        if let slot = stack.slot(for: id) {
            slot.tapeView?.erased = erasing[id] ?? []
            applyTapeAlpha(slot)
        }
    }

    // MARK: Live preview

    /// The strip being drawn, with the finished strip's width and look. PencilKit's own live stroke for
    /// tape is invisible (`ToolState.pkTool`): its monoline ink is at most 4 pt wide, far thinner than tape.
    private let previewLayer: CAShapeLayer = {
        let l = CAShapeLayer()
        l.shadowColor = UIColor.black.cgColor
        l.shadowRadius = 0.6
        l.shadowOffset = CGSize(width: 0, height: 1)
        l.shadowOpacity = TapeObjectView.shadowOpacity
        return l
    }()
    private weak var previewSlot: PageSlotView?
    /// The strip being drawn (page points), from this observer's touches in both ink modes. What a
    /// frame drew of it never moves later; only its open tail follows the pen.
    private var previewTape: TapeLine?
    /// Screen points per page point of the slot the strip is drawn on.
    private var previewScale: CGFloat = 1
    /// One preview per display refresh (it was one per touch event, 220 to 240 a second on an iPad).
    private var previewLink: CADisplayLink?
    private var previewDirty = false
    /// The pen lifted: the strip waits for the stroke to be committed.
    private var previewLifted = false
    /// Nib Ink handed its stroke over before this observer saw the lift.
    private var pendingEngine: PageID?

    private func previewTouches(_ phase: UITouch.Phase, _ touches: [UITouch], tools: ToolState) {
        guard !host.isReadOnly(), let touch = touches.last, !(touch.type == .direct && !tools.fingerDraws) else {
            // A cancelled observer after Nib Ink already handed its stroke over: the strip as drawn so far.
            if let id = pendingEngine { finishEngine(id) } else { endPreview() }
            return
        }
        switch phase {
        case .began:
            let p = touch.location(in: stack.content)
            guard let slot = liveSlots().first(where: { $0.frame.contains(p) }), let id = slot.canvas.pageID,
                  let (_, page) = page(id), page.size.w > 0 else { return }
            endPreview()
            previewSlot = slot
            previewScale = slot.bounds.width / CGFloat(page.size.w)
            var line = TapeLine(width: Double(tools.tape.width))
            line.append(pagePoint(p, in: slot))
            previewTape = line
            previewTouchTime = touch.timestamp
            #if DEBUG
            Self.live = LiveStats()
            #endif
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.path = nil
            previewLayer.shadowPath = nil
            previewLayer.frame = slot.bounds
            slot.layer.addSublayer(previewLayer)
            CATransaction.commit()
            let link = EnergyRegistry.displayLink("tape", target: self, selector: #selector(previewTick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            previewLink = link
        case .moved, .ended:
            guard let slot = previewSlot, previewTape != nil else { return }
            for t in touches { previewTape?.append(pagePoint(t.location(in: stack.content), in: slot)) }
            previewTouchTime = touch.timestamp
            previewDirty = true
            guard phase == .ended else { return }
            // The lift: the strip as it ends, drawn now; it replaces the preview once the stroke is committed.
            previewLifted = true
            previewLink?.invalidate()
            previewLink = nil
            drawPreview(target: 0)
            if let id = pendingEngine { return finishEngine(id) }
            if takesEngine(slot) {
                // The engine commits in this event (`engineStroke`); a stroke it cancelled leaves the preview.
                DispatchQueue.main.async { [weak self] in self?.endPreviewIfIdle() }
            } else {
                DispatchQueue.main.async { [weak self] in self?.endPreview() }
            }
        default:
            if let id = pendingEngine { finishEngine(id) } else { endPreview() }
        }
    }

    private func pagePoint(_ p: CGPoint, in slot: PageSlotView) -> CGPoint {
        let q = slot.convert(p, from: stack.content)
        return CGPoint(x: q.x / previewScale, y: q.y / previewScale)
    }

    @objc private func previewTick(_ link: CADisplayLink) {
        guard previewDirty else { return }
        drawPreview(target: link.targetTimestamp)
    }

    /// Whether the slot's pen goes through Nib Ink's input.
    private func takesEngine(_ slot: PageSlotView?) -> Bool { slot?.canvas.inkInput.isEnabled ?? false }

    /// After a lift on Nib Ink: the commit normally ended the preview already; a stroke the engine
    /// cancelled (or one too short for a strip) leaves it, so it goes here.
    private func endPreviewIfIdle() {
        guard let slot = previewSlot, previewLifted, slot.canvas.inkInput.builder == nil else { return }
        endPreview()
    }

    /// The live strip: `previewTape`'s line, with the finished strip's look (`TapeObjectView.style`), once
    /// per display refresh (`target`, the refresh it is for; 0 at the lift).
    private func drawPreview(target: CFTimeInterval) {
        previewDirty = false
        guard let tape = previewTape else { return }
        let tools = host.tools()
        let line = tape.strip(straight: tools.straightTape, minimumLength: 0) ?? []
        previewLine = line
        let k = previewScale
        let start = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let drawn = line.map { CGPoint(x: $0.x * k, y: $0.y * k) }
        TapeObjectView.style(previewLayer, along: drawn, width: CGFloat(tools.tape.width) * k, color: tools.tape.color.uiColor.cgColor)
        CATransaction.commit()
        #if DEBUG
        Self.lastLiveEdge = (drawn, CGFloat(tools.tape.width) * k, previewLayer.lineJoin, previewLayer.miterLimit)
        #endif
        notePreviewFrame(line, frozen: tools.straightTape ? min(line.count, 1) : tape.frozen.count, start: start, target: target)
    }

    /// The newest touch's timestamp in the tape being drawn (latency of its frames).
    private var previewTouchTime: TimeInterval = 0
    /// The last frame's centre line (page points) up to its open tail: what the frame drew for good.
    private var previewFrozen: [CGPoint] = []
    private var previewFrames = 0

    #if DEBUG
    /// The last live frame's strip (layer points), its width and the live layer's edge join and
    /// miter limit, for the `tapeedge` debug verb.
    static var lastLiveEdge: (line: [CGPoint], width: CGFloat, join: CAShapeLayerLineJoin, miterLimit: CGFloat)?

    /// How far the last live frame's drawn edge reached past the strip (points on screen at that zoom), with the
    /// layer's own join: `tapeEdge=<pt>;join=<round|miter|bevel>`.
    static var liveEdgeSummary: String {
        guard let e = lastLiveEdge, e.line.count >= 2 else { return "tapeEdge=none" }
        let join: CGLineJoin = e.join == .round ? .round : e.join == .bevel ? .bevel : .miter
        let edge = TapeLook.drawnEdge(along: e.line, width: e.width, join: join, cap: .butt, miterLimit: e.miterLimit)
        let over = edge.map { TapeLook.overshoot($0, centre: e.line, width: e.width) } ?? 0
        return String(format: "tapeEdge=%.2f;join=%@;width=%.1f;points=%d", Double(over), e.join.rawValue, Double(e.width), e.line.count)
    }
    #endif

    /// One live strip frame. `line` is its centre line (page points), the first `frozen` points
    /// drawn for good (only the open tail after them may change). Counts the earlier frame's frozen points
    /// that moved, and writes a `tape` event to the field ledger (frame latency: `target`, the display
    /// refresh the frame is for, or the draw time without one, minus the newest touch's time).
    private func notePreviewFrame(_ line: [CGPoint], frozen: Int, start: CFTimeInterval, target: CFTimeInterval) {
        let end = CACurrentMediaTime()
        var moved = 0, maxMove = 0.0
        // A point past the new line's end (the old live strip dropped vertices) counts, with no distance.
        for (i, p) in previewFrozen.enumerated() {
            let d = i < line.count ? Double(hypot(line[i].x - p.x, line[i].y - p.y)) : .infinity
            if d > 0.01 { moved += 1; if d.isFinite { maxMove = max(maxMove, d) } }
        }
        let k = max(min(frozen, line.count), 0)
        var tail = 0.0
        if k > 0 { for i in k..<line.count { tail += Double(hypot(line[i].x - line[i - 1].x, line[i].y - line[i - 1].y)) } }
        previewFrozen = Array(line.prefix(k))
        previewFrames += 1
        let latency = previewTouchTime > 0 ? ((target > 0 ? target : end) - previewTouchTime) * 1000 : -1
        #if DEBUG
        Self.live.frames += 1
        if moved > 0 { Self.live.movedFrames += 1 }
        Self.live.maxMove = max(Self.live.maxMove, maxMove)
        Self.live.tailMax = max(Self.live.tailMax, tail)
        Self.live.builds.append((end - start) * 1000)
        if latency >= 0 { Self.live.latencies.append(latency) }
        #endif
        #if NIB_INK
        InkFieldRecorder.event("tape", ["f": previewFrames, "n": line.count, "frozen": k, "moved": moved,
                                        "maxMove": (maxMove * 100).rounded() / 100, "tail": (tail * 10).rounded() / 10,
                                        "build": ((end - start) * 1e5).rounded() / 100, "touch": previewTouchTime,
                                        "target": target, "lat": (latency * 100).rounded() / 100])
        #endif
    }

    /// The centre line (page points) of the last preview drawn.
    private var previewLine: [CGPoint] = []

    #if DEBUG
    /// Largest distance (page points) between the last live preview's centre line and the strip made at
    /// the lift, over both lines' points (`-NibTestHooks` status `tapeDelta`); -1 before any engine tape.
    static var lastPreviewDelta: Double = -1

    /// The live strip's frames since the last tape began (`tapelive`).
    struct LiveStats {
        var frames = 0
        /// Frames where a point an earlier frame drew for good moved, and the largest move (page points).
        var movedFrames = 0
        var maxMove = 0.0
        /// Longest open tail (page points along the line).
        var tailMax = 0.0
        /// Path build time per frame and newest touch to frame (ms).
        var builds: [Double] = []
        var latencies: [Double] = []

        var summary: String {
            func pct(_ v: [Double], _ q: Double) -> Double {
                let s = v.sorted()
                return s.isEmpty ? -1 : s[min(Int(Double(s.count - 1) * q), s.count - 1)]
            }
            return String(format: "tapeLive=frames=%d;moved=%d;maxMove=%.2f;tail=%.1f;buildP50=%.3f;buildMax=%.3f;latP50=%.1f;latP95=%.1f",
                          frames, movedFrames, maxMove, tailMax, pct(builds, 0.5), builds.max() ?? -1,
                          pct(latencies, 0.5), pct(latencies, 0.95))
        }
    }
    static var live = LiveStats()

    /// The sharpest turn (degrees) between consecutive 2 pt pieces of the last engine strip's
    /// centre line (`tapeturn`): a visible corner when large; -1 before any.
    static var lastStripTurn: Double = -1

    static func maxTurn(_ raw: [CGPoint]) -> Double {
        // Resampled every 2 page points along the line: a corner is a turn within a short distance.
        var line: [CGPoint] = []
        var carry: CGFloat = 0
        for (a, b) in zip(raw, raw.dropFirst()) {
            let l = hypot(b.x - a.x, b.y - a.y)
            guard l > 0 else { continue }
            if line.isEmpty { line.append(a) }
            var d = 2 - carry
            while d <= l {
                line.append(CGPoint(x: a.x + (b.x - a.x) * d / l, y: a.y + (b.y - a.y) * d / l))
                d += 2
            }
            carry = l - (d - 2)
        }
        if let l = raw.last { line.append(l) }
        var worst = 0.0, previous: CGVector?
        for (a, b) in zip(line, line.dropFirst()) {
            let v = CGVector(dx: b.x - a.x, dy: b.y - a.y)
            guard hypot(v.dx, v.dy) > 1e-6 else { continue }
            if let u = previous {
                let cross = u.dx * v.dy - u.dy * v.dx, dot = u.dx * v.dx + u.dy * v.dy
                worst = max(worst, abs(Double(atan2(cross, dot))) * 180 / .pi)
            }
            previous = v
        }
        return worst
    }

    static func distance(_ a: [CGPoint], _ b: [CGPoint]) -> Double {
        guard a.count > 1, b.count > 1 else { return a.isEmpty || b.isEmpty ? .infinity : 0 }
        func far(_ p: [CGPoint], from q: [CGPoint]) -> Double {
            p.map { x in zip(q, q.dropFirst()).map { a, b in
                let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                let t = l2 > 0 ? min(max(((x.x - a.x) * dx + (x.y - a.y) * dy) / l2, 0), 1) : 0
                return Double(hypot(x.x - (a.x + t * dx), x.y - (a.y + t * dy)))
            }.min() ?? .infinity }.max() ?? 0
        }
        return max(far(a, from: b), far(b, from: a))
    }
    #endif

    private func endPreview() {
        previewLink?.invalidate()
        previewLink = nil
        previewDirty = false
        previewTape = nil
        previewLifted = false
        pendingEngine = nil
        previewFrozen = []
        previewFrames = 0
        previewTouchTime = 0
        previewLine = []
        previewSlot = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.path = nil
        previewLayer.shadowPath = nil
        previewLayer.removeFromSuperlayer()
        CATransaction.commit()
    }

    // MARK: Views

    /// Revealed strips at 30% (#FE6067 over the paper reads #FAC9C2), strips the eraser is
    /// passing over hidden, in the slot's object layers.
    private func applyTapeAlpha(_ slot: PageSlotView) {
        var o: [String: CGFloat] = [:]
        for id in revealed { o[id] = 0.3 }
        if let page = slot.canvas.pageID {
            for id in erasing[page] ?? [] { o[id] = 0 }
            for id in erasingFills[page] ?? [] { o[id] = 0 }
            #if DEBUG
            let hideLeaving = !Self.flashOld
            #else
            let hideLeaving = true
            #endif
            if hideLeaving { for id in leaving[page] ?? [] { o[id] = 0 } }
            #if DEBUG
            // A strip still in the page's model, on its way out, drawn now: a flash.
            if let out = leaving[page], !out.isEmpty, let (_, p) = self.page(page),
               strips(p).contains(where: { out.contains($0.id) && o[$0.id] != 0 }) {
                Self.flashes += 1
            }
            #endif
        }
        slot.objectsBelow.alphaOverrides = o
        slot.objectsAbove.alphaOverrides = o
    }

    private func liveSlots() -> [PageSlotView] {
        stack.content.subviews.compactMap { $0 as? PageSlotView }
    }

    /// Gives every live slot a tape view showing its page's strips. Cheap when nothing changed: a slot's
    /// view keeps its page id and strips and only redraws when either differs.
    func sync(force: Bool = false) {
        for slot in liveSlots() {
            applyTapeAlpha(slot)
            guard let id = slot.canvas.pageID, let (_, page) = page(id) else {
                slot.tapeView?.isHidden = true
                continue
            }
            let list = strips(page)
            if list.isEmpty, slot.tapeView == nil { continue }
            let view = slot.tapeView ?? {
                let v = TapeLayerView()
                slot.insertSubview(v, aboveSubview: slot.objectsAbove)
                return v
            }()
            if view.superview !== slot || slot.subviews.firstIndex(of: view) ?? 0 < (slot.subviews.firstIndex(of: slot.objectsAbove) ?? 0) {
                slot.insertSubview(view, aboveSubview: slot.objectsAbove)
            }
            view.isHidden = list.isEmpty
            view.frame = slot.bounds
            view.show(page: id, size: CGSize(width: page.size.w, height: page.size.h), strips: list,
                      revealed: revealed, force: force)
        }
    }
}

extension PageSlotView {
    /// The tape drawn over this page (TapeController), if it has any.
    var tapeView: TapeLayerView? { subviews.lazy.compactMap { $0 as? TapeLayerView }.first }
}

/// One page's tape strips for accessibility ("2 tape strips", "1 revealed"). The strips themselves are
/// drawn by the objects layer (`TapeObjectView`); these shape layers are kept off screen.
final class TapeLayerView: UIView {
    private var pageID: PageID?
    private var strips: [TapeStrip] = []
    private var pageSize = CGSize(width: 1, height: 1)
    private var layers: [String: CAShapeLayer] = [:]
    private var revealed = Set<String>()
    /// Strips the eraser is passing over: hidden until the gesture ends.
    var erased = Set<String>() { didSet { if erased != oldValue { applyOpacity() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        accessibilityIdentifier = "page.tape"
        isAccessibilityElement = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(page: PageID, size: CGSize, strips new: [TapeStrip], revealed: Set<String>, force: Bool) {
        let samePage = page == pageID
        if !samePage { erased = [] }
        pageID = page
        pageSize = size
        self.revealed = revealed
        if force || !samePage || new != strips {
            strips = new
            rebuild()
        } else {
            applyOpacity()
        }
        setNeedsLayout()
    }

    func update(revealed: Set<String>) {
        self.revealed = revealed
        applyOpacity()
    }

    private func rebuild() {
        var keep: [String: CAShapeLayer] = [:]
        for strip in strips {
            let l = layers[strip.id] ?? CAShapeLayer()
            l.fillColor = nil
            l.strokeColor = strip.rgba.uiColor.cgColor
            l.lineCap = .butt
            l.lineJoin = .round
            // A soft edge under the strip.
            l.shadowColor = UIColor.black.cgColor
            l.shadowRadius = 0.8
            l.shadowOffset = CGSize(width: 0, height: 0.8)
            keep[strip.id] = l
        }
        for (id, l) in layers where keep[id] == nil { l.removeFromSuperlayer() }
        layers = keep
        drawnScale = 0
        layoutPaths()
        applyOpacity()
        accessibilityLabel = strips.isEmpty ? nil : "\(strips.count) tape strip\(strips.count == 1 ? "" : "s")"
    }

    private var drawnScale: CGFloat = 0

    /// Paths in slot points (not a scaled layer), so strips stay sharp at every zoom bake.
    private func layoutPaths() {
        let s = pageSize.width > 0 ? bounds.width / pageSize.width : 1
        guard s > 0, s != drawnScale else { return }
        drawnScale = s
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for strip in strips {
            guard let l = layers[strip.id] else { continue }
            l.frame = bounds
            let path = UIBezierPath()
            path.move(to: CGPoint(x: strip.points[0].x * s, y: strip.points[0].y * s))
            for p in strip.points.dropFirst() { path.addLine(to: CGPoint(x: p.x * s, y: p.y * s)) }
            l.path = path.cgPath
            l.lineWidth = strip.width * s
        }
        CATransaction.commit()
    }

    private func applyOpacity() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, l) in layers {
            l.opacity = erased.contains(id) ? 0 : revealed.contains(id) ? 0.3 : 1
            l.shadowOpacity = revealed.contains(id) ? 0 : 0.12
        }
        CATransaction.commit()
        accessibilityValue = "\(layers.keys.filter { revealed.contains($0) }.count) revealed"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutPaths()
    }
}
