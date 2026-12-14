import Foundation
import Metal
import NibStroke
import UIKit

/// The app's graphite pass: built once off the main thread, read without waiting.
///
/// `startLoading()` (at launch, NibApp) generates the paper, uploads it and builds the pipelines on a background
/// task. `ready` returns the pass once built and nil before (a lock around one pointer: it never waits for the
/// build). When it becomes ready, every surface redraws, and pencil strokes listed meanwhile draw
/// (`InkSurfaceInk.noteGraphiteReady`). A device that cannot draw graphite (`InkGraphitePass.unsupported`) or a
/// failed build sets `unavailable`, with one field event: pencil strokes then draw plain (`InkSurfaceGraphite.plain`;
/// after a failed build every surface lists them again, `InkSurfaceView.graphiteReady`); export draws graphite
/// everywhere (the CPU twin).
extension InkGraphitePass {
    nonisolated private static let state = LoadState()

    nonisolated final class LoadState: @unchecked Sendable {
        let lock = NSLock()
        var started = false
        var pass: InkGraphitePass?
        var failure: String?
        var readySeconds: Double?
        /// r3: a build only reports into the state of its own start (the self-test's reset starts a new one while the
        /// launch build may still run).
        var generation = 0
        #if DEBUG
        /// Self-test: the build waits while this is set (`resetLoadingForTest(hold:)`).
        var held = false
        /// Self-test: the next build fails as a pipeline that does not build would.
        var fail = false
        #endif
    }

    /// The built pass, or nil while it builds (or when it cannot be built). Never waits.
    nonisolated static var ready: InkGraphitePass? {
        state.lock.lock(); defer { state.lock.unlock() }
        return state.pass
    }

    /// Why the graphite look cannot draw on this device or build (nil: it can, or it is still building).
    nonisolated static var unavailable: String? {
        state.lock.lock(); defer { state.lock.unlock() }
        return state.failure
    }

    /// Seconds from `startLoading` to ready (nil before).
    nonisolated static var readySeconds: Double? {
        state.lock.lock(); defer { state.lock.unlock() }
        return state.readySeconds
    }

    #if DEBUG
    /// The surface self-test builds the pass again to time the main thread's share (`InkGraphiteSurfaceTest`).
    /// `hold` keeps the build waiting until `releaseLoadingForTest`, so the test can draw while it builds.
    /// `fail` makes that build fail ("pass build failed (test)").
    nonisolated static func resetLoadingForTest(hold: Bool = false, fail: Bool = false) {
        state.lock.lock(); defer { state.lock.unlock() }
        state.started = false
        state.pass = nil
        state.failure = nil
        state.readySeconds = nil
        state.held = hold
        state.fail = fail
        state.generation += 1
    }

    nonisolated static func releaseLoadingForTest() {
        state.lock.withLock { state.held = false }
    }
    #endif

    /// Starts the build in the background: the device check (the first Metal device call took 36 to 47 ms on an M1),
    /// paper, upload and pipelines. On the calling thread only a lock and the task's start (0.04 ms on the M1).
    /// Where no pass is built, the task still builds the paper for the CPU twin (export, thumbnails). Idempotent.
    nonisolated static func startLoading() {
        let gen: Int? = state.lock.withLock {
            if state.started { return nil }
            state.started = true
            return state.generation
        }
        guard let gen else { return }
        let t0 = Date()
        Task.detached(priority: .userInitiated) {
            #if DEBUG
            var start = t0
            if state.lock.withLock({ state.held }) {
                while state.lock.withLock({ state.held }) { try? await Task.sleep(nanoseconds: 1_000_000) }
                start = Date()
            }
            #else
            let start = t0
            #endif
            var why: String?
            var pass: InkGraphitePass?
            if let device = MTLCreateSystemDefaultDevice() {
                why = unsupported(device)
                #if DEBUG
                if why == nil, state.lock.withLock({ state.fail }) { why = "pass build failed (test)" }
                #endif
                if why == nil {
                    pass = device.makeDefaultLibrary().flatMap { InkGraphitePass(device: device, library: $0, colorFormat: InkRenderer.colorFormat) }
                    if pass == nil { why = "pass build failed" }
                }
            } else {
                why = "no Metal device"
            }
            let dt = Date().timeIntervalSince(start)
            let built = pass, reason = why
            let current = state.lock.withLock {
                guard state.generation == gen else { return false }
                state.pass = built
                state.failure = reason
                state.readySeconds = dt
                return true
            }
            guard current else { return }
            await MainActor.run {
                if built != nil {
                    NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                                           queue: .main) { _ in ready?.freeDeposit() }
                }
                #if NIB_INK
                InkFieldRecorder.event("graphitePass", ["ready": built != nil, "seconds": dt, "reason": reason ?? "",
                                                        "paperSeconds": built != nil ? GraphitePaper.shared.buildSeconds : 0])
                #endif
                InkSurfaceView.graphiteReady()
            }
            // Export and thumbnails draw graphite through the CPU twin, which samples the same paper. Where no pass
            // took it (a GPU that cannot draw graphite, such as the simulator's), build it here, off the main thread,
            // so the first thumbnail does not build it while a notebook closes (15 s in a Debug simulator build).
            if built == nil { _ = GraphitePaper.shared }
        }
    }
}
