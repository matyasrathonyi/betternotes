import UIKit
import NibPerf

/// What the visible pages show after a zoom's bake (`PageStackView.zoomReadiness`).
struct ZoomReadiness {
    /// Every visible page's ink was drawn at the baked camera at full density (or the page has none).
    var ink: Bool
    /// At least one visible page's ink was drawn at the baked camera at full density.
    var anyInk: Bool
    /// Every visible page's paper tiles cover its visible part (`PaperView`).
    var paper: Bool
    var pages: Int
    var strokes: Int
    /// The paper kind of the visible pages (`blank`, `template`, `pdf`, `image`, `cover`), `mixed` when they differ.
    var paperKind: String
}

/// Always-on `zoom` field event (NIB_INK builds: Debug and the field install; no launch flag), one per pinch.
///
/// Why: the black-box bench (iPad Pro 11 M4) timed zoom from the WDA request to the
/// final sharp frame and found Nib about 0.5 s too slow. The bench cannot tell where that time goes: before the pinch is
/// recognised, during it, or after the fingers lift. This event times every step from inside the app:
///
/// - `downToBeganMs`: first finger of the gesture down (the touch's own timestamp) to UIKit beginning the zoom.
/// - `beganToStepMs`: zoom began to its first zoom step (the first camera the pinch moves).
/// - `pinchMs`: zoom began to the lift (the pinch recogniser ended).
/// - After the lift (all `ms` from the lift): `settleMs` / `snapMs` (Nib's own animation after the lift, if one ran:
///   back into the scroll range, or the width or fit snap), `bakeMs` (the zoom was applied to the layout),
///   `firstInkMs` (the first visible page drew its ink at the baked camera at full density), `inkMs` (every visible
///   page did), `paperMs` (every visible page's paper tiles cover its visible part), `sharpMs` (the later of ink and
///   paper: the final sharp picture).
/// - `from`, `to`: zoom factor (times fit) at the start and after the bake; `dir` in or out; `scale` (screen points
///   per page point after the bake); `pages`, `strokes`, `paper` (kind) of the visible pages.
/// - `end`: `complete`, `timeout` (5 s after the lift; the missing steps are absent), `replaced` (a new pinch began).
/// - Frame times (PDF text sharp during a pinch): the display link's frame intervals on the main thread,
///   during the pinch (`pinchFrames`, `pinchP50Ms`, `pinchP95Ms`, `pinchMaxMs`, `pinchLong`: intervals over 1.5 refresh
///   periods, `refreshMs`) and from the lift to the end (`afterP95Ms`, `afterMaxMs`, `afterLong`).
/// - Memory: `footStartMB`, `footPeakMB` (process footprint at the start, the most seen every 4th frame to the end).
/// - PDF paper (`PDFLiveDetail`), when a visible page has PDF paper: `pdfSoftPct` (share of pinch frames where a
///   visible PDF page showed less than 0.8 of the pixel density the zoom needs, `pdfFrames` frames counted),
///   `pdfMinSharp` (the lowest density share seen in the pinch), `pdfSharpMs` (lift to every visible PDF page at 0.95 of
///   the density its zoom needs, live picture or tiles; 0: already at the lift), `pdfTiles` (paper tiles drawn on the
///   visible pages when the paper was covered), `pdfLive` (pictures asked, drawn, shown, dropped as late or replaced,
///   skipped for the byte cap), `pdfLiveSlowestMs`, `pdfLivePeakMB`, `pdfLiveOn` (0 under `-NibPDFLiveOff YES`).
///
/// Cost: a Double stored per first touch of a gesture; a display link runs from the pinch's start until the picture
/// is sharp (at most 5 s after the lift). Nothing on the pen or ink frame path.
@MainActor
enum ZoomPerf {
    /// The pages stack that answers `zoomReadiness` (weak: the editor owns it).
    private static weak var stack: PageStackView?

