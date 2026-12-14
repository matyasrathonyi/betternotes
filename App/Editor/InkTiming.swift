import UIKit
import os

/// Ink timing for latency work, in any build configuration, only when launched with `-NibInkTiming`.
/// Per stroke it logs how late touches reached the main thread (touch timestamp to handling), the
/// longest frame while the pen was down, and what the editor did on the main thread when the stroke
/// landed. Lines start with `[ink]` and go to stdout (seen with `devicectl ... launch --console`) and
/// to the unified log (subsystem `com.matyasrathonyi.nib`, category `ink`). Signposts show in Instruments.
@MainActor
final class InkTiming {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-NibInkTiming")
    static let shared = InkTiming()

    private let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "ink")
    let signposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "ink")

    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var penDown = false
    private var maxFrame: CFTimeInterval = 0
    private var longFrames = 0
    private var frames = 0
    private var delays: [CFTimeInterval] = []
    private var strokes = 0

    /// A touch on a canvas: `timestamp` is when the hardware saw it.
    func touch(_ phase: UITouch.Phase, timestamp: TimeInterval) {
        let now = CACurrentMediaTime()
        switch phase {
        case .began:
            penDown = true
            maxFrame = 0; longFrames = 0; frames = 0; delays = []
            startLink()
            delays.append(now - timestamp)
        case .moved:
            delays.append(now - timestamp)
        default:
            penDown = false
            delays.append(now - timestamp)
            let sorted = delays.sorted()
            let p50 = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            let mx = sorted.last ?? 0
            emit(String(format: "stroke touch->main p50 %.1f ms max %.1f ms (%d events); frames %d, longest %.1f ms, over 20 ms %d",
                        p50 * 1000, mx * 1000, delays.count, frames, maxFrame * 1000, longFrames))
        }
    }

    /// Time one piece of the per-stroke main-thread path.
    func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        let start = CACurrentMediaTime()
        defer {
            signposter.endInterval(name, state)
            emit(String(format: "%@ %.2f ms", "\(name)", (CACurrentMediaTime() - start) * 1000))
        }
        return try body()
    }

    func emit(_ line: String) {
        print("[ink] \(line)")
        log.info("\(line, privacy: .public)")
    }

    private func startLink() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        lastFrame = 0
    }

    @objc private func tick(_ l: CADisplayLink) {
        defer { lastFrame = l.timestamp }
        guard penDown, lastFrame > 0 else { return }
        let dt = l.timestamp - lastFrame
        frames += 1
        maxFrame = max(maxFrame, dt)
        if dt > 0.020 { longFrames += 1 }
    }
}
