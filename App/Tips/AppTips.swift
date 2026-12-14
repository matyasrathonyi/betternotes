import UIKit
import NibTips

/// The app's one `TipCenter` (onboarding rework L3) and the facts every screen shares: app active and background,
/// the keyboard, the pen, an external display. The front editor is the presenter
/// (`EditorViewController+Tips.swift`). Built on first use; nothing here runs at launch.
@MainActor enum AppTips {
    static let center: TipCenter = make()

    /// Tips that can still show this session (not done, not skipped for the onboarding path, under the limits,
    /// tips on). The ink hooks skip their work when none of theirs is in it. Rebuilt after every shown, dismissed
    /// or learned tip, when the app comes back and when an editor appears; the center still decides every show.
    private(set) static var wanted: Set<TipID> = []
    /// The Pencil seen in this app run, for tip 1: `.squeeze` once an Apple Pencil Pro was seen, else `.none`.
    private(set) static var pencil: PencilKind = .none {
        didSet { center.pencil = pencil } // the first writing pause offers the squeeze tip only after a Pencil Pro
    }
    private static var observers: [NSObjectProtocol] = []

    /// The launch arguments, with the text coaches' DEBUG switch folded in: `-NibCoaches on` (coach UI tests) shows
    /// tips with no session or day limit, from a clean ledger; `-NibCoaches off` and scenes (`-NibScene`) show
    /// none, unless `-NibTips` says otherwise. A forced tip (`-NibTip`) shows either way.
    static func launchOptions(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> TipLaunchOptions {
        var o = TipLaunchOptions(arguments: arguments)
        guard !arguments.contains("-NibTips") else { return o }
        #if DEBUG
        if let i = arguments.firstIndex(of: "-NibCoaches"), i + 1 < arguments.count {
            if arguments[i + 1] == "on" {
                o.explicitlyOn = true
                o.noLimits = true
                o.reset = true
            } else {
                o.off = true
            }
        }
        #endif
        if arguments.contains("-NibScene") { o.off = true }
        return o
    }

    /// The card's accessibility identifier: today's ids for the tips that moved into the system (UI tests find them
    /// by these), `tip.<id>` for the rest.
    static func cardID(_ id: TipID) -> String {
        switch id {
        case .textTool: "text.coach"
        case .pinCoach: "coach.pin"
        case .highlightCoach: "coach.highlight"
        case .tape: "editor.hint.tape"
        case .drawShape: "editor.hint.drawShape"
        case .boardTemplates: "whiteboard.templatesTip"
        default: "tip.\(id.rawValue)"
        }
    }

    private static func make() -> TipCenter {
        let c = TipCenter(options: launchOptions())
        c.onRecord = { record in
            #if NIB_INK
            InkFieldRecorder.event(record.name, record.fields)
            #endif
            refreshWanted()
        }
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    center.appDidBecomeActive()
                    refreshWanted()
                }
            },
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { center.appDidEnterBackground() }
            },
            nc.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { n in
                let frame = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
                // A hardware keyboard shows only its shortcut bar: not a keyboard over the page.
                MainActor.assumeIsolated { center.conditions.keyboardUp = frame.height > 120 }
            },
            nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { center.conditions.keyboardUp = false }
            },
            nc.addObserver(forName: PresentationCenter.didChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { presentationChanged() }
            },
        ]
        // Ask the center itself, so a center built late (first pen down) still knows a display that is up.
        Task { @MainActor in presentationChanged() }
        wanted = Self.computeWanted(c)
        return c
    }

    static func refreshWanted() { wanted = computeWanted(center) }

    private static func computeWanted(_ c: TipCenter) -> Set<TipID> {
        Set(TipID.allCases.filter { id in
            if case .never = c.verdict(for: id) { return false }
            return true
        })
    }

    /// True when any of `ids` can still show: the ink hooks return at once otherwise.
    static func wants(_ ids: [TipID]) -> Bool { ids.contains { wanted.contains($0) } }

    // MARK: Facts

    /// Pen (or finger) down on a page: a shown tip goes away and none shows while writing. Until an Apple Pencil Pro
    /// has been seen, a Pencil touch's roll is read once at touch down: only the Pro reports a roll (tip 1).
    static func penDown(_ touch: UITouch?) {
        if pencil == .none, let touch, touch.type == .pencil, touch.rollAngle != 0 { pencil = .squeeze }
        center.penDown()
    }
    static func penUp() { center.penUp() }

    /// The page scrolls or zooms (PageStackView, next to the work scheduler's own scrolling fact).
    static func setScrolling(_ on: Bool) {
        if center.conditions.scrolling != on { center.conditions.scrolling = on }
    }

    /// A squeeze arrived: an Apple Pencil Pro whose owner knows the squeeze (whatever Settings makes it do; with
    /// anything but the palette the tip's words would be wrong anyway).
    static func pencilSqueezed() {
        pencil = .squeeze
        center.used(.pencilSqueeze)
    }

    /// A Pencil double tap arrived: the person knows it. The double-tap tip itself never triggers (`pencil` is never
    /// `.doubleTap`): a Pencil 2 cannot be told from a first-generation or USB-C Pencil, and a wrong tip is worse than
    /// none. `-NibTip pencilDoubleTap` still shows it for screenshots.
    static func pencilDoubleTapped() {
        center.used(.pencilDoubleTap)
    }

    /// The notebook is on an external screen: no tips but the laser one, which shows now if an editor is open.
    private static func presentationChanged() {
        let presenting = PresentationCenter.shared.isPresenting
        guard presenting != center.conditions.externalPresentation else { return }
        center.conditions.externalPresentation = presenting
        if presenting, center.presenter != nil { center.request(.presentLaser) }
    }

    /// A one-moment tip from a hook that has no editor at hand: the front editor asks (it refreshes the overlay
    /// fact first).
    static func request(_ id: TipID) {
        guard wanted.contains(id) || center.forced == id else { return }
        if let editor = center.presenter as? EditorViewController {
            editor.tipRequest(id)
        } else {
            center.request(id)
        }
    }

    /// A screen that is not an editor (the whiteboard) presents `id` itself: it becomes the presenter for this
    /// request. The next editor to appear takes the role back.
    static func request(_ id: TipID, presenter: any TipPresenter) {
        guard wanted.contains(id) || center.forced == id else { return }
        center.presenter = presenter
        center.request(id)
    }

    /// The text coaches' tips are about typing: the keyboard does not hold them back (each keeps clear of it).
    static func requestWhileTyping(_ id: TipID) {
        guard wanted.contains(id) || center.forced == id else { return }
        let keyboard = center.conditions.keyboardUp
        guard keyboard, center.pending == nil else { return request(id) }
        center.conditions.keyboardUp = false
        request(id)
        center.conditions.keyboardUp = keyboard
    }

    /// The onboarding cover is on screen (tips wait).
    static func setOnboardingCover(_ up: Bool) { center.conditions.onboardingCover = up }
}