    private struct Run {
        var down: CFTimeInterval?
        var began: CFTimeInterval
        var from: CGFloat
        var step: CFTimeInterval?
        var lift: CFTimeInterval?
        var settle: CFTimeInterval?
        var snap: CFTimeInterval?
        var bake: CFTimeInterval?
        var firstInk: CFTimeInterval?
        var ink: CFTimeInterval?
        var paper: CFTimeInterval?
        var to: CGFloat?
        var scale: CGFloat?
        var held: [String] = []
        /// Display link frame intervals (ms) before and after the lift, the last tick and the refresh period seen.
        var pinchFrames: [Double] = []
        var afterFrames: [Double] = []
        var lastTick: CFTimeInterval?
        var refreshMs = 0.0
        /// PDF paper: pinch frames counted and soft, the lowest share, when it was sharp after the lift, tiles then.
        var pdfFrames = 0
        var pdfSoft = 0
        var pdfMin: Double?
        var pdfSharp: CFTimeInterval?
        var pdfTiles: Int?
        /// The process footprint (MB) at the start and the most seen, sampled every 4th frame.
        var footStart = 0.0
        var footPeak = 0.0
        var ticks = 0
    }

    private static var debugLog: [String] = []
    /// Test hook command `zoomperf?`: this launch's last zoom events as JSON, joined by " | ".
    static var debugEvents: String { debugLog.isEmpty ? "none" : debugLog.joined(separator: " | ") }

    private static var run: Run?
    private static var lastDown: CFTimeInterval?
    private static var link: CADisplayLink?
    private static let ticker = Ticker()
    private static var generation = 0

    /// The first finger of a gesture landed on the pages (`timestamp`: the touch's, same clock as CACurrentMediaTime).
    static func firstTouchDown(at timestamp: TimeInterval) {
        guard FieldPerf.isOn else { return }
        lastDown = timestamp
    }

    /// A pinch began zooming (`scrollViewWillBeginZooming`).
    static func began(_ stack: PageStackView, factor: CGFloat) {
        guard FieldPerf.isOn else { return }
        if run != nil { finish("replaced") }
        self.stack = stack
        let now = CACurrentMediaTime()
        // A touch-down older than 2 s belongs to an earlier gesture (a finger rested, then a second came).
        let down = lastDown.flatMap { now - $0 < 2 ? $0 : nil }
        run = Run(down: down, began: now, from: factor)
        let foot = InkRunReport.footprintMB()
        run?.footStart = foot
        run?.footPeak = foot
        PDFLiveDetail.stats = .init()
        startLink()
    }

    /// The pinch's first zoom step.
    static func stepped() {
        guard run != nil, run?.step == nil, run?.lift == nil else { return }
        run?.step = CACurrentMediaTime()
    }

