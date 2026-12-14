import UIKit
import os
import NibFormat
import NibEditing
import NibStroke
import NibInk
import NibInkFile

/// The editor side of Nib's own stroke engine (ball pen on notebook pages).
/// A page's ink is Nib's own model (`NibDrawing`): this file commits a finished engine stroke
/// to it and erases engine strokes.
extension EditorViewController {
    /// Engine state for the test hooks: `nib` when the current tool draws through Nib's engine, `none` when it draws
    /// nothing (eraser, lasso, laser, or no Metal renderer). PencilKit never draws.
    var inkEngineStatus: String {
        let engine = (session?.pages ?? []).reduce(0) { n, p in
            n + (p.ink?.count ?? 0)
        }
        var line = "\(stack.engineStyle != nil ? "nib" : "none");estrokes=\(engine);eframes=\(InkSurfaceView.framesPresented)"
        if InkLatency.isEnabled { line += ";lat=\(InkLatency.summary)" }
        #if DEBUG
        if InkReplayDriver.requested != nil { line += ";replay=\(InkReplayDriver.status)" }
        #endif
        return line
    }

    /// Hooks the stack's engine callbacks to the editor. Called once when the editor sets up the stack.
    func connectInkEngine() {
        stack.onEngineStroke = { [weak self] id, stroke in self?.commitEngineStroke(id, stroke) }
        stack.onEraserTouches = { [weak self] id, phase, points in self?.engineEraserTouches(id, phase, points) }
        #if DEBUG
        // The on-device replay harness (`-NibInkReplay`).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            InkReplayDriver.startIfRequested(editor: self)
            // `-NibInkMemoryLog` prints the footprint 4 s after the editor opened.
            if ProcessInfo.processInfo.arguments.contains("-NibInkMemoryLog") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    guard let self else { return }
                    let t = InkSurfaceView.totalTextureBytes
                    print(String(format: "[ink] memory editor open, engine %@: footprint %.1f MB, finished ink drawables %.1f MB (%d views)",
                                 stack.engineStyle != nil ? "on" : "off", InkRunReport.footprintMB(),
                                 Double(t.bytes) / 1_048_576, t.views))
                }
            }
        }
        #endif
    }

    /// The page the ink harness replays onto: the current one.
    var currentPageIDForInk: PageID? {
        guard let s = session, stack.currentIndex < s.pages.count else { return nil }
        return s.pages[stack.currentIndex].id
    }

    /// Pushes the current tool's engine style (or none) to the page stack. Part of `applyTools`.
    func applyInkEngineTool() {
        let style = Self.inkEngineStyle(for: tools)
        stack.engineStyle = style
        stack.enginePrediction = tools.reducesLatency(.pen)
        // Nib's hover shadow shows the engine tool's nib, size and colour,
        // at the width a stroke on the current page gets (pen widths scale with the page). Tape has
        // none; the eraser's ring is sized when it shows (`hoverShadowLook`).
        let rects = stack.layout.rects, i = stack.currentIndex
        let pageWidth = rects.indices.contains(i) ? Double(rects[i].width) : InkEngine.referencePageWidth
        inkState.hoverLook = tools.tool == .tape ? nil : style.map { Self.hoverLook(InkEngine.style($0, pageWidth: pageWidth)) }
        // Every tool change re-applies the shadow's switch (whiteboard canvases still have PencilKit's hover).
        HoverShadow.applyAll()
    }

    /// The engine dash for a Stroke Settings style (nil: solid).
    static func penDash(_ d: ShapeDash) -> StrokeDash? {
        switch d {
        case .dashed: .dashed
        case .dotted: .dotted
        case .dashDotted: .dashDotted
        default: nil
        }
    }

    /// The hover shadow for a stroke style: the engine's nib for the tool (`HoverNib`) in the colour
    /// the engine draws (the highlighter's is its swatch at its opacity, as `InkHighlightSurface` draws it).
    static func hoverLook(_ style: StrokeStyle) -> HoverShadow.Look {
        let c = style.tool == .highlighter ? InkHighlightSurface.ink(style.color) : style.color
        return HoverShadow.Look(nib: HoverNib.ink(style), color: UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a))
    }

    /// The engine style for the editor's tool, nil for tools that draw no ink (eraser, lasso) or when Nib Ink cannot
    /// draw: InkEngine's per-tool styles, plus Draw Shape. Draw Shape draws even-width lines, which is the
    /// ball pen's look, at the Draw Shape preset's width and colour and without the pen's feel. Its strokes are
    /// stored as ball pen strokes.
    ///
    /// Tape takes the pen through the engine input too, so its points are the engine's: the
    /// live strip (`TapeController`'s preview) and the strip made at the lift come from the same points.
    /// Its engine stroke is fully transparent: the strip preview is what shows, and the stroke never
    /// reaches the ink (`commitEngineStroke` hands it to the tape).
    static func inkEngineStyle(for tools: ToolState) -> StrokeStyle? { InkEngine.editorStyle(for: tools) }

    /// Draw and Hold on Nib Ink: the stroke under the resting pen as a tagged engine stroke, from the live
    /// builder's shaped points (what the page shows), else from `fallback` (tracked points and seconds
    /// since the stroke began) at the style's radius. The snap replaces it, keeping its tag and colour.
    func engineHoldStroke(_ style: StrokeStyle, canvas: PageCanvasView, fallback: [(CGPoint, TimeInterval)]) -> EngineStroke {
        var points = canvas.inkInput.builder?.committedPoints ?? []
        if points.count < 2 {
            let r = BallPen.radius(width: style.width)
            points = fallback.map { StrokePoint(x: Double($0.0.x), y: Double($0.0.y), t: $0.1, r: r, force: 1) }
        }
        return EngineStroke(tool: style.tool, color: style.color, width: style.width, points: points)
    }

    /// A finished engine stroke goes through the same path as a PencilKit stroke (Draw and Hold, pen
    /// gestures, undo, save), as the page's last stroke; the model then keeps engine strokes first.
    ///
    /// Pen lift stays cheap: the stroke goes to the slot at once
    /// (the display core already shows it with the same pieces, so no pixel changes; there is no
    /// settle delay), and the model commit (pen gestures, snapping, undo, save) runs on the
    /// next run loop turn, after this frame. Anything that needs the model in order first calls
    /// `flushPendingEngineCommit()`.
    func commitEngineStroke(_ id: PageID, _ stroke: EngineStroke?) {
        flushPendingEngineCommit()
        // No live slot for the page: PageStackView already dropped the ended stroke from the slot that drew
        // it (`input.onFinish`), so there is nothing on screen to drop here.
        guard let slot = stack.slot(for: id) else { return }
        let canvas = slot.canvas
        guard let stroke, !stroke.points.isEmpty, let s = session, let i = s.index(of: id), s.pages[i].isWritable,
              !stack.isInkBlocked else {
            canvas.strokeTracker.cancel()
            // A cancelled stroke (nil) already left the live view.
            if stroke != nil { slot.dropEngineLive() }
            return
        }
        // Tape on Nib Ink: the stroke leaves the surface and becomes a strip (one undo step, no ink).
        if tools.tool == .tape {
            canvas.strokeTracker.cancel()
            slot.dropEngineLive()
            tape.engineStroke(id, points: stroke.pagePoints.map { CGPoint(x: $0.x, y: $0.y) })
            return
        }
        let state = Self.inkSignposter.beginInterval("ink.commit.lift")
        let start = CACurrentMediaTime()
        // The canvas holds no strokes: this stroke is the first the tracker counts.
        let finished = canvas.strokeTracker.drawingChanged(strokeCount: 1, now: start)
        let created = Date()
        slot.appendEngineStroke(stroke, createdAt: created)
        inkState.commit = .init(page: id, decoded: stroke, createdAt: created, finished: finished, start: start)
        DispatchQueue.main.async { [weak self] in self?.flushPendingEngineCommit() }
        Self.inkSignposter.endInterval("ink.commit.lift", state)
    }

    /// The model part of a pen lift (see `commitEngineStroke`); does nothing when none is pending.
    func flushPendingEngineCommit() {
        // A finished engine erase waits 0.12 s before it lands (`engineInkEraserTouches`). Undo, redo,
        // close and backgrounding flush here, so it lands now instead of being dropped.
        if let p = inkState.pending {
            p.work.cancel()
            flushPendingEngineErase()
        }
        flushModelCommit()
    }

    /// The model part of one pen lift (`inkState.commit`), if any.
    private func flushModelCommit() {
        guard let c = inkState.commit else { return }
        inkState.commit = nil
        let state = Self.inkSignposter.beginInterval("ink.commit.model")
        defer { Self.inkSignposter.endInterval("ink.commit.model", state) }
        guard let slot = stack.slot(for: c.page) else {
            // The slot went away first (scrolled off and recycled): the model still gets the stroke.
            guard let s = session, let i = s.index(of: c.page), let d = s.pages[i].ink else { return }
            session?.userChanged(c.page, to: d.appending(c.decoded, createdAt: c.createdAt))
            scheduleThumbnailRefresh(c.page)
            refresh()
            return
        }
        // The new stroke must be the page's last for Draw and Hold and pen gestures. The slot already
        // shows it as its last engine stroke, unless the page was reloaded in between.
        let shown = slot.engineDecoded.last == c.decoded
        let drawing = shown ? slot.model : slot.model.appending(c.decoded, createdAt: c.createdAt)
        processInk(c.page, drawing: drawing, finished: c.finished, canvas: slot.canvas, changeStart: c.start)
    }

    nonisolated static let inkSignposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "ink")

    // MARK: Erasing engine strokes

    /// The eraser filter rows that engine strokes can fall in (every engine tool's `filterTool`).
    static let engineFilterTools: [ToolState.Tool] = [.pen, .highlighter, .pencil]

    /// The eraser's radius in page points: its size on screen (the ring PencilKit draws) at the current zoom.
    var engineEraserRadius: Double {
        tools.eraserRadius(screenScale: Double(stack.bakedScale * stack.scroll.zoomScale))
    }

    /// Eraser touches on a page: the page's strokes are erased here. Stroke mode removes touched strokes; Standard
    /// and Precision cut them where the eraser passed. The page shows the result at once; the model takes it when the
    /// eraser lifts.
    ///
    /// For speed, the gesture builds a grid of the page's stroke bounds once when the eraser
    /// goes down (`StrokeErasing.Session`); each move tests exactly only the strokes in the cells it
    /// covers, and the finished-ink layer re-renders only the changed strokes' rect.
    func engineEraserTouches(_ id: PageID, _ phase: UITouch.Phase, _ points: [CGPoint]) {
        eraserCircleTouches(id, phase, points)
        engineInkEraserTouches(id, phase, points)
        // Auto-Deselect: PencilKit's tool-use callback goes back to the tool before the eraser only for
        // its own eraser; with Nib's eraser its drawing gesture is off and the callback never comes, so the lift does it.
        if phase == .ended, stack.nibErases {
            var t = tools
            if t.finishedErasing() { DispatchQueue.main.async { [weak self] in self?.apply(t) } }
        }
    }

    private func engineInkEraserTouches(_ id: PageID, _ phase: UITouch.Phase, _ points: [CGPoint]) {
        guard tools.tool == .eraser, Self.engineFilterTools.contains(where: tools.eraserErases), !stack.isInkBlocked,
              let s = session, let i = s.index(of: id), s.pages[i].isWritable, let slot = stack.slot(for: id) else {
            if phase == .cancelled || phase == .ended { inkState.erase = nil }
            return
        }
        switch phase {
        case .began:
            flushPendingEngineCommit()
            // The last gesture's grid is reused while the page's strokes are still the ones it ended
            // with (the slot shares their storage); otherwise one is built from the cached bounds.
            let cached = inkState.eraseCache.flatMap { $0.page == id ? $0.session : nil }
            inkState.eraseCache = nil
            guard let begun = slot.ink.beginErase(cached: cached) else { inkState.erase = nil; return }
            var e = begun
            e.last = points.last
            inkState.erase = .init(page: id, gesture: e)
            eraseEngine(along: points, slot: slot)
        case .moved:
            eraseEngine(along: points, slot: slot)
        case .ended:
            eraseEngine(along: points, slot: slot)
            guard let e = inkState.erase, e.page == id else { inkState.erase = nil; return }
            inkState.erase = nil
            inkState.eraseCache = .init(page: id, session: e.gesture.session)
            guard e.gesture.changed else { return }
            // The gesture lands a moment after the lift, as when PencilKit still reported its own part then (stage
            // 5e keeps the timing; tape strips and fills of the same movement join it).
            let work = DispatchWorkItem { [weak self] in self?.flushPendingEngineErase() }
            inkState.pending = .init(page: id, work: work, eraser: tools)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        default:
            if let e = inkState.erase, e.page == id { slot.ink.cancelErase(e.gesture) }
            inkState.erase = nil
        }
    }

    private func eraseEngine(along points: [CGPoint], slot: PageSlotView) {
        // Taken out of the state while it changes, so its arrays are changed in place, not copied.
        guard var e = inkState.erase, !points.isEmpty else { return }
        inkState.erase = nil
        defer { inkState.erase = e }
        let state = Self.inkSignposter.beginInterval("ink.erase")
        defer { Self.inkSignposter.endInterval("ink.erase", state) }
        let rule = EraserRule(tools)
        slot.ink.erase(&e.gesture, along: points, radius: engineEraserRadius, mode: EngineInkLayer.eraseMode(tools),
                       erases: { rule.takes($0) })
    }

    func flushPendingEngineErase() {
        guard let p = inkState.pending else { return }
        inkState.pending = nil
        landEngineErase(p)
    }

    /// Commits a waiting engine erase from the slot, with the fills and tape strips that joined it (one step).
    /// Strips that joined stop being hidden whatever the commit did (a page whose objects cannot be
    /// written, or a closing notebook, keeps them, and they must show).
    func landEngineErase(_ p: InkEditorState.Pending) {
        defer { if !p.tape.isEmpty { tape.erasedStripsLanded(p.page) } }
        guard let slot = stack.slot(for: p.page) else { return }
        let after = slot.model
        // Shape fills the gesture passed over, or whose outline it took, go in the same undo step.
        if let s = session, let i = s.index(of: p.page),
           commitEraseWithFills(p.page, before: s.pages[i].ink ?? NibDrawing(), after: after, touched: p.fills,
                                tape: p.tape, eraser: p.eraser) {
            scheduleThumbnailRefresh(p.page)
            refresh()
            return
        }
        session?.userChanged(p.page, to: after)
        scheduleThumbnailRefresh(p.page)
        refresh()
    }

    /// The tape controller's eraser saw these fills under the gesture: when an engine erase of the page is
    /// waiting to land, they join it (one undo step). False when nothing is waiting.
    func joinPendingEngineErase(_ id: PageID, fills: Set<String> = [], tape strips: Set<String> = []) -> Bool {
        guard inkState.pending?.page == id else { return false }
        inkState.pending?.fills.formUnion(fills)
        inkState.pending?.tape.formUnion(strips)
        return true
    }
}

