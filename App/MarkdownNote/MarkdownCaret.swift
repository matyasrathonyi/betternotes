import UIKit

/// The Mac's caret in a Markdown note: one Mac point wide, as tall as the text's glyph box (ascender to
/// descender of the font at the caret, not the line with its spacing), and blinking hard (no fade) 0.5 s on, 0.5 s
/// off, solid again for 0.5 s after every move or key. Betternotes' accent colour stays. iPad and iPhone keep UIKit's
/// caret; `-NibSystemCaret YES` brings it back on the Mac.
@MainActor
enum MarkdownCaret {
    static let isOn = InputStyleMode.isPointerFirst && !UserDefaults.standard.bool(forKey: "NibSystemCaret")
    /// Half of one blink: on, then off.
    static let phase: TimeInterval = 0.5
    /// One Mac point in the app's points (the Mac shows the app at 77 %).
    static let width: CGFloat = 1 / 0.77

    /// `rect`, UIKit's caret for the line, cut to the glyph box of `font` at the line's bottom (the line's extra
    /// spacing is above the text) and one Mac point wide.
    static func rect(_ rect: CGRect, font: UIFont) -> CGRect {
        let h = min(rect.height, font.lineHeight)
        return CGRect(x: rect.minX, y: rect.maxY - h, width: width, height: h)
    }
}

/// The caret view `UITextSelectionDisplayInteraction` places at the caret rectangle (`MarkdownCaret`).
final class MarkdownCaretView: UIView, UITextCursorView {
    private var timer: Timer?
    /// The caret itself: UIKit rounds this view's frame to whole points and sets its alpha when it lets it blink
    /// again, so the bar is a layer of its own, one Mac point wide at the view's left edge, and it is what blinks.
    private let bar = CALayer()

    /// UIKit's own say: it stops the blink for a while after keys and moves, longer than one on phase. Kept, not
    /// followed: every move restarts the blink here (solid for one on phase, then blinking).
    var isBlinking = false

    override var frame: CGRect {
        didSet { if moved(frame.origin, oldValue.origin) { restart() } }
    }

    override var center: CGPoint {
        didSet { if moved(center, oldValue) { restart() } }
    }

    /// UIKit places the caret again a moment after a move, a fraction of a point off: not a move.
    private func moved(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) > 0.5 || abs(a.y - b.y) > 0.5 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(bar)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.frame = CGRect(x: 0, y: 0, width: MarkdownCaret.width, height: bounds.height)
        CATransaction.commit()
    }

    private func show(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.opacity = on ? 1 : 0
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        bar.backgroundColor = tintColor.cgColor
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        bar.backgroundColor = tintColor.cgColor
        if window == nil {
            stop()
            endRest()
        } else {
            restart()
        }
    }

    /// UIKit calls this when it lets the caret blink again, half a second or more after a move: not followed, or the
    /// caret would stay solid twice as long as one on phase. Moves restart the blink (`frame`, `center`). A resting
    /// caret (`rest`) starts again from here.
    func resetBlinkAnimation() { wake() }

    override var isHidden: Bool {
        didSet { if !isHidden { wake() } }
    }

    // MARK: Rest (battery, AUDIT 3.3)

    /// The blink stops while nobody can see the caret: it or a view above it hidden, a view above it transparent, its
    /// window gone, in the background (minimised, app hidden) or covered (`MacWindowVisibility`). It rests solid, so it
    /// comes back as after a move. `-NibCaretAlwaysBlinks YES`: the old way, blinking whatever shows.
    private var resting = false
    private var watchers: [NSObjectProtocol] = []
    private static let alwaysBlinks = UserDefaults.standard.bool(forKey: "NibCaretAlwaysBlinks")

    private var canBeSeen: Bool {
        guard let window, !window.isHidden, window.windowScene?.activationState != .background else { return false }
        // The caret view's own alpha is UIKit's (it sets it when it lets the caret blink again); the views above count.
        if isHidden { return false }
        var v = superview
        while let c = v {
            if c.isHidden || c.alpha < 0.01 { return false }
            v = c.superview
        }
        return MacWindowVisibility.anyWindowVisible
    }

    private func rest() {
        stop()
        show(true)
        resting = true
        guard watchers.isEmpty else { return }
        let center = NotificationCenter.default
        var names: [Notification.Name] = [UIScene.willEnterForegroundNotification, UIScene.didActivateNotification,
                                          UITextView.textDidBeginEditingNotification]
        names += MacWindowVisibility.changeNotifications
        for name in names {
            watchers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wake() }
            })
        }
    }

    /// A resting caret blinks again (it rests once more on the next phase if it still cannot be seen).
    private func wake() {
        guard resting else { return }
        restart()
    }

    private func endRest() {
        resting = false
        for w in watchers { NotificationCenter.default.removeObserver(w) }
        watchers.removeAll()
    }

    /// Solid now; the blink starts over from here.
    private func restart() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "NibCaretLog") { NSLog("[NibCaret] restart \(frame)") }
        #endif
        stop()
        endRest()
        show(true)
        guard window != nil else { return }
        let t = Timer(timeInterval: MarkdownCaret.phase, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                EnergyRegistry.fired("mdCaret")
                guard let self else { return }
                if !Self.alwaysBlinks, !self.canBeSeen { return self.rest() }
                // Hard steps, no fade.
                self.show(self.bar.opacity < 0.5)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// Whether any of the app's Mac windows shows on screen (`NSWindow.occlusionState`), for work that only matters
/// while something can be seen. Not per window: with one window covered and another visible, this says visible.
/// Always true where there is no AppKit (iPad, iPhone).
@MainActor
enum MacWindowVisibility {
    /// Posted when a window is covered or uncovered, minimised or brought back, the app hidden or shown.
    static let changeNotifications: [Notification.Name] = {
        #if targetEnvironment(macCatalyst)
        return ["NSWindowDidChangeOcclusionStateNotification", "NSApplicationDidChangeOcclusionStateNotification",
                "NSApplicationDidUnhideNotification", "NSWindowDidDeminiaturizeNotification"].map { Notification.Name($0) }
        #else
        return []
        #endif
    }()

    static var anyWindowVisible: Bool {
        #if targetEnvironment(macCatalyst)
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return true }
        // NSWindowOcclusionStateVisible = 1 << 1.
        return windows.contains { (($0.value(forKey: "occlusionState") as? Int) ?? 2) & 2 != 0 }
        #else
        return true
        #endif
    }
}

extension MarkdownTextView {
    /// The caret view of the text view's selection display, once it is in a window (`MarkdownCaret`).
    func installMarkdownCaret() {
        guard MarkdownCaret.isOn else { return }
        for case let display as UITextSelectionDisplayInteraction in interactions where !(display.cursorView is MarkdownCaretView) {
            display.cursorView = MarkdownCaretView()
        }
    }

    /// The font the caret at `offset` stands in: the character before it on its line, else the one after it, else
    /// what typing there would use. Hidden syntax (0.01 pt) does not count.
    func caretFont(at offset: Int) -> UIFont? {
        let s = textStorage, ns = s.string as NSString
        func visible(_ i: Int) -> UIFont? {
            guard i >= 0, i < s.length else { return nil }
            let ch = ns.character(at: i)
            guard ch != 10, ch != 13 else { return nil }
            guard let f = s.attribute(.font, at: i, effectiveRange: nil) as? UIFont, f.pointSize > 1 else { return nil }
            return f
        }
        return visible(offset - 1) ?? visible(offset) ?? (typingAttributes[.font] as? UIFont)
    }
}
