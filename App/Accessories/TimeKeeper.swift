import UIKit
import SwiftUI
import AudioToolbox
import Observation
import NibEditing

/// The time keeper's state, shared by the pill and its panel. The clock is `TimeKeeperClock`
/// (NibEditing, host-tested); this adds the once-a-second tick, which runs only while the clock
/// runs, and the settings kept between sessions.
@Observable
final class TimeKeeperModel {
    private(set) var clock: TimeKeeperClock
    /// Ticks once a second while running so the views redraw; nothing runs while paused.
    private(set) var now: TimeInterval = Date.timeIntervalSinceReferenceDate
    var pauseWhenLeavingApp: Bool {
        didSet { UserDefaults.standard.set(pauseWhenLeavingApp, forKey: "timeKeeper.pauseWhenLeaving") }
    }
    var breakSound: Bool {
        didSet { UserDefaults.standard.set(breakSound, forKey: "timeKeeper.breakSound") }
    }
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored var onFinished: ((TimeKeeperClock.Phase) -> Void)?

    init() {
        let d = UserDefaults.standard
        var c = TimeKeeperClock(mode: TimeKeeperClock.Mode(rawValue: d.string(forKey: "timeKeeper.mode") ?? "") ?? .timer,
                                duration: d.object(forKey: "timeKeeper.duration") as? Double ?? 300,
                                breakDuration: d.object(forKey: "timeKeeper.break") as? Double ?? 0,
                                skipBreak: d.bool(forKey: "timeKeeper.skipBreak"))
        c.reset()
        clock = c
        pauseWhenLeavingApp = d.object(forKey: "timeKeeper.pauseWhenLeaving") as? Bool ?? true
        breakSound = d.object(forKey: "timeKeeper.breakSound") as? Bool ?? true
    }

    var display: TimeInterval { clock.display(at: now) }
    var isRunning: Bool { clock.isRunning }

    /// The tile's caption (`Timer`).
    var caption: String {
        switch clock.mode {
        case .timer: clock.phase == .rest ? "Break" : "Timer"
        case .stopwatch: "Stopwatch"
        }
    }

    func toggle() {
        now = Date.timeIntervalSinceReferenceDate
        clock.toggle(at: now)
        schedule()
    }

    func addMinute() { clock.addMinute() }

    func lap() { clock.lap(at: Date.timeIntervalSinceReferenceDate) }

    func reset() {
        clock.reset()
        schedule()
    }

    func setMode(_ m: TimeKeeperClock.Mode) {
        clock.setMode(m)
        UserDefaults.standard.set(m.rawValue, forKey: "timeKeeper.mode")
        schedule()
    }

    func setDuration(minutes: Int) {
        clock.duration = TimeInterval(max(1, minutes) * 60)
        UserDefaults.standard.set(clock.duration, forKey: "timeKeeper.duration")
    }

    func setBreak(minutes: Int) {
        clock.breakDuration = TimeInterval(max(0, minutes) * 60)
        UserDefaults.standard.set(clock.breakDuration, forKey: "timeKeeper.break")
    }

    func setSkipBreak(_ on: Bool) {
        clock.skipBreak = on
        UserDefaults.standard.set(on, forKey: "timeKeeper.skipBreak")
    }

    func pauseForBackground() {
        guard pauseWhenLeavingApp, clock.isRunning || clock.isParkedTimerRunning else { return }
        stop()
    }

    func stop() {
        let t = Date.timeIntervalSinceReferenceDate
        clock.pause(at: t)
        clock.pauseParkedTimer(at: t)
        schedule()
    }

    private func schedule() {
        ticker?.cancel()
        ticker = nil
        now = Date.timeIntervalSinceReferenceDate
        guard clock.isRunning || clock.isParkedTimerRunning else { return }
        // Once a second while running; ends when paused, or when the model (its editor) goes away.
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        now = Date.timeIntervalSinceReferenceDate
        // A timer left running behind the Stopwatch still rings.
        if let done = clock.finishParkedTimer(at: now) {
            onFinished?(done)
            return schedule()
        }
        guard clock.isFinished(at: now), let done = clock.finish(at: now) else { return }
        onFinished?(done)
        schedule()
    }
}

