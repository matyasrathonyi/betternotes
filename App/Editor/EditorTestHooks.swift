import UIKit
import NibEditing
import NibStroke
import NibInk
import NibInkFile

/// Hooks for UI tests. Active only in DEBUG builds launched with `-NibTestHooks`:
/// a `debug.status` element whose value is `strokes=..;pages=..;page=..;undo=..;redo=..;finger=..;tool=..;zoom=..;snap=..`
/// (`fitw` is the zoom at which the page is as wide as the screen)
/// (`snap` is the last Draw and Hold or straight-line result: a shape kind, `none`, or `-` before any stroke;
/// `inkrt` is the last nib.ink round trip from the Share menu's debug import: strokes before > after and
/// differing pixels of the two renders)
/// and a `debug.inject` button that adds one stroke to the current page through the normal undo and save path.
/// `-NibAnyInput` forces finger drawing on regardless of the saved setting; `-NibPencilOnly` forces it off.
/// (`off` is the page stack's content offset and `axis` its last drag's axis lock)
/// `-NibStartZoom <factor>` zooms after opening, for sharpness checks.
@MainActor
final class EditorTestHooks {
    static var isEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-NibTestHooks")
        #else
        false
        #endif
    }

    static var forceAnyInput: Bool {
        // NIB_INK too: the field build is checked on the iPad with finger strokes.
        #if DEBUG || NIB_INK
        ProcessInfo.processInfo.arguments.contains("-NibAnyInput")
        #else
        false
        #endif
    }

    /// `-NibStartPenType ball|fountain|brush` (DEBUG and NIB_INK field builds, only together
    /// with `-NibStorageRoot <name>`): the editor starts on the Pen tool with that pen type, and its tool state
    /// is read and saved under `editorToolState-<name>` (`toolStateKey`), so the real saved tools are never
    /// read or written.
    nonisolated static var startPenType: ToolState.PenType? {
        #if DEBUG || NIB_INK
        // Only when storage really opened a test library (the same rule as StorageSession: a missing or empty
        // `-NibStorageRoot` opens the real library, and then this hook does nothing).
        let args = ProcessInfo.processInfo.arguments
        guard LaunchArguments.testLibrary(in: args) != nil,
              let pen = LaunchArguments.value("-NibStartPenType", in: args) else { return nil }
        return ToolState.PenType(rawValue: pen)
        #else
        return nil
        #endif
    }

    /// The editor's tool state key: `editorToolState`, or the test library's own one under `startPenType`.
    nonisolated static var toolStateKey: String {
        let base = ToolStateStore().key
        guard startPenType != nil, let root = LaunchArguments.testLibrary(in: ProcessInfo.processInfo.arguments) else { return base }
        return base + "-" + root.replacingOccurrences(of: "/", with: "_")
    }

    /// `-NibPencilOnly` forces Pencil Only on, so one finger scrolls the pages.
    static var forcePencilOnly: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-NibPencilOnly")
        #else
        false
        #endif
    }

    /// `-NibStartZoom <factor>`: zoom to that multiple of fit (then bake) once the notebook is open.
    static var startZoom: CGFloat? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibStartZoom"), i + 1 < args.count,
              let v = Double(args[i + 1]), v > 0 else { return nil }
        return CGFloat(v)
        #else
        nil
        #endif
    }

    /// `-NibSlowPageLoad <seconds>`: each page's ink read waits that long first, so a tab switch places the pages
    /// before the page's ink is in (the order seen on the iPad, TabSwitchUITests).
    nonisolated static var slowPageLoad: Double? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibSlowPageLoad"), i + 1 < args.count,
              let v = Double(args[i + 1]), v > 0 else { return nil }
        return v
        #else
        nil
        #endif
    }

    /// `-NibSlowClose <seconds>`: each editor close waits that long before it saves, so a test can tap a tab
    /// during the save (TabSwitchUITests).
    static var slowClose: Double? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibSlowClose"), i + 1 < args.count,
              let v = Double(args[i + 1]), v > 0 else { return nil }
        return v
        #else
        nil
        #endif
    }

    /// `-NibExportDirectory <path>`: exports are written there and the share sheet is skipped.
    static var exportDirectory: URL? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibExportDirectory"), i + 1 < args.count else { return nil }
        return URL(filePath: args[i + 1], directoryHint: .isDirectory)
        #else
        nil
        #endif
    }

    private let status = UILabel()
    private let inject = UIButton(type: .system)

    /// `debug.refresh`: re-reads the status without touching the page (idle checks read counters).
    private let refreshButton = UIButton(type: .system)
    /// `debug.squeeze`: opens or closes the Pencil Pro squeeze palette without a Pencil Pro.
    private let squeezeButton = UIButton(type: .system)
    /// `debug.pinch`: type `<factor>,<velocity>` and return: a pinch ends there.
    private let pinchField = UITextField()
    /// `debug.squeezeAt`: type `<x>,<y>` (or `<x>,<y>,<azimuth in degrees>`) and return: the
    /// next `debug.squeeze` opens the palette there, as if the Pencil hovered at that point of the
    /// editor view (with its barrel pointing that way).
    private let squeezeAtField = UITextField()
    private(set) static var squeezePoint: CGPoint?
    private(set) static var squeezeAzimuth: CGFloat?
    /// Set by the editor: hovers the Pencil over a squeeze palette item (`hover,<id>` typed into `debug.squeezeAt`).
    static var squeezeHover: ((String) -> Void)?
    /// `laser,dot,<x>,<y>` or `laser,line,<x>,<y>,<x>,<y>...` typed into `debug.squeezeAt`: a frozen
    /// laser dot or trail for screenshots (set by the editor).
    static var laserSample: ((ToolState.LaserMode, [CGPoint]) -> Void)?
    private var onPinch: ((CGFloat, CGFloat) -> Void)?
    /// `debug.cmd`: type a command and return (`width 1.8`, `pkdump`, `clear`);
    /// the editor answers in `debug.answer`.
    private let commandField = UITextField()
    private let answer = UILabel()
    var onCommand: ((String) -> String)?

    init(in view: UIView, onInject: @escaping () -> Void, onRefresh: @escaping () -> Void = {},
         onSqueeze: @escaping () -> Void = {}, onPinch: ((CGFloat, CGFloat) -> Void)? = nil) {
        status.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        status.textColor = .white
        status.alpha = 0.6
        status.numberOfLines = 0
        status.lineBreakMode = .byCharWrapping
        status.textAlignment = .right
        status.isAccessibilityElement = true
        status.accessibilityIdentifier = "debug.status"
        status.translatesAutoresizingMaskIntoConstraints = false
        inject.setTitle("inject", for: .normal)
        inject.titleLabel?.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        inject.alpha = 0.6
        inject.accessibilityIdentifier = "debug.inject"
        inject.addAction(UIAction { _ in onInject() }, for: .primaryActionTriggered)
        inject.translatesAutoresizingMaskIntoConstraints = false
        refreshButton.setTitle("refresh", for: .normal)
        refreshButton.titleLabel?.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        refreshButton.alpha = 0.6
        refreshButton.accessibilityIdentifier = "debug.refresh"
        refreshButton.addAction(UIAction { _ in onRefresh() }, for: .primaryActionTriggered)
        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        squeezeButton.setTitle("squeeze", for: .normal)
        squeezeButton.titleLabel?.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        squeezeButton.alpha = 0.6
        squeezeButton.accessibilityIdentifier = "debug.squeeze"
        squeezeButton.addAction(UIAction { _ in onSqueeze() }, for: .primaryActionTriggered)
        squeezeButton.translatesAutoresizingMaskIntoConstraints = false
        self.onPinch = onPinch
        pinchField.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        pinchField.textColor = .white
        pinchField.alpha = 0.6
        pinchField.placeholder = "pinch"
        pinchField.accessibilityIdentifier = "debug.pinch"
        pinchField.autocorrectionType = .no
        pinchField.addAction(UIAction { [weak self] _ in self?.pinchEntered() }, for: .editingDidEndOnExit)
        pinchField.translatesAutoresizingMaskIntoConstraints = false
        squeezeAtField.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        squeezeAtField.textColor = .white
        squeezeAtField.alpha = 0.6
        squeezeAtField.placeholder = "sq at"
        squeezeAtField.accessibilityIdentifier = "debug.squeezeAt"
        squeezeAtField.autocorrectionType = .no
        squeezeAtField.addAction(UIAction { [weak self] _ in self?.squeezeAtEntered() }, for: .editingDidEndOnExit)
        squeezeAtField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        view.addSubview(inject)
        view.addSubview(refreshButton)
        view.addSubview(squeezeButton)
        view.addSubview(pinchField)
        view.addSubview(squeezeAtField)
        commandField.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        commandField.textColor = .white
        commandField.alpha = 0.6
        commandField.placeholder = "cmd"
        commandField.accessibilityIdentifier = "debug.cmd"
        commandField.autocorrectionType = .no
        commandField.autocapitalizationType = .none
        commandField.addAction(UIAction { [weak self] _ in self?.commandEntered() }, for: .editingDidEndOnExit)
        commandField.translatesAutoresizingMaskIntoConstraints = false
        answer.isAccessibilityElement = true
        answer.accessibilityIdentifier = "debug.answer"
        answer.accessibilityValue = "-"
        answer.alpha = 0.01
        answer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(commandField)
        view.addSubview(answer)
        NSLayoutConstraint.activate([
            commandField.trailingAnchor.constraint(equalTo: squeezeAtField.leadingAnchor, constant: -4), // left of debug.squeezeAt
            commandField.centerYAnchor.constraint(equalTo: inject.centerYAnchor),
            commandField.widthAnchor.constraint(equalToConstant: 60),
            commandField.heightAnchor.constraint(equalToConstant: 30),
            answer.trailingAnchor.constraint(equalTo: commandField.trailingAnchor),
            answer.topAnchor.constraint(equalTo: commandField.bottomAnchor),
            answer.widthAnchor.constraint(equalToConstant: 10),
            answer.heightAnchor.constraint(equalToConstant: 10),
        ])
        NSLayoutConstraint.activate([
            pinchField.trailingAnchor.constraint(equalTo: squeezeButton.leadingAnchor, constant: -4),
            pinchField.centerYAnchor.constraint(equalTo: inject.centerYAnchor),
            squeezeAtField.trailingAnchor.constraint(equalTo: pinchField.leadingAnchor, constant: -4),
            squeezeAtField.centerYAnchor.constraint(equalTo: inject.centerYAnchor),
            squeezeAtField.widthAnchor.constraint(equalToConstant: 60),
            squeezeAtField.heightAnchor.constraint(equalToConstant: 30),
            pinchField.widthAnchor.constraint(equalToConstant: 60),
            pinchField.heightAnchor.constraint(equalToConstant: 30),
            squeezeButton.trailingAnchor.constraint(equalTo: refreshButton.leadingAnchor, constant: -4),
            squeezeButton.centerYAnchor.constraint(equalTo: inject.centerYAnchor),
            squeezeButton.widthAnchor.constraint(equalToConstant: 50),
            squeezeButton.heightAnchor.constraint(equalToConstant: 30),
            refreshButton.trailingAnchor.constraint(equalTo: inject.leadingAnchor, constant: -4),
            refreshButton.centerYAnchor.constraint(equalTo: inject.centerYAnchor),
            refreshButton.widthAnchor.constraint(equalToConstant: 44),
            refreshButton.heightAnchor.constraint(equalToConstant: 30),
        ])
        NSLayoutConstraint.activate([
            inject.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            // Top right, under the tab and tool rows (90 pt): the bottom edge belongs to the find
            // bar, whose next arrow this button used to cover.
            inject.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 96),
            inject.widthAnchor.constraint(equalToConstant: 44),
            inject.heightAnchor.constraint(equalToConstant: 30),
            // Wrapped under the button at the right edge, clear of the centred options capsule.
            status.trailingAnchor.constraint(equalTo: inject.trailingAnchor),
            status.topAnchor.constraint(equalTo: inject.bottomAnchor, constant: 2),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 150),
        ])
    }

    private func squeezeAtEntered() {
        let text = squeezeAtField.text ?? ""
        squeezeAtField.text = ""
        if text.hasPrefix("hover,") {
            // `hover,<palette item id>` (squeeze rework): the Pencil hovers over that item of the open palette.
            Self.squeezeHover?(String(text.dropFirst(6)))
            return
        }
        if text.hasPrefix("laser,") {
            let parts = text.split(separator: ",")
            let n = parts.dropFirst(2).compactMap { Double($0) }
            let pts = stride(from: 0, to: n.count - 1, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
            Self.laserSample?(parts.count > 1 && parts[1] == "line" ? .line : .dot, pts)
            return
        }
        let v = text.split(separator: ",").compactMap { Double($0) }
        Self.squeezePoint = v.count >= 2 ? CGPoint(x: v[0], y: v[1]) : nil
        Self.squeezeAzimuth = v.count == 3 ? CGFloat(v[2]) * .pi / 180 : nil
    }

    /// `views?`: every view in the window (what an accessibility snapshot walks), shown ones (no hidden or clear
    /// ancestor), and the classes with the most views, shown and in all.
    static func viewCensus(_ window: UIWindow?) -> String {
        guard let window else { return "no window" }
        var all = 0, shown = 0
        var byClass: [String: Int] = [:], shownByClass: [String: Int] = [:]
        func walk(_ v: UIView, visible: Bool) {
            all += 1
            let vis = visible && !v.isHidden && v.alpha > 0.01
            let name = String(describing: type(of: v))
            byClass[name, default: 0] += 1
            if vis { shown += 1; shownByClass[name, default: 0] += 1 }
            for s in v.subviews { walk(s, visible: vis) }
        }
        for w in window.windowScene?.windows ?? [window] { walk(w, visible: true) }
        let top = { (d: [String: Int]) in d.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key)=\($0.value)" }.joined(separator: ",") }
        return "all=\(all);shown=\(shown);top=\(top(byClass));shownTop=\(top(shownByClass))"
    }

    private static var tabPicturesCheck: String {
        #if DEBUG
        PaperPicture.debugSelfCheck()
        #else
        "no"
        #endif
    }

    private func commandEntered() {
        let text = (commandField.text ?? "").trimmingCharacters(in: .whitespaces)
        commandField.text = ""
        #if DEBUG
        // `zoomtrace <x>,<y>` (window points) starts a per-frame zoom trace, `zoomtrace?` stops it (`ZoomTrace`).
        if text.hasPrefix("zoomtrace ") {
            let v = text.dropFirst(10).split(separator: ",").compactMap { Double($0) }
            answer.accessibilityValue = v.count == 2
                ? ZoomTrace.start(at: CGPoint(x: v[0], y: v[1]), in: commandField.window) : "zoomtrace: x,y"
            return
        }
        if text == "zoomtrace?" {
            answer.accessibilityValue = ZoomTrace.stop(writingTo: FileManager.default.temporaryDirectory)
            return
        }
        #endif
        // Zoom to sharp: the `zoom` field events of this launch (ZoomPerf), newest last.
        let reply = text == "zoomperf?" ? ZoomPerf.debugEvents : text == "scrollperf?" ? ScrollPerf.debugEvents
            : text == "scrollblank?" ? (ScrollBlankWatch.recent.isEmpty ? "none" : ScrollBlankWatch.recent.joined(separator: " | "))
            : text == "previews?" ? PagePreview.summary
            : text == "tabperf?" ? FieldPerf.debugTabEvents : text == "tabpics?" ? PaperPicture.pinSummary
            : text == "tabpics check" ? Self.tabPicturesCheck
            : text == "views?" ? Self.viewCensus(commandField.window) : text == "axcost?" ? AXSnapshotProbe.summary : text == "axcost*" ? AXSnapshotProbe.records : onCommand?(text) ?? "no handler"
        answer.accessibilityValue = reply
    }

    /// Every stroke of the page: tool, nominal width, point count, median drawn width (2r) and the range of widths and
    /// forces, and its box, one stroke per line (for width calibration).
    static func pointSizeDump(_ drawing: NibDrawing) -> String {
        drawing.strokes.enumerated().map { i, e in
            let pts = e.pagePoints
            let w = pts.map { 2 * $0.r }.sorted(), f = pts.map(\.force).sorted()
            let b = e.bounds.isNull ? .zero : e.bounds
            return String(format: "s%d tool=%@ width=%.3f n=%d w=%.3f wRange=%.3f..%.3f force=%.3f..%.3f bounds=%.2f,%.2f,%.2f,%.2f",
                          i, "\(e.tool)", e.width, pts.count, w.isEmpty ? 0 : w[w.count / 2], w.first ?? 0, w.last ?? 0,
                          f.first ?? 0, f.last ?? 0, b.minX, b.minY, b.width, b.height)
        }.joined(separator: "\n")
    }

    private func pinchEntered() {
        let v = (pinchField.text ?? "").split(separator: ",").compactMap { Double($0) }
        pinchField.text = ""
        guard v.count == 2 else { return }
        onPinch?(CGFloat(v[0]), CGFloat(v[1]))
    }

    func update(strokes: Int, pages: Int, page: Int, canUndo: Bool, canRedo: Bool, finger: Bool,
                tool: String, zoom: CGFloat, snap: String, inkRoundTrip: String, canvasPinch: Int = 0,
                engine: String = "-", fitWidth: CGFloat = 0, pinch: String = "-",
                offset: CGPoint = .zero, axis: String = "-", pill: String = "-", objects: String = "-") {
        let value = "strokes=\(strokes);pages=\(pages);page=\(page);undo=\(canUndo ? 1 : 0);redo=\(canRedo ? 1 : 0);"
            + "finger=\(finger ? 1 : 0);tool=\(tool);zoom=\(String(format: "%.2f", zoom));snap=\(snap);inkrt=\(inkRoundTrip)"
            + ";cpinch=\(canvasPinch);engine=\(engine);fitw=\(String(format: "%.2f", fitWidth));wsnap=\(pinch)"
            + ";off=\(String(format: "%.1f,%.1f", offset.x, offset.y));axis=\(axis)"
            // The page pill's text (it fades out, so XCUITest cannot always read it).
            + ";pill=\(pill);zanim=\(FrameAnimator.lastSummary);"
            // Ink-shape fills, shape objects, tape strips and hold snaps.
            + objects
        status.text = value
        status.accessibilityValue = value
    }

    /// Pixels that differ between two pages' ink rendered over the union of their bounds at 2x as the export draws it
    /// (`EngineInk.image`), all four channels.
    static func differingPixels(_ a: NibDrawing, _ b: NibDrawing) -> Int {
        let rect = a.bounds.union(b.bounds).integral
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return 0 }
        let w = Int(rect.width * 2), h = Int(rect.height * 2)
        func pixels(_ d: NibDrawing) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: w * h * 4)
            guard let cg = EngineInk.image(of: d, rect: rect, scale: 2),
                  let ctx = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return out }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return out
        }
        let pa = pixels(a), pb = pixels(b)
        var diff = 0
        var i = 0
        while i < pa.count {
            if pa[i] != pb[i] || pa[i + 1] != pb[i + 1] || pa[i + 2] != pb[i + 2] || pa[i + 3] != pb[i + 3] { diff += 1 }
            i += 4
        }
        return diff
    }

    /// A gently wavy Nib Ink stroke between two page points, `tool` in `color`, 3 pt wide.
    static func engineStroke(from a: CGPoint, to b: CGPoint, tool: EngineTool, color: UIColor) -> EngineStroke {
        let n = 40
        let points = (0..<n).map { i -> StrokePoint in
            let t = Double(i) / Double(n - 1)
            return StrokePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * 14) * 5,
                               t: Double(i) * 0.008, r: 1.5, force: 1)
        }
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, al: CGFloat = 1
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &bl, alpha: &al)
        return EngineStroke(tool: tool, color: InkColor(r: Double(r), g: Double(g), b: Double(bl), a: Double(al)),
                            width: 3 / BallPen.widthFactor, points: points)
    }
}