/// Per-editor engine state (kept in an associated holder because extensions cannot add stored properties).
@MainActor
final class InkEditorState {
    struct Erase {
        var page: PageID
        /// The gesture's engine part (`EngineInkLayer.erase`).
        var gesture: EngineInkLayer.EngineErase
    }
    /// A pen lift whose model commit runs on the next run loop turn.
    struct Commit {
        var page: PageID
        var decoded: EngineStroke
        var createdAt: Date
        var finished: StrokeTracker.Finished?
        var start: CFTimeInterval
    }
    struct Pending {
        var page: PageID
        var work: DispatchWorkItem
        /// Shape fills the same gesture passed over (`joinPendingEngineErase`).
        var fills: Set<String> = []
        /// The eraser's settings at the gesture (mode, filter): the fill rule uses them even when the tool
        /// changed before the erase landed.
        var eraser: ToolState? = nil
        /// Tape strips the same movement passed over. They land with the ink in one
        /// commit: a tape commit of its own reloads the page from the model before the ink erase reached it.
        var tape: Set<String> = []
    }
    struct EraseCache {
        var page: PageID
        var session: StrokeErasing.Session
    }
    var erase: Erase?
    /// The hover shadow's look for this editor (`HoverShadowHost`).
    var hoverLook: HoverShadow.Look?
    var pending: Pending?
    var commit: Commit?
    /// The last eraser gesture's session (its grid), reused by the next gesture on the same page.
    var eraseCache: EraseCache?
}

