#if DEBUG
import UIKit
import NibStroke
import NibEditing

/// `-NibRecordInk` or Ink Lab > Record Pencil Input (DEBUG builds): records every stroke's input as an
/// `InkRecording` (nib.inkrec v2: with Pencil Pro roll, contact radius and hover,
/// NibStroke). Every coalesced sample,
/// predicted sample and late property update is kept with its touch timestamp and the moment the app
/// handled it (`handledAt`, CACurrentMediaTime).
///
/// Strokes: `InkInputRecognizer` calls `engineBegan`, `record`, `updates` and `end` (Nib Ink is the only input;
/// there is no PencilKit hook).
///
/// One file per app session, `<Application Support>/Nib/InkRecordings/<yyyyMMdd-HHmmss>.nibinkrec.json`,
/// rewritten atomically (off the main thread) after each stroke. `pageScale` at the top is the page
/// zoom of the most recent stroke (the format has one per recording).
final class InkRecorder {
    /// UserDefaults key of the Ink Lab switch (Settings > Troubleshooting > Debug Mode, DEBUG builds).
    static let settingKey = "inkLabRecord"
    /// On with `-NibRecordInk` or the Ink Lab switch; read once per launch.
    static let isRequested = ProcessInfo.processInfo.arguments.contains("-NibRecordInk")
        || UserDefaults.standard.bool(forKey: settingKey)
    static let shared: InkRecorder? = isRequested ? InkRecorder() : nil

    private struct Open {
        var stroke: InkRecording.Stroke
        var engine: Bool
        var pageScale: Double
        /// Properties each estimation index still expected when its sample (or last update) arrived, to
        /// tell which properties an update carries (the final update's `estimatedProperties`
        /// is empty, so it cannot say).
        var expecting: [Int: UITouch.Properties] = [:]
    }

    /// The tool the editor has selected: the preset colour and PencilKit ink type, recorded
    /// instead of the canvas tool's colour getter (which returns PencilKit's dark-mode conversion).
    struct ToolInfo {
        var name: String
        var inkType: String
        var rgba: [Double]
        var width: Double
    }

    /// Set by the editor whenever its tools change (`applyTools`).
    var currentTool: ToolInfo?

    private var recording: InkRecording
    private var open: [ObjectIdentifier: Open] = [:]
    private var screenNoted = false
    let fileURL: URL
    private let writer = DispatchQueue(label: "com.matyasrathonyi.nib.inkrecorder", qos: .utility)

    private init() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appending(path: "Nib/InkRecordings", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appending(path: "\(f.string(from: Date())).nibinkrec.json")
        recording = InkRecording(device: Self.deviceDescription(), pageScale: 1, strokes: [])
        print("[ink] recording strokes to \(fileURL.path)")
    }

    // MARK: Engine strokes (InkInputRecognizer)

    func engineBegan(touch: UITouch, style: StrokeStyle, pageScale: Double) {
        let c = style.color
        open[ObjectIdentifier(touch)] = Open(
            stroke: .init(tool: style.tool.name, width: style.width, rgba: [c.r, c.g, c.b, c.a],
                          stabilization: style.stabilization, touchType: Self.name(touch.type), events: [],
                          pageScale: pageScale, inkType: currentTool?.inkType ?? "monoline"),
            engine: true, pageScale: pageScale)
    }

    /// The samples of one event for an engine stroke: coalesced touches, then (when `predicted`) the
    /// predicted ones.
    func record(_ phase: UITouch.Phase, touch: UITouch, event: UIEvent?, view: UIView?,
                toPage: (CGPoint) -> CGPoint, predicted: Bool) {
        let id = ObjectIdentifier(touch)
        guard open[id]?.engine == true else { return }
        append(phase, touch: touch, event: event, view: view, toPage: toPage, predicted: predicted, to: id)
    }