/// Time Keeper: the pill at the top right of the page area
/// (226 x 45 at x 976, y 122): green play, `+1 min`, a tile with `Timer` over `05:00`, close.
/// Tapping the tile opens the Timer and Stopwatch panel.
final class TimeKeeperController {
    /// A notebook editor or a whiteboard.
    private weak var editor: AccessoryHost?
    let model = TimeKeeperModel()
    private lazy var pill = TimeKeeperPill(model: model)
    private(set) var isShown = false
    private var background: NSObjectProtocol?
    /// The pill's top under the tool row; it moves down a row under the sub-bar
    /// when the two do not fit side by side (portrait, a narrow window), and while they share the
    /// row the sub-bar keeps 12 pt clear of the pill (above its centring, like the recording pill).
    private var pillTop: NSLayoutConstraint?
    private var subBarClear: NSLayoutConstraint?
    private weak var clearedBar: UIView?
    private(set) var isBelowSubBar = false
    /// How far the pill sits below its first-row place (0 in the first row); the recording pill
    /// stacks under it.
    var rowOffset: CGFloat { isBelowSubBar ? (pillTop?.constant ?? 8) - 8 : 0 }

    init(host: AccessoryHost?) {
        self.editor = host
        model.onFinished = { [weak self] phase in self?.finished(phase) }
    }