extension EditorViewController: HoverShadowHost {
    /// The eraser's ring is as wide as what it erases now (`engineEraserRadius`), read at every hover sample so
    /// a size or zoom change shows at once.
    var hoverShadowLook: HoverShadow.Look? {
        Self.hoverShadowLook(tools, eraserRadius: engineEraserRadius, engineLook: inkState.hoverLook)
    }

    /// The tool shadow's silhouette (`ToolShadowModel`): the held tool's own, a plain stylus for the tools that only
    /// point. Every eraser mode is Nib's, so PencilKit casts no eraser shadow of its own.
    var toolShadowSilhouette: ToolSilhouette? {
        ToolSilhouette.held(tools, laser: topBar.activeItem == .laser, objectsMode: objects.mode)
    }

    /// The hover shadow's look for `tools` (`hoverShadowLook`), the eraser's sized by `eraserRadius` (page points).
    static func hoverShadowLook(_ tools: ToolState, eraserRadius: Double, engineLook: HoverShadow.Look?) -> HoverShadow.Look? {
        if tools.tool == .eraser {
            // The Stroke eraser takes whole strokes: a small x marks the point.
            if !tools.eraserMode.hasSizes { return HoverShadow.Look(nib: .strokeEraser, color: HoverShadow.ringStroke) }
            return HoverShadow.Look(nib: .eraser(diameter: 2 * eraserRadius), color: HoverShadow.ringStroke)
        }
        return engineLook
    }
}