    /// The pinch recogniser ended (the lift).
    static func lifted() {
        guard run != nil, run?.lift == nil else { return }
        run?.lift = CACurrentMediaTime()
        generation += 1
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            MainActor.assumeIsolated { if generation == g, run != nil { finish("timeout") } }
        }
        startLink()
    }

    /// After the lift, the bake was held back (`reason`: `touch` a finger still down, `zooming`, `drag` or `decel` the
    /// scroll view still moving). The event lists each reason once, in order, with ms from the lift (`held`).
    static func held(_ reason: String) {
        guard let r = run, r.bake == nil, !r.held.contains(where: { $0.hasPrefix(reason + "@") }) else { return }
        let from = r.lift ?? r.began
        run?.held.append(reason + "@" + String(Int((CACurrentMediaTime() - from) * 1000)) + (r.lift == nil ? "b" : ""))
    }

    /// After the lift, Nib animates the view back into the scroll range before the bake.
    static func settleStarted() {
        guard run != nil, run?.settle == nil, run?.bake == nil else { return }
        run?.settle = CACurrentMediaTime()
    }

    /// After the lift, Nib snaps the zoom (to the width, back to the fit, or back to the zoom before).
    static func snapStarted() {
        guard run != nil, run?.snap == nil, run?.bake == nil else { return }
        run?.snap = CACurrentMediaTime()
    }

    /// The zoom was applied to the layout (`PageStackView.bake`). Only the last bake of the run counts.
    static func baked(factor: CGFloat, scale: CGFloat) {
        guard run?.lift != nil else { return }
        run?.bake = CACurrentMediaTime()
        run?.to = factor
        run?.scale = scale
        run?.firstInk = nil
        run?.ink = nil
        run?.paper = nil
    }

    fileprivate static func tick(_ link: CADisplayLink) {
        guard run != nil else { return stopLink() }
        if let last = run?.lastTick {
            let ms = (link.timestamp - last) * 1000
            if run?.lift == nil { run?.pinchFrames.append(ms) } else { run?.afterFrames.append(ms) }
        }
        run?.lastTick = link.timestamp
        run?.ticks += 1
        if (run?.ticks ?? 0) % 4 == 0 {
            let peak = max(run?.footPeak ?? 0, InkRunReport.footprintMB())
            run?.footPeak = peak
        }
        run?.refreshMs = (link.targetTimestamp - link.timestamp) * 1000
        if let s = stack {
            let pdf = s.pdfZoomState()
            if let k = pdf.sharpness {
                if run?.lift == nil {
                    run?.pdfFrames += 1
                    if k < 0.8 { run?.pdfSoft += 1 }
                    let low = min(run?.pdfMin ?? k, k)
                    run?.pdfMin = low
                } else if run?.pdfSharp == nil, k >= 0.95 {
                    run?.pdfSharp = CACurrentMediaTime()
                }
            }
        }
        guard let r = run, r.lift != nil else { return }
        // Before the bake the pages still show the zooming picture (lower ink density, the old paper tiles).
        guard r.bake != nil, !InkSurfaceView.zooming, let s = stack, let ready = s.zoomReadiness() else { return }
        let now = CACurrentMediaTime()
        if ready.anyInk, r.firstInk == nil { run?.firstInk = now }
        if ready.ink, r.ink == nil { run?.ink = now }
        if ready.paper, r.paper == nil {
            run?.paper = now
            run?.pdfTiles = s.pdfZoomState().tiles
        }
        if run?.ink != nil, run?.paper != nil { finish("complete", ready: ready) }
    }

    private static func finish(_ end: String, ready: ZoomReadiness? = nil) {
        guard let r = run else { return }
        run = nil
        generation += 1
        stopLink()
        let ms = { (a: CFTimeInterval?, b: CFTimeInterval?) -> Any? in
            guard let a, let b else { return nil }
            return ActionTimeline.json((b - a) * 1000)
        }
        var f: [String: Any] = ["end": end, "from": ActionTimeline.json(Double(r.from))]
        f["downToBeganMs"] = ms(r.down, r.began)
        f["beganToStepMs"] = ms(r.began, r.step)
        f["pinchMs"] = ms(r.began, r.lift)
        f["settleMs"] = ms(r.lift, r.settle)
        f["snapMs"] = ms(r.lift, r.snap)
        f["bakeMs"] = ms(r.lift, r.bake)
        f["firstInkMs"] = ms(r.lift, r.firstInk)
        f["inkMs"] = ms(r.lift, r.ink)
        f["paperMs"] = ms(r.lift, r.paper)
        if let i = r.ink, let p = r.paper { f["sharpMs"] = ms(r.lift, max(i, p)) }
        if let to = r.to {
            f["to"] = ActionTimeline.json(Double(to))
            f["dir"] = to > r.from + 0.001 ? "in" : to < r.from - 0.001 ? "out" : "same"
        }
        if let s = r.scale { f["scale"] = ActionTimeline.json(Double(s)) }
        frameFields(&f, r)
        if !r.held.isEmpty { f["held"] = r.held.joined(separator: ",") }
        if let ready = ready ?? stack?.zoomReadiness() {
            f["pages"] = ready.pages
            f["strokes"] = ready.strokes
            f["paper"] = ready.paperKind
        }
        let ax = AXSnapshotProbe.before(r.down ?? r.began)
        if ax.count > 0 { f["axBefore"] = ax.count; f["axBeforeMs"] = ActionTimeline.json(ax.ms) }
        FieldPerf.emit("zoom", f)
        #if NIB_INK
        #if DEBUG
        // Test hook only: absolute times (CACurrentMediaTime) to line the app's steps up with a test runner's clock.
        if let d = r.down { f["absDown"] = d }
        f["absBegan"] = r.began
        if let l = r.lift { f["absLift"] = l }
        #endif
        if let d = InkSafeJSON.data(f) {
            debugLog.append(String(decoding: d, as: UTF8.self))
            if debugLog.count > 8 { debugLog.removeFirst() }
        }
        #endif
    }

    /// Frame times and PDF sharpness (see the type's notes).
    private static func frameFields(_ f: inout [String: Any], _ r: Run) {
        func pct(_ v: [Double], _ p: Double) -> Double {
            guard !v.isEmpty else { return 0 }
            let s = v.sorted()
            return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
        }
        let long = r.refreshMs * 1.5
        f["refreshMs"] = ActionTimeline.json(r.refreshMs)
        f["footStartMB"] = ActionTimeline.json(r.footStart.rounded())
        f["footPeakMB"] = ActionTimeline.json(r.footPeak.rounded())
        if !r.pinchFrames.isEmpty {
            f["pinchFrames"] = r.pinchFrames.count
            f["pinchP50Ms"] = ActionTimeline.json(pct(r.pinchFrames, 0.5))
            f["pinchP95Ms"] = ActionTimeline.json(pct(r.pinchFrames, 0.95))
            f["pinchMaxMs"] = ActionTimeline.json(r.pinchFrames.max() ?? 0)
            f["pinchLong"] = r.pinchFrames.filter { $0 > long }.count
        }
        if !r.afterFrames.isEmpty {
            f["afterP95Ms"] = ActionTimeline.json(pct(r.afterFrames, 0.95))
            f["afterMaxMs"] = ActionTimeline.json(r.afterFrames.max() ?? 0)
            f["afterLong"] = r.afterFrames.filter { $0 > long }.count
        }
        guard r.pdfFrames > 0 || r.pdfSharp != nil else { return }
        f["pdfLiveOn"] = PDFLiveDetail.isOff ? 0 : 1
        f["pdfFrames"] = r.pdfFrames
        if r.pdfFrames > 0 { f["pdfSoftPct"] = ActionTimeline.json(Double(r.pdfSoft) * 100 / Double(r.pdfFrames)) }
        if let m = r.pdfMin { f["pdfMinSharp"] = ActionTimeline.json(m) }
        if let lift = r.lift, let p = r.pdfSharp { f["pdfSharpMs"] = ActionTimeline.json(max(0, (p - lift) * 1000)) }
        if let t = r.pdfTiles { f["pdfTiles"] = t }
        let l = PDFLiveDetail.stats
        f["pdfLive"] = "\(l.asked)/\(l.drawn)/\(l.shown)/\(l.dropped)/\(l.skipped)"
        f["pdfLiveSlowestMs"] = ActionTimeline.json(l.slowestMs)
        f["pdfLiveEvicted"] = l.evicted
        f["pdfLiveHeldMB"] = ActionTimeline.json(Double(PDFLiveDetail.bytes) / 1_048_576)
        f["pdfLivePeakMB"] = ActionTimeline.json(Double(l.peakBytes) / 1_048_576)
    }

    private static func startLink() {
        guard link == nil else { return }
        let l = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private static func stopLink() {
        link?.invalidate()
        link = nil
    }

    final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { ZoomPerf.tick(link) }
        }
    }
}