    func show() {
        guard let editor else { return }
        if pill.superview == nil {
            pill.translatesAutoresizingMaskIntoConstraints = false
            let root = editor.accessoryRootView
            root.addSubview(pill)
            let top = pill.topAnchor.constraint(equalTo: editor.accessoryTopBar.bottomAnchor, constant: 8)
            pillTop = top
            NSLayoutConstraint.activate([
                top,
                // 8 pt from the right (its edge at 1202.5 of 1210; it was 16 pt before).
                pill.trailingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.trailingAnchor, constant: -TimeKeeperPill.edgeInset),
            ])
            pill.onClose = { [weak self] in self?.hide() }
            pill.onTile = { [weak self] anchor in self?.showPanel(from: anchor) }
        }
        pill.overrideUserInterfaceStyle = editor.accessoryChromeStyle
        pill.isHidden = false
        isShown = true
        editor.accessoryRootView.setNeedsLayout()
        background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.pauseForBackground() }
        }
    }

    /// Called from the host's `viewDidLayoutSubviews` while the pill shows: first row beside the
    /// sub-bar when the sub-bar's full width fits between `leftLimit` and the pill, else the row under
    /// the sub-bar. `options` is the host's tool sub-bar (laid out with constraints, so it can move
    /// left for the pill); the object sub-bars are only measured. Returns true when the row changed.
    @discardableResult
    func placeBeside(options: ToolOptionsBar, leftLimit: CGFloat) -> Bool {
        guard isShown, let editor, pill.superview != nil else { return false }
        let root = editor.accessoryRootView
        let pillMinX = root.bounds.maxX - root.safeAreaInsets.right - TimeKeeperPill.edgeInset - pill.width
        // Only a bar docked under the tool row shares the pill's row.
        let bar = SubBarClearance.barUnderToolRow(near: root, rowBottom: editor.accessoryTopBar.frame.maxY)
        var below = false
        if let bar {
            let right = bar === options ? leftLimit + options.naturalWidth : bar.frame.maxX
            below = right + 12 > pillMinX
        }
        let rowTop = editor.accessoryTopBar.frame.maxY
        let constant = below ? (bar.map { $0.frame.maxY - rowTop } ?? 0) + 8 : 8
        let changed = below != isBelowSubBar
        isBelowSubBar = below
        if let pillTop, abs(pillTop.constant - constant) > 0.5 { pillTop.constant = constant }
        let clear = !below && bar === options
        if clear, clearedBar !== options {
            subBarClear?.isActive = false
            subBarClear = options.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -12)
                .withPriority(UILayoutPriority(760))
            clearedBar = options
        }
        if subBarClear?.isActive != clear { subBarClear?.isActive = clear }
        return changed
    }

    func hide() {
        subBarClear?.isActive = false
        isBelowSubBar = false
        isShown = false
        pill.isHidden = true
        model.stop()
        if let background { NotificationCenter.default.removeObserver(background) }
        background = nil
    }

    private func finished(_ phase: TimeKeeperClock.Phase) {
        if phase == .focus || model.breakSound { AudioServicesPlaySystemSound(1005) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        pill.flash()
    }

    private func showPanel(from anchor: UIView) {
        guard let editor else { return }
        let host = UIHostingController(rootView: TimeKeeperPanel(model: model))
        // The panel is as tall as its rows (it was a fixed 460 pt: Timer's last
        // rows were cut with no hint, Stopwatch's half empty); UIKit caps it to the room on screen.
        host.rootView.onContentHeight = { [weak host] h in
            guard let host, h > 0, abs(host.preferredContentSize.height - h) > 0.5 else { return }
            host.preferredContentSize = CGSize(width: 340, height: h)
        }
        host.modalPresentationStyle = .popover
        host.preferredContentSize = CGSize(width: 340, height: model.clock.mode == .timer ? 560 : 330)
        // An opaque card like Nib's other panels; over a white page the system glass turned
        // light under the panel's white labels ("My Modes" and Reset nearly vanished).
        host.view.backgroundColor = NibPalette.sheet
        host.popoverPresentationController?.backgroundColor = NibPalette.sheet
        host.overrideUserInterfaceStyle = editor.accessoryChromeStyle
        host.popoverPresentationController?.sourceView = anchor
        host.popoverPresentationController?.sourceRect = anchor.bounds
        host.popoverPresentationController?.permittedArrowDirections = .up
        // One of Nib's popovers, so it opens and closes on `PopoverMotion`, not UIKit's 0.53 s.
        host.popoverPresentationController?.delegate = PopoverInstantDismiss.instant
        host.view.accessibilityIdentifier = "timeKeeper.panel"
        editor.accessoryPresent(host)
    }
}

/// The pill itself (fill #2A2D2E, 1 pt border, play tile #214538
/// with the #01AC66 triangle, blue `+1 min`, value tile #3B3D40, grey close).
final class TimeKeeperPill: UIView {
    var onClose: (() -> Void)?
    var onTile: ((UIView) -> Void)?
    private let model: TimeKeeperModel
    private let play = UIButton(type: .system)
    private let plus = UIButton(type: .system)
    private let tile = UIControl()
    private let caption = UILabel()
    private let value = UILabel()
    private let close = UIButton(type: .system)
    /// The Stopwatch has no `+1 min`, so the pill closes the gap (its tile stays
    /// where it was, since the pill keeps its trailing edge).
    private var widthConstraint: NSLayoutConstraint!
    private var tileLeading: NSLayoutConstraint!
    static let radius: CGFloat = 16
    /// Inner radius = outer radius minus the 4.5 pt inset.
    static let tileRadius: CGFloat = radius - 4.5
    /// The pill's distance from the screen's right edge.
    static let edgeInset: CGFloat = 8
    static let timerWidth: CGFloat = 226
    static let stopwatchWidth: CGFloat = 226 - 64.5