extension ToolSilhouette {
    /// The tool shadow's silhouette (`ToolShadowModel`) for the held tool, a plain stylus for the tools that only point
    /// (notebooks and whiteboards). Every eraser mode is Nib's, so PencilKit casts no eraser
    /// shadow of its own.
    static func held(_ tools: ToolState, laser: Bool, objectsMode: ObjectsController.Mode) -> ToolSilhouette? {
        if laser { return .laser }
        switch objectsMode {
        case .text, .shape, .sticky: return .stylus
        case .off, .lasso: break
        }
        switch tools.tool {
        case .pen:
            switch tools.penType {
            case .ball: return .ballPen
            case .fountain: return .fountainPen
            case .brush: return .brushPen
            }
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .tape: return .tape
        // Draw Shape draws the ball pen's even line.
        case .drawShape: return .ballPen
        case .eraser:
            switch tools.eraserMode {
            case .precision: return .eraserPrecision
            case .standard: return .eraser
            case .stroke: return .eraserStroke
            }
        case .lasso: return .stylus
        }
    }
}

extension EditorViewController {
    private static var inkStateKey: UInt8 = 0
    var inkState: InkEditorState {
        if let s = objc_getAssociatedObject(self, &Self.inkStateKey) as? InkEditorState { return s }
        let s = InkEditorState()
        objc_setAssociatedObject(self, &Self.inkStateKey, s, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return s
    }
}

#if DEBUG
extension EditorViewController {
    /// DEBUG `-NibInjectEngine <n>`: `debug.inject` fills the current page with `n` handwriting-like ball
    /// pen engine strokes (about 120 points each, rows of words) in one undo step, a dense page for the
    /// device budgets. Nil when the argument is absent.
    static var injectEngineCount: Int? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInjectEngine"), i + 1 < args.count, let n = Int(args[i + 1]), n > 0
        else { return nil }
        return n
    }

