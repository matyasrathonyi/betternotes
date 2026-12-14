import NibEditing
import ObjectiveC
import SwiftUI
import UIKit

/// Pointer first (the Mac): Tab and Shift-Tab move a focus ring through the window's controls in reading order (the
/// sidebar first, then the rest top to bottom, left to right), Space and Return press the control under the ring,
/// Escape or a click puts it away. macOS lets Tab reach buttons only with the system's Keyboard Navigation setting,
/// and SwiftUI and UIKit buttons follow it; this ring works the same with the setting on or off, as the app's own
/// menus and panels do. The iPad and the iPhone never install it.
///
/// Stops: buttons made by `ChromeButton.make` (the editors' bars), the app's menu buttons (`PointerMenuMarker`), and
/// views marked with `macTabStop` (UIKit) or `.macTabStop(...)` (SwiftUI). A stop with `enter` takes the keyboard
/// itself (the library's grid): the ring is not drawn there and the view's own keys apply until the next Tab.
///
/// Keys: each window's root view controller carries Tab and Shift-Tab. While the ring shows, its key holder is the
/// first responder and passes every other key on to the responder that had the keyboard (its `next`), so menu bar
/// shortcuts keep working. In an editable text view Tab still types a tab (`MacTabRing.next` inserts it); Control-F5
/// (macOS's Move focus to the window toolbar) reaches the bar from there.
@MainActor
final class MacTabStop {
    /// The sidebar's stops come before the rest of the window.
    enum Region: Int { case sidebar = 0, main = 1 }

    var region: Region
    /// Space or Return. Nil: a control's primary action (a button with a menu opens it).
    var activate: (() -> Void)?
    /// The stop takes the keyboard itself when the ring lands on it (the ring is not drawn).
    var enter: (() -> Void)?
    enum Arrow { case up, down, left, right }
    /// The arrow keys while the ring is on this stop (the library sidebar's rows, a segmented control's choices).
    var arrows: ((Arrow) -> Void)?
    /// The ring's rectangle in the stop view's coordinates when it is not the whole view (the selected sidebar row).
    var rect: (() -> CGRect?)?
    var cornerRadius: CGFloat?
    /// The ring goes round the list row the stop is in (a Settings row), not the stop's own frame.
    var wholeRow = false
    /// For a stop with `enter`: true while it has the keyboard (a click gave it the keys), so Tab goes on from it.
    var holdsKeyboard: (() -> Bool)?

    init(region: Region = .main, cornerRadius: CGFloat? = nil, wholeRow: Bool = false, activate: (() -> Void)? = nil,
         enter: (() -> Void)? = nil, arrows: ((Arrow) -> Void)? = nil, rect: (() -> CGRect?)? = nil,
         holdsKeyboard: (() -> Bool)? = nil) {
        self.holdsKeyboard = holdsKeyboard
        self.region = region
        self.cornerRadius = cornerRadius
        self.wholeRow = wholeRow
        self.activate = activate
        self.enter = enter
        self.arrows = arrows
        self.rect = rect
    }
}

private nonisolated(unsafe) var macTabStopKey: UInt8 = 0
private nonisolated(unsafe) var macTabInstalledKey: UInt8 = 0