    /// Late force and angle values (`touchesEstimatedPropertiesUpdated`), for whichever stroke is open.
    /// Every update stores force, altitude, azimuth and (Pencil) roll as the update touch reports them,
    /// unconditionally; `props` is what the sample expected before minus what it still expects.
    func updates(_ touches: Set<UITouch>, view: UIView?, toPage: (CGPoint) -> CGPoint) {
        let now = CACurrentMediaTime()
        for t in touches {
            guard let index = t.estimationUpdateIndex?.intValue else { continue }
            // Updates come on copies of the touch: put them on the one open stroke of the same type.
            guard let id = open.first(where: { $0.value.stroke.touchType == Self.name(t.type) })?.key else { continue }
            let s = InkInputRecognizer.sample(t, in: view, toPage: toPage)
            let still = t.estimatedPropertiesExpectingUpdates
            let before = open[id]?.expecting[index] ?? [.force, .altitude, .azimuth, .roll]
            let carried = before.subtracting(still)
            if still.isEmpty { open[id]?.expecting[index] = nil } else { open[id]?.expecting[index] = still }
            open[id]?.stroke.events.append(.init(
                kind: .update, phase: Self.name(t.phase), handledAt: now, t: t.timestamp, x: s.x, y: s.y,
                force: s.force, altitude: s.altitude, azimuth: s.azimuth,
                estimationIndex: index, expects: Self.names(still),
                roll: t.type == .pencil ? Double(t.rollAngle) : nil,
                majorRadius: Double(t.majorRadius), radiusTolerance: Double(t.majorRadiusTolerance),
                props: Self.names(carried)))
        }
    }

    /// The stroke of `touch` ended (or was cancelled): it joins the session file.
    func end(touch: UITouch, cancelled: Bool) {
        guard let o = open.removeValue(forKey: ObjectIdentifier(touch)) else { return }
        var stroke = o.stroke
        if cancelled, let last = stroke.events.last {
            stroke.events.append(.init(kind: .sample, phase: "cancelled", handledAt: CACurrentMediaTime(),
                                       t: last.t, x: last.x, y: last.y))
        }
        guard !stroke.events.isEmpty else { return }
        recording.strokes.append(stroke)
        recording.pageScale = o.pageScale
        let snapshot = recording, url = fileURL
        writer.async {
            do {
                try snapshot.encoded().write(to: url, options: .atomic)
            } catch {
                print("[ink] recording write failed: \(error)")
            }
        }
    }

    // MARK: Hover (Apple Pencil Pro and M-series iPads)

    /// A Pencil hover event over a page canvas (`UIHoverGestureRecognizer`), between strokes. Kept to
    /// the newest 20 000 events.
    func hover(_ g: UIHoverGestureRecognizer, canvas: any InkCanvasGeometry) {
        let z = canvas.zoomScale > 0 ? Double(canvas.zoomScale) : 1
        let p = g.location(in: canvas)
        let phase: String = switch g.state {
        case .began: "regionEntered"
        case .changed: "regionMoved"
        default: "regionExited"
        }
        var list = recording.hover ?? []
        if list.count >= 20_000 { list.removeFirst(5_000) }
        list.append(.init(kind: .hover, phase: phase, handledAt: CACurrentMediaTime(), t: CACurrentMediaTime(),
                          x: Double(p.x) / z, y: Double(p.y) / z, altitude: Double(g.altitudeAngle),
                          azimuth: Double(g.azimuthAngle(in: canvas)), roll: Double(g.rollAngle),
                          zOffset: Double(g.zOffset)))
        recording.hover = list
    }

    // MARK: Events

