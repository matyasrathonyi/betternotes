import UIKit
import NibPerf

/// Energy guards: what keeps the display or the main thread awake, counted, so an idle
/// regression is visible in a UI test (`-NibEnergyProbe`, element `debug.energy`) and in the field log (`energyIdle`
/// events, NIB_INK builds) instead of on the battery. Logic and the line format: NibKit NibPerf/EnergyGuard.swift.
///
/// Counted in every build (one dictionary increment per callback, nothing else):
/// - display links made through `displayLink(_:target:selector:)`: callbacks by owner, and which are alive and not
///   paused now;
/// - update links registered with `track(_:_:)`: which are enabled, and which ask for continuous updates;
/// - repeating timers that call `fired(_:)`.
/// Read only when asked (the probe or the field report): ink frames presented (`InkSurfaceView.framesPresented`) and
/// Core Animation animations that repeat forever, by a walk of the visible layers. Main run loop wake-ups are counted
/// only in the probe and field builds (a run loop observer).
@MainActor
enum EnergyRegistry {
    private static var ticks: [String: Int] = [:]
    private static var timers: [String: Int] = [:]
    private static let links = NSHashTable<EnergyLinkTarget>.weakObjects()
    private static let updateLinks = NSMapTable<AnyObject, NSString>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private static var wakes: Int?
    private static var wakeObserver: CFRunLoopObserver?

    /// `CADisplayLink(target:selector:)` whose callbacks count under `owner`. Same ownership: the link retains
    /// `target` until it is invalidated, and calls `selector` with itself as the argument.
    static func displayLink(_ owner: String, target: NSObject, selector: Selector) -> CADisplayLink {
        let t = EnergyLinkTarget(owner: owner, target: target, selector: selector)
        let link = CADisplayLink(target: t, selector: #selector(EnergyLinkTarget.tick(_:)))
        t.link = link
        links.add(t)
        return link
    }

    fileprivate static func ticked(_ owner: String) { ticks[owner, default: 0] &+= 1 }

    #if !targetEnvironment(macCatalyst)
    /// Watches an update link (weakly) under `owner`.
    static func track(_ link: UIUpdateLink, _ owner: String) {
        updateLinks.setObject(owner as NSString, forKey: link)
    }
    #endif

    /// One fire of a repeating timer owned by `owner`.
    static func fired(_ owner: String) { timers[owner, default: 0] &+= 1 }

    /// Counts main run loop wake-ups from now on (probe and field builds only).
    static func countWakes() {
        guard wakeObserver == nil else { return }
        wakes = 0
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated { EnergyRegistry.wakes? &+= 1 }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        wakeObserver = o
    }

    /// The counts now. `layers`: also walk the visible layers for endless animations (a few ms on a large screen).
    static func counts(layers: Bool) -> EnergyCounts {
        var running: [String: Int] = [:]
        for t in links.allObjects {
            if let l = t.link, !l.isPaused { running[t.owner, default: 0] += 1 }
        }
        var enabled: [String: Int] = [:], continuous: [String: Int] = [:]
        #if !targetEnvironment(macCatalyst)
        if let keys = updateLinks.keyEnumerator().allObjects as? [UIUpdateLink] {
            for l in keys where l.isEnabled {
                let owner = updateLinks.object(forKey: l).map(String.init) ?? "?"
                enabled[owner, default: 0] += 1
                if l.requiresContinuousUpdates { continuous[owner, default: 0] += 1 }
            }
        }
        #endif
        return EnergyCounts(time: CACurrentMediaTime(), ticks: ticks, running: running, updateEnabled: enabled,
                            updateContinuous: continuous, timers: timers, inkFrames: InkSurfaceView.framesPresented,
                            wakes: wakes, infinite: layers ? endlessAnimations() : [:])
    }

    /// Animations that repeat forever (or for over a minute) on layers that are shown, by the class of the layer's
    /// view (or the layer). Hidden subtrees are skipped; at most `limit` layers are visited.
    static func endlessAnimations(limit: Int = 20_000) -> [String: Int] {
        var out: [String: Int] = [:]
        var stack: [CALayer] = []
        for scene in UIApplication.shared.connectedScenes {
            guard let s = scene as? UIWindowScene else { continue }
            for w in s.windows where !w.isHidden { stack.append(w.layer) }
        }
        var visited = 0
        while let layer = stack.popLast(), visited < limit {
            visited += 1
            if layer.isHidden || layer.opacity == 0 { continue }
            for key in layer.animationKeys() ?? [] {
                guard let a = layer.animation(forKey: key) else { continue }
                let endless = a.repeatCount == .infinity || a.repeatDuration > 60 || (a.repeatCount * Float(a.duration)) > 60
                if endless { out[owner(of: layer), default: 0] += 1 }
            }
            if let subs = layer.sublayers { stack.append(contentsOf: subs) }
        }
        return out
    }

    /// The class of the nearest app view at or above `layer` (not a `UI` or `_` system class: a drawing's plain
    /// sublayers and views name the app view that holds them), else of the nearest view, else of the layer.
    private static func owner(of layer: CALayer) -> String {
        var nearest: String?
        var l: CALayer? = layer
        while let c = l {
            if let v = c.delegate as? UIView {
                let name = String(describing: type(of: v))
                if !name.hasPrefix("UI"), !name.hasPrefix("_") { return name }
                if nearest == nil { nearest = name }
            }
            l = c.superlayer
        }
        return nearest ?? String(describing: type(of: layer))
    }
}

/// The display link's target: counts the callback, then calls the owner's selector. The link retains this, and this
/// retains the owner's target, as `CADisplayLink(target:selector:)` would.
@MainActor
final class EnergyLinkTarget: NSObject {
    let owner: String
    private let target: NSObject
    private let selector: Selector
    weak var link: CADisplayLink?

