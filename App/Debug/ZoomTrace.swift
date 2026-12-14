import UIKit

/// DEBUG: a per-display-frame trace of a zoom (for zoom jitter on the Mac and the iPhone). Between `start` and
/// `stop`, once per display frame, it reads the zoomable scroll view under a window point (the pointer, or a pinch's
/// centre) and records the frame time, the content width (the zoom, also across a page stack's bake, which folds the
/// zoom into the layout) and the content point under that window point as a share of the content size. From those:
///
/// - drift: how far, in points on screen, the content point that was under the point when the trace began has moved
///   away from it (a zoom that keeps the content under the pointer has 0), while the scroll view's pinch runs
///   (`pinchMaxDrift`) and after it (`afterMaxDrift`: the settle and snaps), and the largest one-frame move (`maxJump`);
/// - each pinch frame's scale step (`medianStepPct`, `maxStepPct`) and the pinch frames with no step (`stillFrames`);
/// - pinch frame intervals over 1.5 refresh periods (`long`, frames the main thread missed).
///
/// Mac: probe steps `zoomtrace:<x>,<y>` and `zoomtracestop` (`MacProbe`); iOS: test hook commands `zoomtrace <x>,<y>`
/// and `zoomtrace?` (`EditorTestHooks`). The rows go to `zoomtrace.csv` in the temporary folder (or the probe folder).
@MainActor
enum ZoomTrace {
    #if DEBUG
    private struct Row { var t: CFTimeInterval; var cw: CGFloat; var u: CGFloat; var v: CGFloat; var ch: CGFloat; var pinch: Bool
        /// How late the callback ran after its frame's start (ms): over a frame means the main thread was held.
        var late: Double = 0 }
    private static var count = 0
    private static var rows: [Row] = []
    private static var point = CGPoint.zero
    private static weak var view: UIScrollView?
    private static var link: CADisplayLink?
    private static let ticker = Ticker()

    private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) { MainActor.assumeIsolated { ZoomTrace.sample(link.timestamp, late: (CACurrentMediaTime() - link.timestamp) * 1000) } }
    }

    /// Starts tracing the zoomable scroll view under `p` (key window points).
    static func start(at p: CGPoint, in window: UIWindow?) -> String {
        link?.invalidate()
        link = nil
        view = nil
        rows = []
        point = p
        guard let window, let s = zoomable(at: p, in: window) else { return "zoomtrace: no zoomable view at \(p)" }
        view = s
        let l = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        return "zoomtrace \(String(describing: type(of: s))) at \(Int(p.x)),\(Int(p.y))"
    }

    /// The innermost visible scroll view with a zoom range that contains `p`.
    private static func zoomable(at p: CGPoint, in window: UIWindow) -> UIScrollView? {
        var best: UIScrollView?
        func walk(_ v: UIView) {
            guard !v.isHidden, v.alpha > 0.01 else { return }
            if let s = v as? UIScrollView, s.maximumZoomScale > s.minimumZoomScale,
               s.convert(s.bounds, to: window).contains(p) { best = s }
            v.subviews.forEach(walk)
        }
        walk(window)
        return best
    }

    private static func sample(_ t: CFTimeInterval, late: Double = 0) {
        guard let s = view, s.window != nil, s.contentSize.width > 0, s.contentSize.height > 0 else { return }
        let local = s.convert(point, from: nil)  // bounds coordinates: content offset included
        let state = s.pinchGestureRecognizer?.state
        rows.append(Row(t: t, cw: s.contentSize.width, u: local.x / s.contentSize.width, v: local.y / s.contentSize.height,
                        ch: s.contentSize.height, pinch: state == .began || state == .changed, late: late))
    }

    /// Stops and summarises, writing every row to `dir/zoomtrace.csv` (and `zoomtrace-<n>.csv`, n from 1 per launch).
    /// `pinch*`: frames while the pinch recogniser ran (fingers down); `after*`: from the lift on (snaps, settles).
    static func stop(writingTo dir: URL?) -> String {
        link?.invalidate()
        link = nil
        guard rows.count > 2 else { return "zoomtrace: \(rows.count) frames" }
        count += 1
        let first = rows[0]
        func drift(_ r: Row) -> CGPoint { CGPoint(x: (first.u - r.u) * r.cw, y: (first.v - r.v) * r.ch) }
        var csv = "t_ms,width,scale_step,drift_x,drift_y,drift,pinch,late_ms\n"
        var pinchDrift: CGFloat = 0, afterDrift: CGFloat = 0, jump: CGFloat = 0
        var steps: [Double] = []
        let lift = rows.lastIndex(where: \.pinch).map { $0 + 1 } ?? rows.count
        for (i, r) in rows.enumerated() {
            let d = drift(r), dist = hypot(d.x, d.y)
            let step = i == 0 ? 1 : Double(r.cw / rows[i - 1].cw)
            if r.pinch { pinchDrift = max(pinchDrift, dist) } else if i >= lift { afterDrift = max(afterDrift, dist) }
            if i > 0 {
                let p = drift(rows[i - 1])
                // A one-frame move of the anchor that is not the scale's own (in points on screen).
                jump = max(jump, hypot(d.x - p.x, d.y - p.y))
                if r.pinch, rows[i - 1].pinch, abs(step - 1) > 1e-5 { steps.append(log(step)) }
            }
            csv += String(format: "%.2f,%.2f,%.5f,%.2f,%.2f,%.2f,%d,%.2f\n", (r.t - first.t) * 1000, r.cw, step, d.x, d.y, dist,
                          r.pinch ? 1 : 0, r.late)
        }
        if let dir {
            try? csv.write(to: dir.appending(path: "zoomtrace.csv"), atomically: true, encoding: .utf8)
            try? csv.write(to: dir.appending(path: "zoomtrace-\(count).csv"), atomically: true, encoding: .utf8)
        }
        // Frames of the pinch: intervals, frames with no scale change between the first and the last change.
        let pinchIdx = rows.indices.filter { $0 > 0 && rows[$0].pinch && rows[$0 - 1].pinch }
        let iv = pinchIdx.map { (rows[$0].t - rows[$0 - 1].t) * 1000 }.sorted()
        let periodMs = iv.isEmpty ? 0 : iv[iv.count / 2]
        let long = iv.filter { $0 > periodMs * 1.5 }.count
        let moving = pinchIdx.filter { abs(rows[$0].cw / rows[$0 - 1].cw - 1) > 1e-5 }
        let still = moving.count > 1 ? pinchIdx.filter { $0 > moving.first! && $0 < moving.last! && !moving.contains($0) }.count : 0
        let sorted = steps.map { abs($0) }.sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let worst = sorted.last ?? 0
        return String(format: "zoomtrace n%d pinchFrames %d scale %.3f pinchMaxDrift %.2f afterMaxDrift %.2f endDrift %.2f "
                      + "maxJump %.2f medianStepPct %.3f maxStepPct %.3f stillFrames %d periodMs %.2f worstMs %.1f long %d",
                      count, pinchIdx.count, rows.last!.cw / first.cw, pinchDrift, afterDrift, hypot(drift(rows.last!).x, drift(rows.last!).y),
                      jump, (exp(median) - 1) * 100, (exp(worst) - 1) * 100, still, periodMs, iv.last ?? 0, long)
    }
    #endif
}
