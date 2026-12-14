import UIKit
import ObjectiveC

/// Times every accessibility "user testing" snapshot the app serves. OFF by default in every configuration: installed
/// only with the launch argument `-NibAXTimer YES`, and only in NIB_INK builds (Debug and the field install). Without
/// the flag nothing is looked up or installed and the app behaves as without the probe.
///
/// Private UIKit hook: remove it or keep it compiled out before any release to users.
///
/// Why: XCTest and WebDriverAgent resolve the app's coordinate space through a snapshot of the whole
/// accessibility tree, served on the app's main thread. The speed bench injects every gesture through
/// WebDriverAgent, which takes several of these before a touch lands, so a bench row's time can be mostly injection.
/// This probe counts them and their main-thread time: the field `perf` action in flight gets `n.axSnapshots` and
/// `n.axMs`, and the `scroll` and `zoom` events count those served in the 3 s before their first touch (`axBefore`,
/// `axBeforeMs`). VoiceOver does not use this path (it reads elements one by one), so a person's use shows zeros.
///
/// How: UIKit answers the snapshot in `-[NSObject(UIAccessibilityAutomation) _accessibilityUserTestingSnapshotWithOptions:]`
/// on the application object (sampled on the simulator). The probe adds an override of that
/// method to `UIApplication` only, which calls the original and times it. If the method does not exist (another
/// iPadOS), nothing is installed. Cost when no test runner asks: none. Off by default: the benchmark does not pass the
/// flag in timed runs; pass `-NibAXTimer YES` for an untimed diagnostic run.
@MainActor
enum AXSnapshotProbe {
    struct Record { var end: CFTimeInterval; var ms: Double }
    private(set) static var count = 0
    private(set) static var totalMs = 0.0
    private(set) static var maxMs = 0.0
    private static var recent: [Record] = []

    /// Tries to install (cheap; the accessibility runtime loads its methods only once a client connects, so this is
    /// called again at every perf action and gesture start until it succeeds).
    static func install() {
        #if NIB_INK
        guard enabled, FieldPerf.isOn, !installed else { return }
        let sel = NSSelectorFromString("_accessibilityUserTestingSnapshotWithOptions:")
        // UIApplication itself (Nib does not subclass it); not `UIApplication.shared`, which is nil before the app object
        // exists (the launch marks start in `NibApp.init`).
        let cls: AnyClass = UIApplication.self
        guard let method = class_getInstanceMethod(cls, sel), let types = method_getTypeEncoding(method) else { return }
        // Only the shape the wrapper calls: returns an object, takes one object (`@24@0:8@16` on arm64). Any other
        // shape (another iPadOS) is left alone.
        encoding = String(cString: types)
        guard encoding == "@24@0:8@16" else { installed = true; return }
        installed = true
        let imp = Self.timedIMP(original: method_getImplementation(method), sel: sel)
        // The application's class only: an override when the method is inherited (NSObject's category), else a
        // replacement of the class's own one. Nothing else in the app changes.
        if !class_addMethod(cls, sel, imp, types) { method_setImplementation(method, imp) }
        #endif
    }
    private static var installed = false
    /// `-NibAXTimer YES`: the only way the hook is installed (no private UIKit hook is active by
    /// default in a normal build).
    static let enabled: Bool = {
        #if NIB_INK
        return ProcessInfo.processInfo.arguments.contains("-NibAXTimer") && UserDefaults.standard.bool(forKey: "NibAXTimer")
        #else
        return false
        #endif
    }()
    /// The type encoding found at install (test hook `axcost?`).
    private static var encoding = "-"

    /// Not isolated: UIKit calls it wherever it serves the snapshot (the main thread, as sampled); only main-thread
    /// calls are recorded.
    nonisolated private static func timedIMP(original: IMP, sel: Selector) -> IMP {
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> AnyObject?
        let call = unsafeBitCast(original, to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject?) -> AnyObject? = { me, options in
            let start = CACurrentMediaTime()
            let result = call(me, sel, options)
            let end = CACurrentMediaTime()
            if Thread.isMainThread {
                MainActor.assumeIsolated { AXSnapshotProbe.served(ms: (end - start) * 1000, end: end) }
            }
            return result
        }
        return imp_implementationWithBlock(block)
    }

    private static func served(ms: Double, end: CFTimeInterval) {
        count += 1
        totalMs += ms
        maxMs = max(maxMs, ms)
        recent.append(Record(end: end, ms: ms))
        if recent.count > 64 { recent.removeFirst(recent.count - 64) }
        FieldPerf.add("axSnapshots")
        FieldPerf.add("axMs", ms)
    }

    /// Snapshots that ended in the `seconds` before `time`: their count and main-thread ms.
    static func before(_ time: CFTimeInterval, seconds: Double = 3) -> (count: Int, ms: Double) {
        let hits = recent.filter { $0.end <= time && $0.end > time - seconds }
        return (hits.count, hits.reduce(0) { $0 + $1.ms })
    }

    /// Test hook command `axcost*`: every recorded snapshot as `end:ms` (end on CACurrentMediaTime's clock).
    static var records: String { recent.map { String(format: "%.3f:%.1f", $0.end, $0.ms) }.joined(separator: ",") }

    /// Test hook command `axcost?`.
    static var summary: String {
        let last = recent.suffix(5).map { String(format: "%.1f", $0.ms) }.joined(separator: ",")
        return String(format: "enabled=%d;installed=%d;n=%d;totalMs=%.1f;meanMs=%.1f;maxMs=%.1f;last=%@;types=%@",
                      enabled ? 1 : 0, installed ? 1 : 0, count, totalMs,
                      count > 0 ? totalMs / Double(count) : 0, maxMs, last, encoding)
    }
}