    private func append(_ phase: UITouch.Phase, touch: UITouch, event: UIEvent?, view: UIView?,
                        toPage: (CGPoint) -> CGPoint, predicted: Bool, to id: ObjectIdentifier) {
        let now = CACurrentMediaTime()
        if !screenNoted, let screen = view?.window?.windowScene?.screen {
            screenNoted = true
            recording.device += ", screen scale \(screen.scale), max fps \(screen.maximumFramesPerSecond)"
        }
        let phaseName = Self.name(phase)
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        var events: [InkRecording.Event] = []
        events.reserveCapacity(coalesced.count + 4)
        for c in coalesced {
            let s = InkInputRecognizer.sample(c, in: view, toPage: toPage)
            let expects = c.estimatedPropertiesExpectingUpdates
            if !expects.isEmpty, let i = c.estimationUpdateIndex?.intValue { open[id]?.expecting[i] = expects }
            events.append(.init(kind: .sample, phase: phaseName, handledAt: now, t: s.t, x: s.x, y: s.y,
                                force: s.force, altitude: s.altitude, azimuth: s.azimuth,
                                estimationIndex: expects.isEmpty ? nil : c.estimationUpdateIndex?.intValue,
                                expects: expects.isEmpty ? nil : Self.names(expects),
                                roll: c.type == .pencil ? Double(c.rollAngle) : nil,
                                majorRadius: Double(c.majorRadius), radiusTolerance: Double(c.majorRadiusTolerance)))
        }
        if predicted, phase != .ended, phase != .cancelled, let future = event?.predictedTouches(for: touch) {
            for p in future {
                let s = InkInputRecognizer.sample(p, in: view, toPage: toPage)
                events.append(.init(kind: .predicted, phase: phaseName, handledAt: now, t: s.t, x: s.x, y: s.y,
                                    force: s.force, altitude: s.altitude, azimuth: s.azimuth,
                                    roll: p.type == .pencil ? Double(p.rollAngle) : nil))
            }
        }
        open[id]?.stroke.events.append(contentsOf: events)
    }

    // MARK: Names

    static func name(_ type: UITouch.TouchType) -> String {
        switch type {
        case .direct: "direct"
        case .indirect: "indirect"
        case .pencil: "pencil"
        case .indirectPointer: "indirectPointer"
        @unknown default: "type\(type.rawValue)"
        }
    }

    static func name(_ phase: UITouch.Phase) -> String {
        switch phase {
        case .began: "began"
        case .moved: "moved"
        case .stationary: "stationary"
        case .ended: "ended"
        case .cancelled: "cancelled"
        case .regionEntered: "regionEntered"
        case .regionMoved: "regionMoved"
        case .regionExited: "regionExited"
        @unknown default: "phase\(phase.rawValue)"
        }
    }

    /// The recording's ink type of a tool (the names PencilKit's ink types had, which the recording format keeps):
    /// nil for tools that draw no ink.
    static func inkTypeName(_ tools: ToolState) -> String? {
        switch tools.tool {
        case .pen:
            switch tools.penType {
            case .fountain: "pen"
            case .ball: "monoline"
            case .brush: "fountainPen"
            }
        case .pencil: "pencil"
        case .highlighter: "marker"
        case .tape, .drawShape: "monoline"
        case .lasso, .eraser: nil
        }
    }

    static func names(_ p: UITouch.Properties) -> [String] {
        var out: [String] = []
        if p.contains(.force) { out.append("force") }
        if p.contains(.altitude) { out.append("altitude") }
        if p.contains(.azimuth) { out.append("azimuth") }
        if p.contains(.location) { out.append("location") }
        if p.contains(.roll) { out.append("roll") }
        return out
    }

    /// Model identifier, OS and app build.
    static func deviceDescription() -> String {
        var model = ""
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            model = "\(sim) (simulator)"
        } else {
            #if targetEnvironment(macCatalyst)
            var size = 0
            sysctlbyname("hw.model", nil, &size, nil, 0)
            var buffer = [CChar](repeating: 0, count: max(size, 1))
            sysctlbyname("hw.model", &buffer, &size, nil, 0)
            model = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            #else
            var info = utsname()
            uname(&info)
            model = withUnsafeBytes(of: &info.machine) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            #endif
        }
        let device = UIDevice.current
        let bundle = Bundle.main.infoDictionary
        let version = bundle?["CFBundleShortVersionString"] as? String ?? "?"
        let build = bundle?["CFBundleVersion"] as? String ?? "?"
        #if targetEnvironment(macCatalyst)
        let os = "Mac Catalyst, macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #else
        let os = "\(device.systemName) \(device.systemVersion)"
        #endif
        return "\(model), \(os), Nib \(version) (\(build))"
    }
}
#endif