    func injectEngineStrokes(_ count: Int, page id: PageID? = nil) {
        guard let session, stack.currentIndex < session.pages.count else { return }
        let page = id.flatMap { id in session.pages.first { $0.id == id } } ?? session.pages[stack.currentIndex]
        guard var drawing = page.ink else { return }
        let style = StrokeStyle(tool: .ballPen, color: .inkBlack, width: 1.8, stabilization: 0)
        let w = Double(page.size.w), h = Double(page.size.h)
        let wordWidth = 30.0, rowHeight = 16.0, margin = 40.0
        let perRow = max(1, Int((w - 2 * margin) / (wordWidth + 8)))
        for k in 0..<count {
            // Rows wrap to the top again, 5 pt lower each pass, when the page is full.
            let rows = max(1, Int((h - 2 * margin - 20) / rowHeight))
            let row = k / perRow, col = k % perRow
            let x0 = margin + Double(col) * (wordWidth + 8)
            let y0 = margin + 20 + Double(row % rows) * rowHeight + Double(row / rows) * 5
            let loops = 3.0 + Double(k % 3)
            let s = SyntheticInk.stroke(name: "word", duration: 0.5, seed: UInt64(k + 1)) { u in
                let a = 2 * Double.pi * loops * u
                return (x0 + wordWidth * u + 3 * sin(a), y0 - 2 * sin(.pi * u) - 3 * (1 - cos(a)))
            }
            var b = StrokeBuilder(style: style)
            b.add(s.samples)
            if let e = b.finish() { drawing.append(e) }
        }
        session.commit(page.id, to: drawing, actionName: "Ink")
    }

