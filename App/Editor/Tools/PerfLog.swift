import UIKit
import os
import NibPerf

/// Signposts for the editor chrome's budget rows (tool switch, popover and menu open within 50 ms).
/// Instruments shows the `NibChrome` intervals; with `-NibPerfLog` (DEBUG) each one is also logged
/// as `[NibPerf] <name> <ms>` for quick reads from the simulator log. Costs one clock read when off.
@MainActor
enum PerfLog {
    static let signposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "NibChrome")
    #if DEBUG
    static let isLogging = ProcessInfo.processInfo.arguments.contains("-NibPerfLog")
    #else
    static let isLogging = false
    #endif

    /// Times `work` on the main thread, through the shared harness (`Perf`, its report and
    /// signposts) so the chrome's numbers sit next to every other area's.
    static func measure<T>(_ name: StaticString, _ work: () -> T) -> T {
        let interval = Perf.begin(name)
        let result = work()
        let ms = interval.end()
        if isLogging { NSLog("[NibPerf] %@ %.2f ms", "\(name)", ms) }
        return result
    }

    static func log(_ name: String, since start: CFTimeInterval) {
        let ms = (CACurrentMediaTime() - start) * 1000
        signposter.emitEvent("chrome", "\(name, privacy: .public)")
        Perf.record(name, ms)
        if isLogging { NSLog("[NibPerf] %@ %.2f ms", name, ms) }
    }
}

/// From the tap that opens a tool popover to its first layout (content built and sized, the frame
/// that shows it is next).
@MainActor
enum PopoverTiming {
    private static var pending: (name: String, start: CFTimeInterval)?
    private static var appearing: (name: String, start: CFTimeInterval)?

    static func record(_ kind: ToolPopoverController.Kind, since start: CFTimeInterval, controller: UIViewController) {
        pending = ("popover.\(kind).laidOut", start)
        appearing = ("popover.\(kind).appeared", start)
    }

    static func laidOut() {
        guard let p = pending else { return }
        pending = nil
        PerfLog.log(p.name, since: p.start)
        // The first frame with the popover in it is the next commit.
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated { PerfLog.log(p.name.replacingOccurrences(of: "laidOut", with: "committed"), since: p.start) }
        }
    }

    static func appeared() {
        guard let p = appearing else { return }
        appearing = nil
        PerfLog.log(p.name, since: p.start)
    }
}

/// Where opening a notebook spends its time, from the editor's `viewDidLoad` (the cover's
/// content is made right after the tap) to the cover's transition end and the first page drawn.
/// Logged as `[NibPerf] open.<step> <ms>` with `-NibPerfLog`; signposts always.
@MainActor
enum OpenTiming {
    private static var start: CFTimeInterval?
    private static var seen = Set<String>()

    static func begin() {
        start = CACurrentMediaTime()
        seen = []
        PerfLog.log("open.begin", since: start ?? 0)
        #if DEBUG
        OpenFrameProbe.run()
        #endif
    }

    /// Logs `step` once per open, in ms since `begin`.
    static func mark(_ step: String) {
        guard let start, !seen.contains(step) else { return }
        seen.insert(step)
        PerfLog.log("open.\(step)", since: start)
        // The field log's open (FieldPerf) takes the steps TabSwitchClock does not already mark.
        switch step {
        case "pagesCommitted": FieldPerf.mark("committed")
        case "didAppear": FieldPerf.mark("appeared")
        default: break
        }
    }
}

#if DEBUG
/// DEBUG with `-NibOpenProbe`: an in-app version of the iPad speed test. From
/// `OpenTiming.begin` for 1.5 s, each frame snapshots the window at 1/8 scale and logs
/// `[NibPerf] probe <ms> <percent of pixels changed since the last frame>`; the last line with a change
/// above 0.3 percent is when the screen settled.
@MainActor
final class OpenFrameProbe: NSObject {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-NibOpenProbe")
    private static var current: OpenFrameProbe?
    private var link: CADisplayLink?
    private var start = CACurrentMediaTime()
    private var last: [UInt8]?
    private var lines: [String] = []
    /// `fromStart` runs: the first frame and, per later frame, the percent of pixels changed since it.
    private var first: [UInt8]?
    private var sinceStart: [(t: Double, percent: Double)] = []
    private var fromStart = false

    private static var runs = 0

    /// Frames are written from `framesFrom` ms on (`-NibOpenProbeFrames`); a push or a dismissal wants all.
    private var framesFrom: Double = 480
    private var label = "open"