    init(owner: String, target: NSObject, selector: Selector) {
        self.owner = owner
        self.target = target
        self.selector = selector
    }

    @objc func tick(_ link: CADisplayLink) {
        EnergyRegistry.ticked(owner)
        _ = target.perform(selector, with: link)
    }
}

// MARK: Field report (NIB_INK builds)

/// Once a minute, while the app is active and nothing has been touched or typed for 10 s: if anything kept the display
/// awake in the last minute (a display link ticking, an update link asking for continuous updates, ink frames, an
/// endless animation), one `energyIdle` event with the counts by owner. At most 30 events a process
/// (`EnergyReportGate`). Owner names and counts only.
@MainActor
enum EnergyFieldReport {
    private static var timer: Timer?
    private static var last: EnergyCounts?
    private static var gate = EnergyReportGate()
    private static var lastInput: CFTimeInterval?

    static func start() {
        #if NIB_INK
        guard FieldPerf.isOn, timer == nil else { return }
        EnergyRegistry.countWakes()
        let center = NotificationCenter.default
        center.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object as? UIWindow
            MainActor.assumeIsolated {
                guard let w = window, !(w.gestureRecognizers ?? []).contains(where: { $0 is EnergyInputWitness }) else { return }
                w.addGestureRecognizer(EnergyInputWitness())
            }
        }
        for name in [UITextView.textDidChangeNotification, UITextField.textDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { EnergyFieldReport.input() }
            }
        }
        let t = Timer(timeInterval: gate.interval, repeats: true) { _ in
            MainActor.assumeIsolated { EnergyFieldReport.sample() }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
        #endif
    }

    static func input() { lastInput = CACurrentMediaTime() }

    private static func sample() {
        guard UIApplication.shared.applicationState == .active else { last = nil; return }
        let now = CACurrentMediaTime()
        let quiet = lastInput.map { now - $0 >= gate.inputQuiet } ?? true
        let c = EnergyRegistry.counts(layers: quiet)
        defer { last = c }
        guard let prev = last else { return }
        let w = EnergyWindow(from: prev, to: c)
        switch gate.decide(w, now: now, lastInput: lastInput) {
        case .skip: return
        case .report: FieldPerf.emit("energyIdle", w.fields)
        case .lastReport:
            var f = w.fields
            f["capped"] = gate.cap
            FieldPerf.emit("energyIdle", f)
            timer?.invalidate()
            timer = nil
        }
    }
}

/// Notes the time of every touch and key press in a window (`EnergyFieldReport`) and never recognizes: it cannot
/// delay, cancel or win against any control, gesture or ink touch.
final class EnergyInputWitness: UIGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { EnergyFieldReport.input() }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { EnergyFieldReport.input() }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        EnergyFieldReport.input()
        if numberOfTouches <= touches.count { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if numberOfTouches <= touches.count { state = .failed }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        EnergyFieldReport.input()
        state = .failed
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

// MARK: Test probe (DEBUG, `-NibEnergyProbe`)

/// `-NibEnergyProbe` (DEBUG): an element `debug.energy` in a small window of its own, above every screen, whose value is
/// the counts at the moment a test reads it (`EnergyCounts.line`, layers walked). No timer: nothing runs between reads.
@MainActor
enum EnergyProbe {
    #if DEBUG
    static let isOn = ProcessInfo.processInfo.arguments.contains("-NibEnergyProbe")
    #else
    static let isOn = false
    #endif
    private static var window: UIWindow?

    static func install() {
        guard isOn else { return }
        EnergyRegistry.countWakes()
        NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated {
                guard EnergyProbe.window == nil, let scene else { return }
                let w = ProbeWindow(windowScene: scene)
                w.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
                w.windowLevel = .statusBar + 1
                let root = UIViewController()
                root.view = ProbeView(frame: w.bounds)
                w.rootViewController = root
                w.isHidden = false
                EnergyProbe.window = w
            }
        }
    }

    private final class ProbeWindow: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
        override var canBecomeKey: Bool { false }
    }

    private final class ProbeView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isAccessibilityElement = true
            accessibilityIdentifier = "debug.energy"
        }

        required init?(coder: NSCoder) { fatalError() }

        override var accessibilityValue: String? {
            get { EnergyRegistry.counts(layers: true).line }
            set {}
        }
    }
}