    /// Debug command `shade <slot> <altitude deg>` (#60 device proof, pencil erase grain): one graphite stroke of
    /// back-and-forth shading (14 legs of 40 pt, 3 pt apart, 150 pt/s, force 0.8) at that slot and altitude, at page
    /// point (200, 260), committed to the current page through the normal undo and save path.
    func debugPencilShade(slot: Double, altitude: Double) -> Bool {
        guard let session, stack.currentIndex < session.pages.count else { return false }
        let page = session.pages[stack.currentIndex]
        guard let drawing = page.ink else { return false }
        let style = StrokeStyle(tool: .pencil, color: .inkBlack,
                                width: PencilGrain.lineWidth(slot: slot, pageWidth: Double(page.size.w)))
        var path: [CGPoint] = []
        for leg in 0..<14 {
            for k in 0..<40 {
                let u = Double(k) / 39
                path.append(CGPoint(x: 200 + Double(leg) * 3 + 1.5 * u, y: 260 + (leg % 2 == 0 ? 40 * u : 40 * (1 - u))))
            }
        }
        var samples: [InkSample] = []
        var t = 0.0, last = path[0]
        for p in path {
            t += hypot(p.x - last.x, p.y - last.y) / 150
            last = p
            samples.append(InkSample(x: p.x, y: p.y, t: t, force: 0.8, altitude: altitude, azimuth: 0.6))
        }
        var builder = StrokeBuilder(style: style)
        builder.add(samples)
        guard let e = builder.finish() else { return false }
        session.commit(page.id, to: drawing.appending(e), actionName: "Ink")
        return true
    }

    /// Scene step `inkline:x1,y1,x2,y2`: one straight stroke from `a` to `b` (page points) with the
    /// current tool on Nib Ink, committed to the current page. False when the tool does not draw with Nib Ink.
    func debugInkLine(_ a: CGPoint, _ b: CGPoint) -> Bool {
        guard let session, stack.currentIndex < session.pages.count else { return false }
        let page = session.pages[stack.currentIndex]
        guard let drawing = page.ink, let base = InkEngine.style(for: tools) else { return false }
        let style = InkEngine.style(base, pageWidth: Double(page.size.w))
        let s = SyntheticInk.stroke(name: "line", duration: 0.4, seed: 1) { u in
            (Double(a.x + (b.x - a.x) * u), Double(a.y + (b.y - a.y) * u))
        }
        var builder = StrokeBuilder(style: style)
        builder.add(s.samples)
        guard let e = builder.finish() else { return false }
        session.commit(page.id, to: drawing.appending(e), actionName: "Ink")
        return true
    }
}
#endif

#if DEBUG
extension EditorViewController {
    /// `debug.cmd` `edash`: the current page's last engine stroke as saved (decoded from the page's
    /// drawing): its dash (`solid`, `dashed`, `dotted`) and pattern size in page points, the pieces it draws
    /// and the pieces of its whole line, and the current engine style's dash.
    func engineDashCommand() -> String {
        flushPendingEngineCommit()
        guard let s = session, stack.currentIndex < s.pages.count else { return "no page" }
        let strokes = s.pages[stack.currentIndex].ink?.strokes ?? []
        let style = stack.engineStyle?.dash.map { "\($0)" } ?? "solid"
        guard let last = strokes.last else { return "edash=none;style=\(style)" }
        let line = QuadFitter.segments(last.pagePoints, nibRatio: last.nibRatio)
        // Centre-line length of the pieces drawn and of the whole line (8 chords per piece): a dashed or dotted stroke
        // draws a part of its line. Piece counts alone can come out equal by chance.
        func length(_ pieces: [QuadSegment]) -> Double {
            pieces.reduce(0) { sum, q in
                var l = 0.0, prev = q.p0
                for k in 1...8 {
                    let t = CGFloat(k) / 8, u = 1 - t
                    let p = CGPoint(x: u * u * q.p0.x + 2 * u * t * q.p1.x + t * t * q.p2.x,
                                    y: u * u * q.p0.y + 2 * u * t * q.p1.y + t * t * q.p2.y)
                    l += hypot(p.x - prev.x, p.y - prev.y)
                    prev = p
                }
                return sum + l
            }
        }
        return String(format: "edash=%@;unit=%.3f;drawn=%d;line=%d;tool=%@;style=%@;dlen=%.1f;llen=%.1f",
                      last.dash.map { "\($0.kind)" } ?? "solid", last.dash?.unit ?? 0, last.segments.count, line.count,
                      "\(last.tool)", style, length(last.segments), length(line))
    }

