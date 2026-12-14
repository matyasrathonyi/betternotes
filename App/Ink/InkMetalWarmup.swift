import Synchronization
import Foundation

/// Builds Nib Ink's Metal pipelines (`InkRenderer`, `InkHighlightPass`) off the main thread from launch.
///
/// Every page slot makes an `InkSurfaceView`, and the first one of a launch used to build both on the main thread
/// inside the first notebook open (`attach`). Each `makeRenderPipelineState` waits on the system's Metal compiler
/// service, even on a shader cache hit, and that wait is sometimes seconds: the simulator's session-to-pages
/// stall of 2 to 47 s (caught by the `hang` event). Here the same objects are made once on a
/// background task; a main thread that needs one before it is done waits only for the rest of that build
/// (`static let` initialisation runs once). Same pipelines, same pixels. All builds (every build makes the surface).
nonisolated enum InkMetalWarmup {
    private static let started = Mutex(false)

    /// Once per launch, when the library is first shown or an editor loads (whichever is first). Idempotent.
    static func start() {
        guard started.withLock({ s in defer { s = true }; return !s }) else { return }
        Task.detached(priority: .userInitiated) {
            _ = InkRenderer.shared
            _ = InkHighlightPass.shared
        }
    }
}