    static let fill = EditorPalette.dynamic(UIColor(red: 42 / 255, green: 45 / 255, blue: 46 / 255, alpha: 1),
                                            light: UIColor(white: 0.97, alpha: 1))
    static let border = EditorPalette.dynamic(UIColor(red: 81 / 255, green: 83 / 255, blue: 86 / 255, alpha: 1),
                                              light: UIColor(white: 0, alpha: 0.12))
    static let tileFill = EditorPalette.dynamic(UIColor(red: 59 / 255, green: 61 / 255, blue: 64 / 255, alpha: 1),
                                                light: UIColor(white: 0.89, alpha: 1))
    static let playFill = EditorPalette.dynamic(UIColor(red: 33 / 255, green: 69 / 255, blue: 56 / 255, alpha: 1),
                                                light: UIColor(red: 0.84, green: 0.95, blue: 0.89, alpha: 1))
    /// The play glyph is #007A47 in light (4.56:1 on the mint tile; #01AC66 was 2.49:1);
    /// dark keeps #01AC66 (3.60:1 on its tile).
    static let green = EditorPalette.dynamic(UIColor(red: 1 / 255, green: 172 / 255, blue: 102 / 255, alpha: 1),
                                             light: UIColor(red: 0, green: 0x7A / 255, blue: 0x47 / 255, alpha: 1))
    /// The tile's caption: light #5E5E63 (5.02:1 on #E3E3E3; secondary label was 3.11:1), dark #B4B4B9 (5.28:1 on
    /// #3B3D40; was 4.45:1).
    static let captionColor = EditorPalette.dynamic(UIColor(red: 0xB4 / 255, green: 0xB4 / 255, blue: 0xB9 / 255, alpha: 1),
                                                    light: UIColor(red: 0x5E / 255, green: 0x5E / 255, blue: 0x63 / 255, alpha: 1))
    /// The close X: light #767676 (4.24:1 on the pill; #9B9B9B was 2.59:1), dark unchanged (4.99:1).
    static let closeColor = EditorPalette.dynamic(UIColor(white: 155 / 255, alpha: 1), light: UIColor(white: 0x76 / 255, alpha: 1))
    /// `+1 min` in label colour, not system blue. accentText measured 4.43:1 on the light pill
    /// (under 4.5), and the accent is kept for the primary action, selection and switches.
    static let blue = UIColor.label

    init(model: TimeKeeperModel) {
        self.model = model
        super.init(frame: .zero)
        accessibilityIdentifier = "timeKeeper"
        backgroundColor = Self.fill
        // The pill is a 45 pt rounded rectangle with about
        // 16 pt corners, and its play and value tiles (36 pt, 4.5 pt in) are concentric with it. Nib's
        // capsule (22.5) against 10 pt tiles left the play tile's corners off the pill's.
        layer.cornerRadius = Self.radius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = Self.border.cgColor

        var pc = UIButton.Configuration.plain()
        pc.background.backgroundColor = Self.playFill
        pc.background.cornerRadius = Self.tileRadius
        pc.cornerStyle = .fixed
        pc.baseForegroundColor = Self.green
        pc.contentInsets = .zero
        play.configuration = pc
        play.accessibilityIdentifier = "timeKeeper.play"
        play.addAction(UIAction { [weak self] _ in self?.model.toggle() }, for: .primaryActionTriggered)

        var plusConfig = UIButton.Configuration.plain()
        var title = AttributedString("+1 min")
        title.font = .systemFont(ofSize: 17)
        plusConfig.attributedTitle = title
        plusConfig.baseForegroundColor = Self.blue
        plusConfig.contentInsets = .zero
        plus.configuration = plusConfig
        plus.accessibilityIdentifier = "timeKeeper.addMinute"
        plus.addAction(UIAction { [weak self] _ in self?.model.addMinute() }, for: .primaryActionTriggered)

        tile.backgroundColor = Self.tileFill
        tile.layer.cornerRadius = Self.tileRadius
        tile.layer.cornerCurve = .continuous
        tile.accessibilityIdentifier = "timeKeeper.tile"
        tile.isAccessibilityElement = true
        tile.accessibilityTraits = .button
        // A plain UIControl sends no primary action on a tap: touch up inside.
        tile.addAction(UIAction { [weak self] _ in if let self { onTile?(tile) } }, for: .touchUpInside)
        caption.font = .systemFont(ofSize: 9)
        caption.textColor = Self.captionColor
        caption.textAlignment = .center
        value.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        value.textColor = .label
        value.textAlignment = .center
        for l in [caption, value] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.isUserInteractionEnabled = false
            tile.addSubview(l)
        }