    /// `debug.cmd` `hover <x> <y> <zOffset> [roll]` (x and y as fractions of the current page canvas; WDA and
    /// XCUITest cannot hover; roll in radians as a Pencil Pro reports it): places the hover shadow as a hover
    /// event would, then answers whether it shows, its diameter and opacity, its nib (`shape`
    /// round, ellipse or ring, `major` and `minor` axes in canvas points, `angle` of the major axis in
    /// degrees, the fill and outline colours as hex with alpha, and `edw`, the engine's own stroke width for
    /// the tool in canvas points, 0 when none), PencilKit's hover state on that canvas and the engine's frame
    /// count (D13: hovering presents no ink). `hover end` hides it; `hover state` only reports.
    func hoverShadowCommand(_ args: [String]) -> String {
        guard let s = session, stack.currentIndex < s.pages.count, let slot = stack.slot(for: s.pages[stack.currentIndex].id) else {
            return "no page"
        }
        let canvas = slot.canvas
        let h = canvas.hoverShadow
        if args.first == "end" {
            h.hide()
        } else if args.first == "tracereset" {
            HoverShadow.trace = .init()
        } else if args.first == "grace" {
            HoverShadow.liftGraceOverride = args.count > 1 ? Double(args[1]) : nil
        } else if args.first == "state" {
            // Reads only: what the live paths (tool change, engine watch, settings) left behind.
        } else {
            // `roll` may be `-` (no Pencil Pro); azimuth and altitude in radians (the rest pose without them). A last
            // word `text`, `shape` or `sticky` puts the page in that object mode first: in those modes the DEBUG field
            // cannot take the keyboard, so a test sets the mode and hovers in one command.
            var args = args
            // `hover win <x> <y> ...`: x and y in window points (a UI test lands a touch exactly there).
            let inWindow = args.first == "win"
            if inWindow { args.removeFirst() }
            let modes: [String: ObjectsController.Mode] = ["text": .text, "shape": .shape, "sticky": .sticky]
            if let last = args.last, let mode = modes[last] {
                args.removeLast()
                objects.setMode(mode)
            }
            let v = args.map { $0 == "-" ? Double.nan : (Double($0) ?? .infinity) }
            guard [3, 4, 6].contains(v.count), !v.contains(.infinity) else {
                return "usage: hover [win] <x> <y> <z> [roll [azimuth altitude]] | hover end | hover tracereset"
            }
            h.applySystemHover()
            let b = canvas.bounds
            let roll = v.count >= 4 && !v[3].isNaN ? v[3] : nil
            let at = inWindow ? canvas.convert(CGPoint(x: v[0], y: v[1]), from: nil) : CGPoint(x: b.minX + b.width * v[0], y: b.minY + b.height * v[1])
            h.hoverSample(at: at, zOffset: v[2], roll: roll,
                          azimuth: v.count == 6 ? CGFloat(v[4]) : PencilPose.restAzimuth,
                          altitude: v.count == 6 ? CGFloat(v[5]) : PencilPose.restAltitude)
        }
        let d = h.dot.bounds.width
        func hex(_ c: CGColor?) -> String {
            guard let c, let rgb = c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
                  let p = rgb.components, p.count >= 4 else { return "none" }
            return p.prefix(4).map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        }
        // The engine's width for the current tool on this page, in canvas points (the look's source).
        let engineWidth = stack.engineStyle.map { InkEngine.style($0, pageWidth: Double(s.pages[stack.currentIndex].size.w)).width } ?? 0
        let n = h.drawn
        let head = String(format: "hover=%@;d=%.2f;alpha=%.2f;shape=%@;major=%.2f;minor=%.2f;angle=%.1f;fill=%@;line=%@;edw=%.2f;erd=%.2f;",
                          h.isShowing ? "shown" : "hidden", d, h.dot.opacity, n.shape, n.major, n.minor, n.angle * 180 / .pi,
                          hex(h.dot.fillColor), hex(h.dot.strokeColor), engineWidth * canvas.zoomScale,
                          2 * engineEraserRadius * Double(canvas.zoomScale))
        let ts = h.toolShadow
        let shadow = String(format: "tshadow=%@;tsil=%@;tlen=%.1f;tangle=%.1f;tblur=%.2f;tbarrel=%.2f;topacity=%.4f;tshown=%d;pkdraw=%d;",
                            ts.isShowing ? "shown" : "hidden", h.silhouette?.rawValue ?? "none", ts.drawn.length,
                            ts.drawn.angle * 180 / .pi, ts.drawn.blur, ts.drawn.barrelBlur, ts.drawn.opacity, ts.shownCount,
                            0)
        let t = HoverShadow.trace
        let contact = String(format: "pendown=%d;csamples=%d;cshown=%d;cms=%.3f;cmax=%.3f;lands=%d;landjump=%.2f;lifts=%d;liftjump=%.2f;inkframes=%d;behind=%d;rebuilds=%d;tx=%.1f;ty=%.1f;",
                             h.penDown ? 1 : 0, t.samples, t.shown, t.samples > 0 ? t.totalMs / Double(t.samples) : 0, t.maxMs,
                             t.lands, t.landJump, t.lifts, t.liftJump, t.inkFrames, t.behind, ts.rebuilds,
                             ts.layer.position.x, ts.layer.position.y)
        return head + shadow + contact + String(format: "pkhover=%@;pkrec=%d;eframes=%d;ctool=%@;contact=%d;touches=%d;moves=%d;visibleDown=%d;showingAtTouch=%d",
                      HoverShadow.systemHoverRecognizers(in: canvas).contains(where: \.isEnabled) ? "on" : "off",
                      HoverShadow.systemHoverRecognizers(in: canvas).count, InkSurfaceView.framesPresented,
                      "none", h.inContact ? 1 : 0, h.contactCount,
                      h.movesDuringContact, h.visibleDuringContact, h.showingAtLastContact ? 1 : 0)
    }
}
#endif

