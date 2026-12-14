import UIKit
import NibPerf

/// Always-on `paperGap` field event (NIB_INK builds: Debug and the field install; no launch flag): a visible page's
/// paper with part of it showing nothing (no tiles, no old tiles' snapshot, no paper picture, no live picture) for one
/// or more frames while a zoom runs or in the second after its bake. One event per zoom with a gap; zooms without one
/// send nothing. Logic and fields: `PaperGap` (NibPerf).
///
/// Why: one white frame was seen on a PDF page on the device as a zoom out to the fit came to rest, not reproduced
/// in the simulator. A display link samples each visible page once per frame (12 x 12 points against a
/// handful of rects), only from a zoom's start to a second after its bake.
@MainActor
enum PaperGapWatch {
    private static var run: PaperGap.Run?
    private static weak var stack: PageStackView?
    private static var link: CADisplayLink?
    /// When the watch ends (a second after the bake); nil while the zoom runs.
    private static var until: CFTimeInterval?
    /// The next frame is the first after a bake.
    private static var bakePending = false
    /// The last zoom start: a zoom that ends with no bake (back to where it began) ends the watch 6 s later.
    private static var began: CFTimeInterval = 0
    private static let ticker = Ticker()

    #if DEBUG
    private static var debugLog: [String] = []
    /// `probe gap?`: this launch's last 8 events and the watch's counters.
    static var debugSummary: String {
        "watches=\(watches);sampled=\(sampled);" + (debugLog.isEmpty ? "events=none" : "events=" + debugLog.joined(separator: " | "))
    }
    private static var watches = 0
    private static var sampled = 0
    #endif

    static func zoomBegan(_ s: PageStackView, factor: CGFloat) {
        guard FieldPerf.isOn else { return }
        if run != nil, stack === s {
            // A new zoom inside the watch (a re-grab, a snap after the pinch): one watch, the end moves out.
            until = nil
            began = CACurrentMediaTime()
            return
        }
        finish()
        stack = s
        run = PaperGap.Run(from: Double(factor))
        until = nil
        bakePending = false
        began = CACurrentMediaTime()
        #if DEBUG
        watches += 1
        #endif
        if link == nil {
            let l = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    static func baked(_ s: PageStackView) {
        guard run != nil, stack === s else { return }
        bakePending = true
        until = CACurrentMediaTime() + 1
    }

    fileprivate static func tick() {
        guard let s = stack, s.window != nil, var r = run else { return finish() }
        let now = s.paperGapSamples()
        let phase = bakePending ? "bake" : now.phase
        bakePending = false
        for p in now.pages {
            r.sample(page: p.page, kind: p.kind, share: p.share, covering: p.covering, phase: phase, zoom: now.zoom,
                     liveBytes: PDFLiveDetail.bytes)
        }
        #if DEBUG
        sampled += now.pages.count
        #endif
        run = r
        let t = CACurrentMediaTime()
        if let u = until, t >= u { finish() } else if until == nil, t - began > 6 { finish() }
    }

    private static func finish() {
        link?.invalidate()
        link = nil
        defer { run = nil; stack = nil; until = nil }
        guard let r = run, let f = r.fields(to: Double(stack?.zoomFactor ?? 0), liveCapBytes: PDFLiveDetail.maxBytes) else { return }
        FieldPerf.emit("paperGap", f)
        #if DEBUG
        debugLog.append(f.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ","))
        if debugLog.count > 8 { debugLog.removeFirst() }
        #endif
    }

    private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) { MainActor.assumeIsolated { PaperGapWatch.tick() } }
    }
}