        var cc = UIButton.Configuration.plain()
        // R9: the X is 13 x 13 pt (16 pt drew 15.5).
        cc.image = NibIcon.image("xmark", configuration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .regular))
        cc.baseForegroundColor = Self.closeColor
        cc.contentInsets = .zero
        close.configuration = cc
        close.accessibilityIdentifier = "timeKeeper.close"
        close.accessibilityLabel = "Close Time Keeper"
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .primaryActionTriggered)

        for v in [play, plus, tile, close] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        widthConstraint = widthAnchor.constraint(equalToConstant: Self.timerWidth)
        tileLeading = tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 120.5)
        NSLayoutConstraint.activate([
            widthConstraint, tileLeading,
            heightAnchor.constraint(equalToConstant: 45),
            play.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4.5),
            play.centerYAnchor.constraint(equalTo: centerYAnchor),
            play.widthAnchor.constraint(equalToConstant: 36), play.heightAnchor.constraint(equalToConstant: 36),
            plus.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 56),
            plus.centerYAnchor.constraint(equalTo: centerYAnchor),
            plus.widthAnchor.constraint(equalToConstant: 52), plus.heightAnchor.constraint(equalToConstant: 36),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: 58), tile.heightAnchor.constraint(equalToConstant: 36),
            caption.topAnchor.constraint(equalTo: tile.topAnchor, constant: 3),
            caption.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            value.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 0),
            value.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 36), close.heightAnchor.constraint(equalToConstant: 37),
        ])
        render()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (pill: TimeKeeperPill, _) in
            pill.layer.borderColor = Self.border.resolvedColor(with: pill.traitCollection).cgColor
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }


    /// Redraws whenever the model's clock or tick changes (Observation), nothing in between.
    private func render() {
        withObservationTracking {
            let running = model.isRunning
            let symbol = running ? "pause.fill" : "play.fill"
            play.configuration?.image = NibIcon.image(symbol,
                                                // R9: the triangle is 15.5 x 19 pt (17 pt drew 11.5 x 13).
                                                configuration: UIImage.SymbolConfiguration(pointSize: 24, weight: .regular))
            play.accessibilityLabel = running ? "Pause" : "Start"
            caption.text = model.caption
            value.text = TimeKeeperClock.format(model.display)
            applyMode(stopwatch: model.clock.mode == .stopwatch)
            tile.accessibilityLabel = "\(model.caption) \(value.text ?? "")"
        } onChange: { [weak self] in
            Task { @MainActor in self?.render() }
        }
    }

    var width: CGFloat { widthConstraint.constant }

    private func applyMode(stopwatch: Bool) {
        let width = stopwatch ? Self.stopwatchWidth : Self.timerWidth
        guard widthConstraint.constant != width else { return }
        widthConstraint.constant = width
        tileLeading.constant = stopwatch ? 56 : 120.5
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else {
            plus.isHidden = stopwatch
            plus.alpha = 1
            return
        }
        if !stopwatch {
            plus.alpha = 0
            plus.isHidden = false
        }
        NibMotion.animate(NibMotion.panel) {
            self.plus.alpha = stopwatch ? 0 : 1
            self.superview?.layoutIfNeeded()
        } completion: { _ in
            if self.widthConstraint.constant == Self.stopwatchWidth { self.plus.isHidden = true }
            self.plus.alpha = 1
        }
    }

    func flash() {
        UIView.animateKeyframes(withDuration: 1.2, delay: 0) {
            for i in 0..<3 {
                UIView.addKeyframe(withRelativeStartTime: Double(i) / 3, relativeDuration: 1 / 6) { self.tile.backgroundColor = .systemRed }
                UIView.addKeyframe(withRelativeStartTime: Double(i) / 3 + 1 / 6, relativeDuration: 1 / 6) { self.tile.backgroundColor = Self.tileFill }
            }
        }
    }
}

