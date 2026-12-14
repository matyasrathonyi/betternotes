import UIKit
import Synchronization

#if DEBUG
/// Scroll energy: what one notebook scroll costs the app, counted per scroll step, for the
/// simulator run that splits the work (`ScrollEnergyUITests`, debug command `scrollwork` / `scrollwork reset`).
/// DEBUG only; nothing here runs in a release build.
@MainActor
enum ScrollWork {
    /// Page stack scroll callbacks (one per content offset change).
    static var steps = 0
    /// Steps whose vertical offset was not on a whole device pixel.
    static var offGridSteps = 0
    /// Steps taken while a drag or deceleration ran.
    static var movingSteps = 0
    /// Update commits (the ink commit link's after-commit phase), while the stack moved and while it rested.
    static var commitsMoving = 0
    static var commitsResting = 0
    /// Ink surface frames that moved the layer (camera changes drawn) and the pieces those frames encoded.
    static var cameraFrames = 0
    static var piecesEncoded = 0
    static var moving = false
    nonisolated private static let tiles = Mutex(0)
    nonisolated static func tileDrawn() { tiles.withLock { $0 += 1 } }
    private static var mainCPU0 = 0.0
    private static var processCPU0 = 0.0
    private static var surfaces0 = (frames: 0, covered: 0, coverage: 0, resizes: 0, holds: 0)

    static func scrolled(_ offset: CGPoint, scale: CGFloat, moving: Bool) {
        steps += 1
        if moving { movingSteps += 1 }
        let px = offset.y * scale
        if abs(px - px.rounded()) > 0.01 { offGridSteps += 1 }
    }

    static func committed() {
        if moving { commitsMoving += 1 } else { commitsResting += 1 }
    }

    /// Main thread CPU time in seconds (call on the main thread).
    static func mainThreadCPU() -> Double {
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard r == KERN_SUCCESS else { return -1 }
        return Double(info.user_time.seconds + info.system_time.seconds)
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
    }

    static func processCPU() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    static func reset() {
        steps = 0; offGridSteps = 0; movingSteps = 0; commitsMoving = 0; commitsResting = 0
        cameraFrames = 0; piecesEncoded = 0
        tiles.withLock { $0 = 0 }
        mainCPU0 = mainThreadCPU()
        processCPU0 = processCPU()
        surfaces0 = (InkSurfaceView.framesPresented, InkSurfaceView.coveredSteps, InkSurfaceView.coverageFrames,
                     InkSurfaceView.drawableResizes, InkSurfaceView.holds)
    }

    /// One line: `key=value;` pairs since the last reset.
    static var summary: String {
        let asking = InkSurfaceView.liveSurfaces.filter { $0.window != nil && $0.debugAsksContinuous }.count
        let f = String(format: "mainCPU=%.3f;processCPU=%.3f;", mainThreadCPU() - mainCPU0, processCPU() - processCPU0)
        return "steps=\(steps);movingSteps=\(movingSteps);offGridSteps=\(offGridSteps);commitsMoving=\(commitsMoving);"
            + "commitsResting=\(commitsResting);inkFrames=\(InkSurfaceView.framesPresented - surfaces0.frames);"
            + "cameraFrames=\(cameraFrames);pieces=\(piecesEncoded);covered=\(InkSurfaceView.coveredSteps - surfaces0.covered);"
            + "coverageFrames=\(InkSurfaceView.coverageFrames - surfaces0.coverage);"
            + "resizes=\(InkSurfaceView.drawableResizes - surfaces0.resizes);holds=\(InkSurfaceView.holds - surfaces0.holds);"
            + "tiles=\(tiles.withLock { $0 });asking=\(asking);drawables=\(InkSurfaceView.drawableSizes);" + f
    }
}
#endif
