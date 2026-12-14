import UIKit

#if DEBUG
/// Display frame gaps (ms) while Nib's eraser is down, for the whiteboard erase test hook (a late frame is
/// more than 1.5 frames after the one before).
final class EraseFrameMeter: NSObject {
    @MainActor static let shared = EraseFrameMeter()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    var gaps: [Double] = []
    var expected: Double = 1000.0 / 120

    @MainActor func start() {
        stop()
        last = 0
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @MainActor func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        if last > 0, gaps.count < 20000 { gaps.append((l.timestamp - last) * 1000) }
        last = l.timestamp
        expected = (l.targetTimestamp - l.timestamp) * 1000
    }
}
#endif
