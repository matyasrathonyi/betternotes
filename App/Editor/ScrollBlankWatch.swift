import UIKit
import NibPerf

/// Field `scrollBlank` event (long PDF fast scroll): per scroll of the page stack (a drag and its
/// deceleration), sampled every display frame: the time visible pages showed no paper picture at all (only the paper
/// colour), how many pages that was, and the frames that came late (hitches). See `ScrollBlankTally`.
///
/// Fields: `frames`, `hitches`, `hitchesPerS`, `durationMs`, `pages` (seen), `blankPages`, `blankFrames`, `blankMs`
/// (sum over pages), `longestBlankMs`, `fast` (frames in fast-scroll mode, `PaperView.scrollIsFast`), `preview`
/// (previews on: `PagePreview`), `pageCount`.
@MainActor
final class ScrollBlankWatch: NSObject {
    private var link: CADisplayLink?
    private var tally = ScrollBlankTally()
    private var fastFrames = 0
    private let sample: () -> (visible: [Int], bare: Set<Int>, pageCount: Int)
    /// Why pages went bare: reason (`PaperView.bareReason`) and count, at the frame each went bare.
    var reason: (Int) -> String = { _ in "-" }
    private var reasons: [String: Int] = [:]
    private var bareBefore: Set<Int> = []
    private var pageCount = 0

    /// The last events of this launch (`scrollblank?` test hook), newest last.
    static var recent: [String] = []

    init(sample: @escaping () -> (visible: [Int], bare: Set<Int>, pageCount: Int)) {
        self.sample = sample
    }

    var isRunning: Bool { link != nil }

    func begin() {
        // Debug and field builds only (`FieldPerf`): a release build has nobody to report to.
        #if NIB_INK
        guard link == nil else { return }
        tally = ScrollBlankTally()
        fastFrames = 0
        reasons = [:]
        bareBefore = []
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        #endif
    }

    @objc private func tick(_ l: CADisplayLink) {
        let s = sample()
        pageCount = s.pageCount
        if PaperView.scrollIsFast { fastFrames += 1 }
        tally.frame(at: l.timestamp * 1000, interval: (l.targetTimestamp - l.timestamp) * 1000, visible: s.visible, bare: s.bare)
        for p in s.bare.subtracting(bareBefore) { reasons[reason(p), default: 0] += 1 }
        bareBefore = s.bare
    }

    func end() {
        guard let l = link else { return }
        l.invalidate()
        link = nil
        tally.finish(at: CACurrentMediaTime() * 1000)
        guard tally.frames > 2 else { return }
        var f = tally.fields
        f["fast"] = fastFrames
        f["preview"] = PagePreview.isOff ? 0 : 1
        f["pageCount"] = pageCount
        FieldPerf.emit("scrollBlank", f)
        let line = ["frames", "hitches", "hitchesPerS", "durationMs", "pages", "blankPages", "blankFrames", "blankMs",
                    "longestBlankMs", "fast"].map { "\($0)=\(f[$0] ?? "-")" }.joined(separator: ",")
            + ",why=" + reasons.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: "/")
        Self.recent.append(line)
        if Self.recent.count > 40 { Self.recent.removeFirst() }
    }
}
