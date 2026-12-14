import Foundation
import QuartzCore
import Synchronization

// Kept from the older display paths when they were deleted: the latency harness's per-frame
// timeline and the pen-down state, both used by the display core.

/// One wet frame's timeline: touch timestamp, when that touch reached the wet view, when
/// the frame rendered, when its update's Core Animation commit ended, UIKit's estimated presentation and
/// the real one. Run reports pool the steps (`InkRunReport.frameSteps`).
nonisolated struct InkFrameTiming: Sendable {
    var touch: TimeInterval
    var delivered: CFTimeInterval
    var render: CFTimeInterval
    var estimated: CFTimeInterval
    var stamp: InkFramePacer.Stamp?
    /// The frame's command buffer GPU start and end (set when it completes; 0 until then).
    var gpu: InkGPUSpan?

    /// Latency test (`-inkTimingGPU YES`, DEBUG): the record's last two values carry GPU start and
    /// GPU end minus the commit end (ms) instead of commit minus deadline and render after model time.
    static let recordsGPU: Bool = {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkTimingGPU"), i + 1 < a.count { return ["YES", "1", "true"].contains(a[i + 1]) }
        #endif
        return false
    }()

    private static let collected = Mutex<[Step]>([])

    nonisolated struct Step: Sendable, Codable {
        var touchToDeliver: Double
        var deliverToRender: Double
        var renderToCommit: Double
        var commitToPresent: Double
        var presentMinusEstimate: Double
        var total: Double
        var lowLatency: Bool
        /// Commit end minus the update's completion deadline, and render minus the update's model time.
        var commitMinusDeadline: Double = 0
        var renderAfterModel: Double = 0
    }

    static func record(_ f: InkFrameTiming, presented: CFTimeInterval) {
        guard f.touch > 0, f.delivered > 0 else { return }
        let commit = f.stamp?.commitEnd ?? 0
        var step = Step(touchToDeliver: (f.delivered - f.touch) * 1000, deliverToRender: (f.render - f.delivered) * 1000,
                        renderToCommit: commit > 0 ? (commit - f.render) * 1000 : -1,
                        commitToPresent: commit > 0 ? (presented - commit) * 1000 : -1,
                        presentMinusEstimate: f.estimated > 0 ? (presented - f.estimated) * 1000 : 0,
                        total: (presented - f.touch) * 1000, lowLatency: f.stamp?.lowLatency ?? false,
                        commitMinusDeadline: commit > 0 && (f.stamp?.deadline ?? 0) > 0 ? (commit - f.stamp!.deadline) * 1000 : 0,
                        renderAfterModel: (f.stamp?.modelTime ?? 0) > 0 ? (f.render - f.stamp!.modelTime) * 1000 : 0)
        if recordsGPU {
            let g = f.gpu?.value ?? (0, 0)
            step.commitMinusDeadline = commit > 0 && g.0 > 0 ? (g.0 - commit) * 1000 : -1
            step.renderAfterModel = commit > 0 && g.1 > 0 ? (g.1 - commit) * 1000 : -1
        }
        #if NIB_INK
        InkFieldRecorder.frameTiming(step)
        #endif
        collected.withLock { c in
            c.append(step)
            if c.count > 50_000 { c.removeFirst(25_000) }
        }
    }

    static func take() -> [Step] { collected.withLock { c in defer { c.removeAll() }; return c } }
}

/// GPU start and end of one command buffer, written by its completed handler, read by its presented one.
nonisolated final class InkGPUSpan: Sendable {
    private let span = Mutex<(Double, Double)>((0, 0))
    var value: (Double, Double) { span.withLock { $0 } }
    func set(_ start: Double, _ end: Double) { span.withLock { $0 = (start, end) } }
}

/// Whether an engine stroke is being drawn on any page, and work waiting for the lift.
@MainActor enum InkPenActivity {
    private(set) static var isDown = false
    private static var waiting: [() -> Void] = []

    static func began() { isDown = true }

    /// The stroke ended: waiting work runs on the next run loop turn, after the lift's frame, unless a
    /// new stroke began by then.
    static func ended() {
        isDown = false
        guard !waiting.isEmpty else { return }
        DispatchQueue.main.async { flush() }
    }

    static func whenUp(_ work: @escaping () -> Void) {
        if isDown { waiting.append(work) } else { work() }
    }

    private static func flush() {
        guard !isDown else { return }
        let w = waiting
        waiting.removeAll()
        for work in w { work() }
    }
}