/// The panel behind the tile: Timer with My Modes (Duration, Break Time, Break Sound,
/// Skip Break) and Pause When Leaving App; Stopwatch with laps. The layout is a native grouped
/// list.
struct TimeKeeperPanel: View {
    @Bindable var model: TimeKeeperModel
    /// The rows' full height with the title bar, whenever it changes (the popover's height).
    var onContentHeight: (CGFloat) -> Void = { _ in }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Mode", selection: Binding(get: { model.clock.mode }, set: { model.setMode($0) })) {
                        Text("Timer").tag(TimeKeeperClock.Mode.timer)
                        Text("Stopwatch").tag(TimeKeeperClock.Mode.stopwatch)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("timeKeeper.mode")
                }
                Section {
                    HStack {
                        Text(TimeKeeperClock.format(model.display))
                            .font(.system(size: 44, weight: .light).monospacedDigit())
                            .accessibilityIdentifier("timeKeeper.panelTime")
                        Spacer()
                        Button(model.isRunning ? "Pause" : "Start") { model.toggle() }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(uiColor: TimeKeeperPill.green))
                    }
                }
                .listRowBackground(Color.nibSheetRow)
                if model.clock.mode == .timer {
                    Section("My Modes") {
                        Stepper(value: Binding(get: { Int(model.clock.duration / 60) }, set: { model.setDuration(minutes: $0) }),
                                in: 1...180) {
                            LabeledContent("Duration", value: "\(Int(model.clock.duration / 60)) min")
                        }
                        Stepper(value: Binding(get: { Int(model.clock.breakDuration / 60) }, set: { model.setBreak(minutes: $0) }),
                                in: 0...60) {
                            LabeledContent("Break Time", value: model.clock.breakDuration == 0 ? "Off" : "\(Int(model.clock.breakDuration / 60)) min")
                        }
                        Toggle("Break Sound", isOn: $model.breakSound)
                        Toggle("Skip Break", isOn: Binding(get: { model.clock.skipBreak }, set: { model.setSkipBreak($0) }))
                    }
                    .listRowBackground(Color.nibSheetRow)
                    Section {
                        Toggle("Pause When Leaving App", isOn: $model.pauseWhenLeavingApp)
                        Button("Reset", role: .destructive) { model.reset() }
                    }
                    .listRowBackground(Color.nibSheetRow)
                } else {
                    Section {
                        HStack {
                            Button("Lap") { model.lap() }.disabled(!model.isRunning)
                            Spacer()
                            Button("Reset", role: .destructive) { model.reset() }
                        }
                        .buttonStyle(.borderless)
                    }
                    .listRowBackground(Color.nibSheetRow)
                    if !model.clock.laps.isEmpty {
                        Section("Laps") {
                            ForEach(Array(model.clock.laps.enumerated().reversed()), id: \.offset) { i, lap in
                                LabeledContent("Lap \(i + 1)", value: TimeKeeperClock.formatLap(lap))
                                    .monospacedDigit()
                            }
                        }
                        .listRowBackground(Color.nibSheetRow)
                    }
                }
            }
            .listSectionSpacing(.compact)
            .nibPanelList()
            .onScrollGeometryChange(for: CGFloat.self) { g in
                g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom
            } action: { _, h in
                onContentHeight(h.rounded(.up))
            }
            // Rows scrolled under the title no longer show through it.
            .scrollEdgeEffectStyle(.hard, for: .top)
            .navigationTitle("Time Keeper")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