#if DEBUG
extension EditorViewController {
    /// `debug.cmd canvastool`: what the current page canvas holds for PencilKit. The canvas is a plain
    /// view: no PencilKit tool (`none`), no PencilKit drawing gesture and no PencilKit strokes; `nibErases` says
    /// whether the eraser is Nib's (every mode).
    func debugCanvasTool() -> String {
        guard let s = session, stack.currentIndex < s.pages.count, stack.slot(for: s.pages[stack.currentIndex].id) != nil
        else { return "canvastool=none" }
        return "canvastool=none;pkgesture=0;nibErases=\(stack.nibErases ? 1 : 0);pkcuts=0;pkstrokes=0"
            + ";radius=\(String(format: "%.1f", engineEraserRadius))"
    }

    /// `debug.cmd canvashost`: the current page canvas's class, whether it is a `PKCanvasView` (looked
    /// up by name, no PencilKit import), how many PencilKit gesture recognisers (class name `PK...`) are on it or its
    /// subviews, whether it is a scroll view, an accessibility element, and could pinch itself.
    func debugCanvasHost() -> String {
        guard let s = session, stack.currentIndex < s.pages.count, let slot = stack.slot(for: s.pages[stack.currentIndex].id)
        else { return "canvashost=none" }
        let canvas = slot.canvas
        let view: UIView = canvas
        let isPencilKit = NSClassFromString("PKCanvasView").map { view.isKind(of: $0) } ?? false
        var recognizers = 0
        func walk(_ v: UIView) {
            recognizers += (v.gestureRecognizers ?? []).filter { NSStringFromClass(type(of: $0)).hasPrefix("PK") }.count
            v.subviews.forEach(walk)
        }
        walk(view)
        return "canvashost=\(type(of: canvas));pkcanvas=\(isPencilKit ? 1 : 0);pkrecognizers=\(recognizers)"
            + ";scroll=\(view is UIScrollView ? 1 : 0);ax=\(view.isAccessibilityElement ? 1 : 0)"
            + ";pinch=\(canvas.canPinchItself ? 1 : 0)"
    }
}
#endif