    /// `fromStart`: time from the change since the first frame instead of frame to frame. A fade spread over many
    /// frames (the system library menu, 0.1 to 0.5 percent per frame) can stay under 0.3 percent in every frame and
    /// leave no result: "first" is the first frame more than 0.3 percent away from the first frame, "settled" the
    /// frame from which the change since the first frame stays within 0.3 points of its last value.
    static func run(_ label: String = "open", framesFrom: Double = 480, fromStart: Bool = false) {
        guard isOn else { return }
        // UIKit asks `presentationControllerShouldDismiss` several times for one tap: time from the first.
        if let current, current.label == label { return }
        runs += 1
        current?.stop()
        let probe = OpenFrameProbe()
        probe.framesFrom = framesFrom
        probe.label = label
        probe.fromStart = fromStart
        current = probe
        let link = CADisplayLink(target: probe, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        probe.link = link
    }

    private func stop() {
        guard link != nil else { return }
        link?.invalidate()
        link = nil
        // The last touch down and up, in ms from this probe's start (negative: before it).
        let down = TouchClock.lastDown.map { String(format: "%.0f", ($0 - start) * 1000) } ?? "-"
        let up = TouchClock.lastUp.map { String(format: "%.0f", ($0 - start) * 1000) } ?? "-"
        NSLog("[NibPerf] probe %@ %d touchDown %@ touchUp %@\n%@", label, Self.runs, down, up, lines.joined(separator: "\n"))
        // More redesign: the first frame that changed and the last one (settled), in ms from the start, per label.
        let changed = lines.compactMap { line -> Double? in
            let parts = line.split(separator: " ").compactMap { Double($0) }
            return parts.count == 2 && parts[1] > 0.3 ? parts[0] : nil
        }
        if fromStart {
            if let end = sinceStart.last?.percent, let first = sinceStart.first(where: { $0.percent > 0.3 })?.t {
                let settled = sinceStart.indices.first { i in sinceStart[i...].allSatisfy { abs($0.percent - end) <= 0.3 } }
                    .map { sinceStart[$0].t } ?? first
                Self.results[label, default: []].append(String(format: "%.0f/%.0f", first, max(first, settled)))
            }
        } else if let first = changed.first, let last = changed.last {
            Self.results[label, default: []].append(String(format: "%.0f/%.0f", first, last))
        }
        Self.current = nil
    }

    /// `first/settled` ms of each finished run, by label (the `openprobe <label>` debug verb).
    static var results: [String: [String]] = [:]

    @objc private func tick() {
        let t = (CACurrentMediaTime() - start) * 1000
        TouchClock.install()
        guard t < 1500 else { return stop() }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let size = CGSize(width: (window.bounds.width / 8).rounded(), height: (window.bounds.height / 8).rounded())
        let w = Int(size.width), h = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            UIGraphicsPushContext(ctx)
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
            UIGraphicsPopContext()
        }
        if t >= framesFrom, ProcessInfo.processInfo.arguments.contains("-NibOpenProbeFrames"),
           let image = pixels.withUnsafeMutableBytes({ buf -> CGImage? in
               CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
           }) {
            let url = FileManager.default.temporaryDirectory.appending(path: String(format: "probe%d-%04.0f.png", Self.runs, t))
            try? UIImage(cgImage: image).pngData()?.write(to: url)
        }
        if let last {
            lines.append(String(format: "%.0f %.2f", t, Self.percentChanged(pixels, last)))
        }
        if fromStart {
            if let first { sinceStart.append((t, Self.percentChanged(pixels, first))) } else { first = pixels }
        }
        last = pixels
    }

    /// Percent of RGBA pixels whose largest channel moved by more than 24.
    private static func percentChanged(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var changed = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            let d = max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2])))
            if d > 24 { changed += 1 }
        }
        return Double(changed) / Double(a.count / 4) * 100
    }
}
/// The times of the last touch down and up anywhere in the key window (a recognizer that never
/// interferes), so the probe can time from the finger instead of from a UIKit callback.
@MainActor
final class TouchClock: NSObject, UIGestureRecognizerDelegate {
    static var lastDown: CFTimeInterval?
    static var lastUp: CFTimeInterval?
    private static let shared = TouchClock()
    private static var installed = Set<ObjectIdentifier>()

    static func install() {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
              !installed.contains(ObjectIdentifier(window)) else { return }
        installed.insert(ObjectIdentifier(window))
        let g = UILongPressGestureRecognizer(target: shared, action: #selector(touched(_:)))
        g.minimumPressDuration = 0
        g.cancelsTouchesInView = false
        g.delaysTouchesBegan = false
        g.delaysTouchesEnded = false
        g.delegate = shared
        window.addGestureRecognizer(g)
    }

    @objc private func touched(_ g: UIGestureRecognizer) {
        switch g.state {
        case .began: Self.lastDown = CACurrentMediaTime()
        case .ended, .cancelled: Self.lastUp = CACurrentMediaTime()
        default: break
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The More panel: with `-NibOpenProbe`, a touch down on More starts `OpenFrameProbe` labelled `more`, so
/// the old system menu (`-NibSystemMoreMenu`) and the panel are timed the same way: from the finger's touch down to
/// the first frame that changed and the last (settled), from window pictures. Read with `openprobe more`.
@MainActor
enum MoreOpenProbe {
    static func install(on button: UIButton) {
        guard OpenFrameProbe.isOn else { return }
        button.addAction(UIAction { _ in OpenFrameProbe.run("more", framesFrom: 100_000) }, for: .touchDown)
    }
}
#endif