extension UIView {
    /// This view is a stop of the Mac's Tab ring (`MacTabRing`).
    var macTabStop: MacTabStop? {
        get { objc_getAssociatedObject(self, &macTabStopKey) as? MacTabStop }
        set { objc_setAssociatedObject(self, &macTabStopKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

@MainActor
enum MacTabRing {
    static var isOn: Bool { InputStyleMode.isPointerFirst }

    /// One ring per window.
    private static let rings = NSMapTable<UIWindow, RingHolder>.weakToStrongObjects()

    // MARK: Install

    /// Puts Tab and Shift-Tab on every window's root view controller as windows become key.
    static func install() {
        guard isOn else { return }
        NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? UIWindow else { return }
            MainActor.assumeIsolated { attach(to: window) }
        }
    }

    static func attach(to window: UIWindow) {
        guard isOn, let root = window.rootViewController,
              objc_getAssociatedObject(root, &macTabInstalledKey) == nil else { return }
        objc_setAssociatedObject(root, &macTabInstalledKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        for shift in [false, true] {
            let c = UIKeyCommand(input: "\t", modifierFlags: shift ? .shift : [],
                                 action: shift ? #selector(UIWindow.nibTabPrevious(_:)) : #selector(UIWindow.nibTabNext(_:)))
            c.wantsPriorityOverSystemBehavior = true
            root.addKeyCommand(c)
        }
        // macOS's Control-F5 (Move focus to the window toolbar): the first stop after the sidebar, from anywhere,
        // a text view included.
        let bar = UIKeyCommand(input: UIKeyCommand.f5, modifierFlags: .control, action: #selector(UIWindow.nibTabToolbar(_:)))
        bar.wantsPriorityOverSystemBehavior = true
        root.addKeyCommand(bar)
    }

    /// Control-F5: the ring on the window's first stop outside the sidebar.
    static func moveToBar(in window: UIWindow) {
        let stops = self.stops(in: window)
        guard let first = stops.first(where: { $0.macTabStop?.region != .sidebar }) ?? stops.first else { return }
        land(on: first, holder: ring(for: window), window: window)
    }

    // MARK: Moving

    /// Tab (`forward`) or Shift-Tab in `window`, from the stop the ring was last on.
    static func move(forward: Bool, in window: UIWindow) {
        let holder = ring(for: window)
        var stops = self.stops(in: window)
        guard !stops.isEmpty else { return }
        var at = holder.current.flatMap { cur in stops.firstIndex { $0 === cur } }
        // The ring put away: Tab goes on from the stop that has the keyboard now (a click in the library's sidebar or
        // grid gave it the keys), not from where the ring was last.
        if !holder.keys.isFirstResponder, let owner = stops.firstIndex(where: { $0.macTabStop?.holdsKeyboard?() == true }) {
            at = owner
        }
        guard var next = MacTabOrder.step(count: stops.count, from: at, forward: forward) else { return }
        // Leaving a list that scrolls on (a lazy list has no rows past its edge yet): a page further first.
        if let at, case let cur = stops[at], let scroll = scrollView(around: cur), scrollView(around: stops[next]) !== scroll,
           page(scroll, forward: forward) {
            stops = self.stops(in: window)
            if let again = stops.firstIndex(where: { $0 === cur }),
               let step = MacTabOrder.step(count: stops.count, from: again, forward: forward) {
                next = step
            } else {
                next = min(at, stops.count - 1)
            }
        }
        land(on: stops[next], holder: holder, window: window)
    }

    private static func land(on view: UIView, holder: RingHolder, window: UIWindow) {
        holder.current = view
        scrollIntoView(view)
        if let enter = view.macTabStop?.enter {
            holder.putAway(restoring: false)
            enter()
        } else {
            holder.show(on: view, in: window)
        }
    }

    /// The list row (collection view cell) `view` is in.
    fileprivate static func row(of view: UIView) -> UICollectionViewCell? {
        var cur = view.superview
        while let c = cur {
            if let cell = c as? UICollectionViewCell { return cell }
            cur = c.superview
        }
        return nil
    }

    /// The nearest vertical scroll view around `view`.
    private static func scrollView(around view: UIView) -> UIScrollView? {
        var cur = view.superview
        while let c = cur {
            if let s = c as? UIScrollView, s.isScrollEnabled, s.contentSize.height > s.bounds.height + 1 { return s }
            cur = c.superview
        }
        return nil
    }

    /// Scrolls `scroll` a page down (or up); false when it is already at that end.
    private static func page(_ scroll: UIScrollView, forward: Bool) -> Bool {
        let top = -scroll.adjustedContentInset.top
        let bottom = max(top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        let y = scroll.contentOffset.y
        let target = forward ? min(bottom, y + scroll.bounds.height * 0.8) : max(top, y - scroll.bounds.height * 0.8)
        guard abs(target - y) > 1 else { return false }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
        scroll.layoutIfNeeded()
        return true
    }

    /// Scrolls every scroll view around `view` so it shows, with a margin for the ring.
    private static func scrollIntoView(_ view: UIView) {
        let target: UIView = view.macTabStop?.wholeRow == true ? row(of: view) ?? view : view
        var cur = target.superview
        while let c = cur {
            if let scroll = c as? UIScrollView, scroll.isScrollEnabled {
                let r = target.convert(target.bounds, to: scroll).insetBy(dx: -12, dy: -12)
                scroll.scrollRectToVisible(r, animated: false)
            }
            cur = c.superview
        }
    }

    /// Space or Return on the ring's stop.
    fileprivate static func activate(_ view: UIView) {
        if let run = view.macTabStop?.activate { run(); return }
        if let marker = view as? PointerMenuMarker { marker.presentPrimary(); return }
        guard let control = view as? UIControl else { selectRow(containing: view); return }
        guard control.isEnabled else { return }
        if let button = control as? UIButton, button.showsMenuAsPrimaryAction, let menu = button.menu, PointerMenu.isOn {
            PointerMenu.present(PointerMenuItem.items(from: menu), from: button)
            return
        }
        // One of the two, so a control listening to both runs once.
        control.sendActions(for: control.allControlEvents.contains(.primaryActionTriggered) ? .primaryActionTriggered : .touchUpInside)
    }

    /// A stop with no action of its own inside a list row (a SwiftUI `NavigationLink` row): the row is chosen as a
    /// click on it chooses it.
    private static func selectRow(containing view: UIView) {
        var cur: UIView? = view
        var cell: UICollectionViewCell?
        while let c = cur {
            if cell == nil, let found = c as? UICollectionViewCell { cell = found }
            if let list = c as? UICollectionView, let cell, let path = list.indexPath(for: cell) {
                guard list.delegate?.collectionView?(list, shouldSelectItemAt: path) ?? true else { return }
                list.selectItem(at: path, animated: false, scrollPosition: [])
                list.delegate?.collectionView?(list, didSelectItemAt: path)
                return
            }
            cur = c.superview
        }
    }

    /// The ring of `window`, made on first use.
    private static func ring(for window: UIWindow) -> RingHolder {
        if let r = rings.object(forKey: window) { return r }
        let r = RingHolder(window: window)
        rings.setObject(r, forKey: window)
        return r
    }

    /// True while the ring shows in `window` and holds its keyboard.
    static func holdsKeyboard(in window: UIWindow) -> Bool { rings.object(forKey: window)?.keys.isFirstResponder == true }

    // MARK: Leaving the text (Escape, then Tab)

    /// Escape in an editor's text view, for the editor's `keyCommands` (after its own): the text gives up the keyboard
    /// and its caret shows inactive; then Tab and Shift-Tab move the ring through the bar, and Return (or a click in
    /// the text) types on at the same caret. Nothing when something else takes Escape: a command of the editor's own
    /// or one nearer the text (a completion list, the slash menu), a menu, panel or sheet in front (they hold the
    /// keyboard or sit above the editor), the find bar, or text being composed.
    static func leaveTextKeys(after own: [UIKeyCommand], in controller: UIViewController) -> [UIKeyCommand] {
        guard isOn, !own.contains(where: { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty }),
              leavableText(in: controller) != nil else { return [] }
        let c = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(UIWindow.nibLeaveText(_:)))
        c.wantsPriorityOverSystemBehavior = true
        return [c]
    }

    private static func leavableText(in controller: UIViewController) -> UITextView? {
        guard let text = FirstResponder.find() as? UITextView, text.isEditable, text.markedTextRange == nil,
              !(text is BandTextView), let window = text.window, let view = controller.viewIfLoaded,
              text.isDescendant(of: view) else { return nil }
        var top = window.rootViewController
        while let p = top?.presentedViewController, !p.isBeingDismissed { top = p }
        guard let front = top?.viewIfLoaded, text.isDescendant(of: front) else { return nil }
        var cur: UIView? = text
        while let c = cur {
            if c.interactions.contains(where: { ($0 as? UIFindInteraction)?.isFindNavigatorVisible == true }) { return nil }
            cur = c.superview
        }
        return text
    }

    /// Escape seen by a text view that handles the key itself (a notebook's text box, `NibTextView`) before key
    /// commands: leaves the text as `leaveTextKeys` does, under the same conditions, with the editor that offers a
    /// second Escape (`MacTextEscapeAgain`). True when it did.
    static func leaveTextOnEscape(_ text: UITextView) -> Bool {
        guard isOn, let window = text.window else { return false }
        var r: UIResponder? = text
        while let cur = r, !(cur is MacTextEscapeAgain && cur is UIViewController) { r = cur.next }
        guard let controller = r as? UIViewController, leavableText(in: controller) === text else { return false }
        ring(for: window).park(text)
        return true
    }

    /// The Escape of `leaveTextKeys`.
    static func leaveText(in window: UIWindow) {
        guard let text = FirstResponder.find() as? UITextView, text.window === window else { return }
        ring(for: window).park(text)
    }

    #if DEBUG
    /// `MacProbe`'s `tabring`: the ring's stop, its frame and whether the ring holds the keyboard, and the stops in
    /// order.
    static func debugState(in window: UIWindow) -> String {
        func name(_ v: UIView) -> String {
            let f = v.convert(v.bounds, to: window)
            let id = v.accessibilityIdentifier ?? (v as? PointerMenuMarker)?.identifier ?? String(describing: type(of: v))
            return "\(id)@\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
        }
        let holder = rings.object(forKey: window)
        let cur = holder?.current.map(name) ?? "none"
        let shown = holder.map { !$0.ring.isHidden } ?? false
        return "tabring current \(cur) shown \(shown) holds \(holdsKeyboard(in: window)) stops " +
            stops(in: window).map(name).joined(separator: " | ")
    }

    /// `MacProbe`'s `tabmarkers`: every view marked as a stop in `window`, with what would leave it out.
    static func debugMarkers(in window: UIWindow) -> String {
        var out: [String] = []
        func walk(_ v: UIView, path: String) {
            if v.macTabStop != nil {
                let f = v.convert(v.bounds, to: window)
                var why: [String] = []
                var cur: UIView? = v
                while let c = cur {
                    if c.isHidden { why.append("hidden \(type(of: c))") }
                    if c.alpha <= 0.01 { why.append("alpha \(type(of: c))") }
                    if c !== v, c.clipsToBounds, !(c is UIScrollView), c.bounds.width < 4 || c.bounds.height < 4 {
                        why.append("clipped by \(type(of: c)) \(Int(c.bounds.width))x\(Int(c.bounds.height))")
                    }
                    cur = c.superview
                }
                out.append("\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) \(why.joined(separator: ","))")
            }
            for s in v.subviews { walk(s, path: path) }
        }
        walk(window, path: "")
        return "tabmarkers " + out.joined(separator: " | ")
    }
    #endif

    /// The view the ring is on in `window` (tests and the probe).
    static func current(in window: UIWindow) -> UIView? { rings.object(forKey: window)?.current }

    // MARK: Stops

    /// The window's stops in Tab order. Only the front-most presented screen's stops count while one is shown.
    static func stops(in window: UIWindow) -> [UIView] {
        var root: UIView = window
        var vc = window.rootViewController
        while let p = vc?.presentedViewController, !p.isBeingDismissed {
            if p.viewIfLoaded?.window === window, let v = p.viewIfLoaded { root = v }
            vc = p
        }
        var found: [(view: UIView, region: Int, frame: CGRect)] = []
        func walk(_ v: UIView, clip: CGRect) {
            guard !v.isHidden, v.alpha > 0.01 else { return }
            let frame = v.convert(v.bounds, to: window)
            // A scroll view's content counts beyond its edges (Tab scrolls a stop into view, `land`); other clipping
            // hides.
            let inner = v.clipsToBounds && !(v is UIScrollView) ? clip.intersection(frame) : clip
            if let stop = stopInfo(v), isUsable(v) {
                // A whole-row stop is as big as its row (its own view may give its padding back to the list).
                let frame = stop.wholeRow ? row(of: v).map { $0.convert($0.bounds, to: window) } ?? frame : frame
                let visible = frame.intersection(clip)
                if visible.width >= 4, visible.height >= 4 { found.append((v, stop.region.rawValue, frame)) }
                // A bar button is one stop: its menu marker inside is not another.
                if v is UIControl, isInNavigationBar(v) { return }
            }
            if inner.isNull || inner.isEmpty { return }
            for s in v.subviews { walk(s, clip: inner) }
        }
        walk(root, clip: window.bounds)
        // Reading order (`MacTabOrder`); a stop that takes the keyboard itself (the library's items) owns its area.
        let order = MacTabOrder.order(found.map {
            MacTabOrder.Stop(region: $0.region, frame: $0.frame, ownsArea: $0.view.macTabStop?.enter != nil)
        })
        return order.map { found[$0].view }
    }

    private static func stopInfo(_ v: UIView) -> MacTabStop? {
        if let s = v.macTabStop { return s }
        // A navigation bar's buttons (the library's Search and menus, Back): SwiftUI toolbar items are UIKit's.
        // Not the bar's title (a control too).
        if let c = v as? UIControl, isInNavigationBar(c), !(c.superview is UIControl),
           !String(describing: type(of: c)).contains("Title") {
            let s = MacTabStop(cornerRadius: .greatestFiniteMagnitude, activate: { [weak c] in
                guard let c else { return }
                if let marker = marker(in: c) { marker.presentPrimary(); return }
                c.sendActions(for: c.allControlEvents.contains(.primaryActionTriggered) ? .primaryActionTriggered : .touchUpInside)
            })
            c.macTabStop = s
            return s
        }
        if let m = v as? PointerMenuMarker, m.primary != nil {
            let s = MacTabStop()
            m.macTabStop = s
            return s
        }
        return nil
    }

    private static func isInNavigationBar(_ v: UIView) -> Bool {
        var cur = v.superview
        while let c = cur {
            if c is UINavigationBar { return true }
            cur = c.superview
        }
        return false
    }

    private static func marker(in v: UIView) -> PointerMenuMarker? {
        if let m = v as? PointerMenuMarker, m.primary != nil { return m }
        for s in v.subviews { if let m = marker(in: s) { return m } }
        return nil
    }

    private static func isUsable(_ v: UIView) -> Bool {
        if let c = v as? UIControl, !c.isEnabled { return false }
        return v.window != nil
    }

    // MARK: The ring

    /// The ring of one window: draws around the current stop and holds the keyboard while it shows.
    fileprivate final class RingHolder: NSObject {
        weak var window: UIWindow?
        weak var current: UIView?
        let ring = RingView()
        let keys = KeyHolder()
        private var link: CADisplayLink?
        private var watch: ClickWatch?

        /// The text view Escape left (`MacTabRing.leaveText`): its caret shows inactive until it has the keyboard again.
        weak var parked: UITextView?
        private var parkedRange = NSRange(location: 0, length: 0)
        private let mark = InactiveCaret()
        private var parkWatch: NSObjectProtocol?

        init(window: UIWindow) {
            self.window = window
            super.init()
            keys.ring = self
        }

        private func addKeys(to window: UIWindow) {
            if keys.superview !== window { window.addSubview(keys) }
            if watch == nil {
                let w = ClickWatch { [weak self] in self?.putAway(restoring: true) }
                window.addGestureRecognizer(w)
                watch = w
            }
        }

        func show(on view: UIView, in window: UIWindow) {
            if ring.superview !== window {
                window.addSubview(ring)
            }
            addKeys(to: window)
            window.bringSubviewToFront(ring)
            place()
            // A bar button's ring is a capsule (`greatestFiniteMagnitude` asks for the round ends).
            let asked = view.macTabStop?.cornerRadius ?? min(12, max(view.layer.cornerRadius, 6))
            ring.cornerRadius = min(asked, max(0, ring.bounds.height / 2 - RingView.outset))
            ring.isHidden = false
            if !keys.isFirstResponder {
                keys.previous = FirstResponder.find()
                keys.becomeFirstResponder()
            }
            if link == nil {
                let l = EnergyRegistry.displayLink("macTabRing", target: self, selector: #selector(tick))
                l.add(to: .main, forMode: .common)
                link = l
            }
            follow(fast: true)
        }

        // MARK: Following rate (battery, AUDIT 1.14)

        /// The ring follows its stop every display frame while the stop moves; after `stillFrames` frames in the same
        /// place it checks 10 times a second, and goes back to every frame on the first move it sees (or a key).
        /// `-NibTabRingFullRate YES`: every frame, as before.
        private static let stillFrames = 30
        private static let fullRate = UserDefaults.standard.bool(forKey: "NibTabRingFullRate")
        private static let restRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
        private var still = 0
        private var slow = false

        private func follow(fast: Bool) {
            guard let link, !Self.fullRate else { return }
            if fast {
                still = 0
                guard slow else { return }
                slow = false
                link.preferredFrameRateRange = .default
            } else {
                still += 1
                guard !slow, still >= Self.stillFrames else { return }
                slow = true
                link.preferredFrameRateRange = Self.restRange
            }
        }

        func reshow() {
            guard let view = current, view.window != nil, let window, ring.isHidden, view.macTabStop?.enter == nil else { return }
            show(on: view, in: window)
        }

        /// Hides the ring; with `restoring`, the responder that had the keyboard before gets it back.
        func putAway(restoring: Bool) {
            ring.isHidden = true
            link?.invalidate()
            link = nil
            slow = false
            if keys.isFirstResponder {
                let back = keys.previous
                keys.previous = nil
                keys.resignFirstResponder()
                if restoring, let back, (back as? UIView)?.window != nil || (back as? UIViewController)?.viewIfLoaded?.window != nil {
                    let left = back === parked ? back as? UITextView : nil
                    let range = parkedRange
                    back.becomeFirstResponder()
                    // The text Escape left types on at its caret (a click that brought it back sets its own after).
                    if let left, NSMaxRange(range) <= left.textStorage.length { left.selectedRange = range }
                }
            }
        }

        /// Escape in `text`: the keyboard leaves it, its caret stays and shows inactive; the ring is not drawn until Tab.
        func park(_ text: UITextView) {
            guard let window else { return }
            putAway(restoring: false)
            unpark()
            current = nil
            parked = text
            parkedRange = text.selectedRange
            addKeys(to: window)
            keys.previous = text
            keys.becomeFirstResponder()
            // After the text gave up the keyboard: a live preview lays its caret line out again.
            mark.show(on: text, range: parkedRange)
            DispatchQueue.main.async { [weak self, weak text] in
                guard let self, let text, self.parked === text else { return }
                self.mark.show(on: text, range: self.parkedRange)
            }
            parkWatch = NotificationCenter.default.addObserver(forName: UITextView.textDidBeginEditingNotification,
                                                               object: text, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.unpark() }
            }
        }

        /// True while the text Escape left holds no ring yet (Tab, Return and Escape act for it).
        var isParkedOnly: Bool { parked?.window != nil && current == nil && keys.isFirstResponder }

        func unpark() {
            mark.removeFromSuperview()
            parked = nil
            if let parkWatch { NotificationCenter.default.removeObserver(parkWatch) }
            parkWatch = nil
        }

        @objc private func tick() {
            guard current?.window != nil, keys.isFirstResponder else { putAway(restoring: false); return }
            follow(fast: place())
        }

        /// Puts the ring around its stop; true when that moved it.
        @discardableResult
        private func place() -> Bool {
            guard let view = current, let window else { return false }
            let target: UIView = view.macTabStop?.wholeRow == true ? MacTabRing.row(of: view) ?? view : view
            let r = target === view ? (view.macTabStop?.rect?() ?? view.bounds) : target.bounds
            let frame = target.convert(r, to: window).insetBy(dx: -RingView.outset, dy: -RingView.outset)
            guard frame != ring.frame else { return false }
            ring.frame = frame
            return true
        }
    }

    /// The keyboard while the ring shows: Tab, Shift-Tab, Space, Return, Escape and the stop's arrows; every other key
    /// goes on to `previous` (its next responder).
    fileprivate final class KeyHolder: UIView {
        weak var ring: RingHolder?
        weak var previous: UIResponder?

        override init(frame: CGRect) {
            super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var canBecomeFirstResponder: Bool { true }
        override var next: UIResponder? { previous ?? super.next }

        override func becomeFirstResponder() -> Bool {
            let done = super.becomeFirstResponder()
            // The keyboard came back (a panel the stop opened closed): the ring shows on its stop again.
            if done { ring?.reshow() }
            return done
        }

        override func resignFirstResponder() -> Bool {
            let done = super.resignFirstResponder()
            // A panel, menu or sheet the stop opened took the keyboard: the ring goes away until the next Tab.
            if done { ring?.ring.isHidden = true }
            return done
        }

        override var keyCommands: [UIKeyCommand]? {
            func command(_ input: String, _ flags: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
                let c = UIKeyCommand(input: input, modifierFlags: flags, action: action)
                c.wantsPriorityOverSystemBehavior = true
                return c
            }
            var out = [
                command("\t", [], #selector(tabNext(_:))), command("\t", .shift, #selector(previousStop(_:))),
                command(" ", [], #selector(press(_:))), command("\r", [], #selector(returnKey(_:))),
                command(UIKeyCommand.inputEscape, [], #selector(escape(_:))),
            ]
            // The stop's arrows (the sidebar's rows), or none: an arrow on a bar button does nothing, as on the Mac,
            // instead of reaching the page behind the ring.
            out.append(command(UIKeyCommand.inputUpArrow, [], #selector(up(_:))))
            out.append(command(UIKeyCommand.inputDownArrow, [], #selector(down(_:))))
            out.append(command(UIKeyCommand.inputLeftArrow, [], #selector(left(_:))))
            out.append(command(UIKeyCommand.inputRightArrow, [], #selector(right(_:))))
            return out
        }

        /// While the text Escape left waits (`parked`), a plain key does nothing (it would type into the text that gave
        /// up the keyboard); keys with Command or Control go on as before.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if ring?.parked?.window != nil,
               presses.allSatisfy({ ($0.key?.modifierFlags.intersection([.command, .control]) ?? []).isEmpty }) { return }
            super.pressesBegan(presses, with: event)
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if ring?.parked?.window != nil,
               presses.allSatisfy({ ($0.key?.modifierFlags.intersection([.command, .control]) ?? []).isEmpty }) { return }
            super.pressesEnded(presses, with: event)
        }

        @objc private func tabNext(_ sender: Any?) {
            guard let ring, let w = ring.window else { return }
            // From the text Escape left: the bar's first stop (the sidebar comes after, as from Control-F5).
            if ring.isParkedOnly { MacTabRing.moveToBar(in: w) } else { MacTabRing.move(forward: true, in: w) }
        }
        @objc private func previousStop(_ sender: Any?) { if let w = ring?.window { MacTabRing.move(forward: false, in: w) } }
        @objc private func press(_ sender: Any?) { if let v = ring?.current { MacTabRing.activate(v) } }
        @objc private func returnKey(_ sender: Any?) {
            guard let ring else { return }
            // The text Escape left, with no stop yet: typing goes on at its caret.
            if ring.isParkedOnly { return ring.putAway(restoring: true) }
            if let v = ring.current { MacTabRing.activate(v) }
        }
        @objc private func escape(_ sender: Any?) {
            guard let ring else { return }
            guard ring.isParkedOnly, let text = ring.parked else { return ring.putAway(restoring: true) }
            // A second Escape: the editor's own Escape after the text (a notebook's text box ends editing); else the
            // text stays left.
            var r: UIResponder? = text
            while let cur = r, !(cur is MacTextEscapeAgain) { r = cur.next }
            guard let again = r as? MacTextEscapeAgain else { return }
            ring.putAway(restoring: false)
            ring.unpark()
            again.macEscapeAgain()
        }
        @objc private func up(_ sender: Any?) { arrow(.up) }
        @objc private func down(_ sender: Any?) { arrow(.down) }
        @objc private func left(_ sender: Any?) { arrow(.left) }
        @objc private func right(_ sender: Any?) { arrow(.right) }

        private func arrow(_ key: MacTabStop.Arrow) {
            guard let ring, let stop = ring.current, let arrows = stop.macTabStop?.arrows else { return }
            arrows(key)
            // A sidebar row switches the page, and the tab controller takes the keyboard: the ring takes it back.
            for delay in [0.05, 0.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak ring, weak stop] in
                    guard let ring, let stop, ring.current === stop, !ring.keys.isFirstResponder, let w = ring.window else { return }
                    ring.show(on: stop, in: w)
                }
            }
        }
    }

    /// The focus ring: macOS's keyboard focus ring, in the app's accent, outside the control's edge.
    fileprivate final class RingView: UIView {
        static let outset: CGFloat = 3
        private let shape = CAShapeLayer()
        var cornerRadius: CGFloat = 6 { didSet { setNeedsLayout() } }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
            shape.fillColor = nil
            shape.lineWidth = 3
            layer.addSublayer(shape)
            isHidden = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            shape.frame = bounds
            let inset = shape.lineWidth / 2
            shape.path = UIBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
                                      cornerRadius: cornerRadius + Self.outset - inset).cgPath
            shape.strokeColor = UIColor.tintColor.withAlphaComponent(0.7).resolvedColor(with: traitCollection).cgColor
        }
    }

    /// The caret (or selection) of the text Escape left, drawn inactive in grey inside the text view, so it scrolls
    /// with the text.
    fileprivate final class InactiveCaret: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func show(on text: UITextView, range: NSRange) {
            subviews.forEach { $0.removeFromSuperview() }
            if superview !== text { text.addSubview(self) }
            text.layoutIfNeeded()
            frame = CGRect(origin: .zero, size: CGSize(width: max(text.contentSize.width, text.bounds.width),
                                                       height: max(text.contentSize.height, text.bounds.height)))
            guard let start = text.position(from: text.beginningOfDocument, offset: range.location),
                  let end = text.position(from: start, offset: range.length),
                  let textRange = text.textRange(from: start, to: end) else { return }
            if range.length == 0 {
                let r = text.caretRect(for: start)
                guard !r.isNull, !r.isInfinite else { return }
                add(CGRect(x: r.minX, y: r.minY, width: max(2, r.width), height: r.height), .systemGray)
            } else {
                for s in text.selectionRects(for: textRange) where s.rect.width > 0 && !s.rect.isNull {
                    add(s.rect, UIColor.systemGray.withAlphaComponent(0.25))
                }
            }
        }

        private func add(_ rect: CGRect, _ color: UIColor) {
            let v = UIView(frame: rect)
            v.backgroundColor = color
            v.isUserInteractionEnabled = false
            addSubview(v)
        }
    }

    /// Sees every click in the window without taking part in it: a click puts the ring away.
    fileprivate final class ClickWatch: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private let seen: () -> Void

        init(seen: @escaping () -> Void) {
            self.seen = seen
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            seen()
            return false
        }
    }
}

extension UIWindow {
    /// Tab: the next stop of the Mac's Tab ring, or a tab character in an editable text view.
    @objc func nibTabNext(_ sender: Any?) { MacTabRing.next(forward: true, in: self) }
    @objc func nibTabPrevious(_ sender: Any?) { MacTabRing.next(forward: false, in: self) }
    @objc func nibTabToolbar(_ sender: Any?) { MacTabRing.moveToBar(in: self) }
    /// Escape in an editor's text view (`MacTabRing.leaveTextKeys`).
    @objc func nibLeaveText(_ sender: Any?) { MacTabRing.leaveText(in: self) }
}

/// An editor whose own Escape comes after the text's: a second Escape, once the text was left, runs it (a notebook's
/// text box ends editing).
@MainActor @objc protocol MacTextEscapeAgain {
    func macEscapeAgain()
}

extension MacTabRing {
    /// Tab from the window's key command: an editable text view keeps Tab as text (a tab character; Shift-Tab does
    /// nothing there), anything else moves the ring.
    static func next(forward: Bool, in window: UIWindow) {
        if let text = FirstResponder.find() as? UITextView, text.isEditable {
            if forward { text.insertText("\t") }
            return
        }
        move(forward: forward, in: window)
    }
}

// MARK: SwiftUI

extension View {
    /// Pointer first (the Mac): this view is a stop of the Tab ring (`MacTabRing`); `activate` runs on Space or
    /// Return. Does nothing on the iPad and the iPhone.
    func macTabStop(region: MacTabStop.Region = .main, cornerRadius: CGFloat? = nil, wholeRow: Bool = false,
                    activate: (() -> Void)? = nil, enter: (() -> Void)? = nil,
                    arrows: ((MacTabStop.Arrow) -> Void)? = nil, holdsKeyboard: (() -> Bool)? = nil) -> some View {
        background {
            if MacTabRing.isOn {
                MacTabStopMarker(region: region, cornerRadius: cornerRadius, wholeRow: wholeRow, activate: activate,
                                 enter: enter, arrows: arrows, holdsKeyboard: holdsKeyboard)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct MacTabStopMarker: UIViewRepresentable {
    let region: MacTabStop.Region
    let cornerRadius: CGFloat?
    let wholeRow: Bool
    let activate: (() -> Void)?
    let enter: (() -> Void)?
    let arrows: ((MacTabStop.Arrow) -> Void)?
    var holdsKeyboard: (() -> Bool)?

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.isAccessibilityElement = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {
        v.macTabStop = MacTabStop(region: region, cornerRadius: cornerRadius, wholeRow: wholeRow, activate: activate,
                                  enter: enter, arrows: arrows, holdsKeyboard: holdsKeyboard)
    }
}
