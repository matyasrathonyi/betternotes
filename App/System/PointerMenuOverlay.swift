import UIKit
import NibEditing

/// An open `PointerMenu`: a clear view over the whole window that holds the menu and its open submenus (one
/// `PointerMenuPanel` per level), takes the clicks outside them (which close the menu and do nothing else, as on
/// macOS), the pointer's hover and the keyboard. It is first responder while open and gives the keyboard back to
/// whoever had it.
@MainActor
final class PointerMenuOverlay: UIView {
    enum Placement {
        /// Under a button (window coordinates).
        case below(CGRect)
        /// At the pointer (window coordinates).
        case point(CGPoint)
    }

    private(set) static weak var current: PointerMenuOverlay?

    private var panels: [PointerMenuPanel] = []
    private weak var previousResponder: UIResponder?
    private var typeBuffer = TypeSelectBuffer()
    private var submenuTimer: Timer?
    private var boundsAtOpen: CGRect = .zero
    private var closing = false
    /// Called once the menu is gone (picked or dismissed).
    var onClose: (() -> Void)?

    static let margin: CGFloat = 6

    @discardableResult
    static func show(_ items: [PointerMenuItem], in window: UIWindow, placement: Placement,
                     identifier: String?) -> PointerMenuOverlay {
        current?.dismiss()
        let overlay = PointerMenuOverlay(frame: window.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.previousResponder = UIResponder.nibCurrentFirstResponder()
        window.addSubview(overlay)
        overlay.boundsAtOpen = window.bounds
        let panel = PointerMenuPanel(items: items)
        panel.accessibilityIdentifier = identifier ?? "pointerMenu"
        let size = CGSize(width: panel.preferredWidth, height: panel.contentHeight)
        let area = overlay.bounds.insetBy(dx: margin, dy: margin)
        switch placement {
        case .below(let anchor): panel.frame = PointerMenuPlacement.below(anchor: anchor, size: size, in: area).integral
        case .point(let p): panel.frame = PointerMenuPlacement.atPoint(p, size: size, in: area).integral
        }
        overlay.addPanel(panel)
        current = overlay
        overlay.becomeFirstResponder()

        UIAccessibility.post(notification: .screenChanged, argument: panel.firstAccessibleRow)
        return overlay
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityViewIsModal = true
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        NotificationCenter.default.addObserver(self, selector: #selector(appResigned),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func addPanel(_ panel: PointerMenuPanel) {
        panel.alpha = 0
        addSubview(panel)
        panels.append(panel)
        UIView.animate(withDuration: 0.08) { panel.alpha = 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The window was resized under the menu: close it, as macOS does.
        if boundsAtOpen != .zero, bounds.size != boundsAtOpen.size { dismiss() }
    }

    @objc private func appResigned() { dismiss() }

    // MARK: Hit testing

    /// The menu takes every click and hover over the window; scroll events go to the panel under the pointer.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        if event?.type == .scroll { return super.hitTest(point, with: event) ?? self }
        return self
    }

    private func locate(_ point: CGPoint) -> (level: Int, index: Int?)? {
        for (level, panel) in panels.enumerated().reversed() where panel.frame.contains(point) {
            return (level, panel.entryIndex(at: convert(point, to: panel)))
        }
        return nil
    }

    // MARK: Pointer

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: track(g.location(in: self))
        case .ended, .cancelled: pointerLeft()
        default: break
        }
    }

    /// The pointer at `point` (hover, or a press dragged from the menu's button): the row under it is selected; a
    /// submenu row opens its submenu after a moment; outside every panel, the deepest level's selection goes unless
    /// it holds an open submenu.
    func track(_ point: CGPoint) {
        guard let hit = locate(point) else { return pointerLeft() }
        let panel = panels[hit.level]
        // Back in a parent: its submenus stay open while the pointer is on the row that opened them.
        panel.hover(hit.index)
        if hit.level < panels.count - 1 {
            if panel.model.selected != panels[hit.level + 1].parentIndex {
                scheduleSubmenu(level: hit.level, index: panel.model.selected)
            } else {
                submenuTimer?.invalidate()
            }
        } else if let i = panel.model.selected, panel.isSubmenu(i) {
            scheduleSubmenu(level: hit.level, index: i)
        } else {
            submenuTimer?.invalidate()
        }
    }

    private func pointerLeft() {
        guard let last = panels.last else { return }
        last.hover(nil)
    }

    private func scheduleSubmenu(level: Int, index: Int?) {
        submenuTimer?.invalidate()
        submenuTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, level < self.panels.count, self.panels[level].model.selected == index else { return }
                self.closePanels(after: level)
                if let index, self.panels[level].isSubmenu(index) { self.openSubmenu(level: level, index: index, selectFirst: false) }
            }
        }
    }

    private func openSubmenu(level: Int, index: Int, selectFirst: Bool) {
        let parent = panels[level]
        guard case .submenu(let children) = parent.items[index].kind else { return }
        let rows = children()
        guard !rows.isEmpty else { return }
        let panel = PointerMenuPanel(items: rows)
        panel.parentIndex = index
        panel.accessibilityIdentifier = (parent.accessibilityIdentifier ?? "pointerMenu") + ".sub"
        let rowFrame = parent.convert(parent.rowFrame(index), to: self)
        panel.frame = PointerMenuPlacement.submenu(row: rowFrame, parent: parent.frame,
                                                   size: CGSize(width: panel.preferredWidth, height: panel.contentHeight),
                                                   in: bounds.insetBy(dx: Self.margin, dy: Self.margin),
                                                   inset: PointerMenu.metrics.inset).integral
        addPanel(panel)
        if selectFirst { panel.move(1) }
        UIAccessibility.post(notification: .layoutChanged, argument: panel.firstAccessibleRow)
    }

    private func closePanels(after level: Int) {
        while panels.count > level + 1 { panels.removeLast().removeFromSuperview() }
    }

    // MARK: Clicks

    private var pressedInside = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let p = touch.location(in: self)
        guard locate(p) != nil else { pressedInside = false; return dismiss() }
        pressedInside = true
        track(p)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard pressedInside, let touch = touches.first else { return }
        track(touch.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard pressedInside, let touch = touches.first else { return }
        pressedInside = false
        let p = touch.location(in: self)
        guard let hit = locate(p), let index = hit.index else { return }
        activate(level: hit.level, index: index)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { pressedInside = false }

    /// The end of a press that began on the menu's button (`PointerMenuTracker`).
    func release(at point: CGPoint, travelled: CGFloat, held: Double) {
        let hit = locate(point)
        let overRow = hit.flatMap { h in h.index.map { panels[h.level].isSelectableRow($0) } } ?? false
        switch PointerMenuRelease.outcome(overRow: overRow, travelled: travelled, held: held) {
        case .pick: if let hit, let index = hit.index { activate(level: hit.level, index: index) }
        case .close: dismiss()
        case .stayOpen: break
        }
    }

    /// A click (or Return) on entry `index` of level `level`: a submenu opens, a row runs, a dimmed row does nothing.
    private func activate(level: Int, index: Int) {
        let panel = panels[level]
        guard panel.model.isSelectable(index) else { return }
        switch panel.items[index].kind {
        case .submenu:
            closePanels(after: level)
            panel.select(index)
            openSubmenu(level: level, index: index, selectFirst: true)
        case .action(let run):
            panel.flash(index) { [weak self] in
                self?.dismiss()
                run()
            }
        default: break
        }
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }
    /// While open the menu keeps the keyboard: a view that takes it back after a click (the library page's key
    /// target) waits until the menu closes, as with a macOS menu.
    override var canResignFirstResponder: Bool { closing }

    /// The level the keys drive: the deepest one that has a selection, else the deepest.
    private var activeLevel: Int {
        panels.indices.last { panels[$0].model.selected != nil } ?? panels.count - 1
    }

    @objc private func keyUp() { keyMove(-1) }
    @objc private func keyDown() { keyMove(1) }

    private func keyMove(_ step: Int) {
        let level = activeLevel
        closePanels(after: level)
        panels[level].move(step)
    }

    @objc private func keyHome() { let l = activeLevel; closePanels(after: l); panels[l].first() }
    @objc private func keyEnd() { let l = activeLevel; closePanels(after: l); panels[l].last() }

    @objc private func keyRight() {
        let level = activeLevel
        guard let i = panels[level].model.selected, panels[level].isSubmenu(i) else { return }
        closePanels(after: level)
        openSubmenu(level: level, index: i, selectFirst: true)
    }

    @objc private func keyLeft() {
        guard panels.count > 1 else { return }
        let level = activeLevel
        let close = max(1, level)
        closePanels(after: close - 1)
    }

    @objc private func keyReturn() {
        let level = activeLevel
        guard let i = panels[level].model.selected else { return }
        activate(level: level, index: i)
    }

    @objc private func keyEscape() { dismiss() }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Every key is read here: key commands lose to a focused view's (the library page's) on the Mac.
        guard let key = presses.first?.key else { return super.pressesBegan(presses, with: event) }
        if key.keyCode == .keyboardPeriod, key.modifierFlags.contains(.command) { return dismiss() }
        if key.modifierFlags.contains(.command) || key.modifierFlags.contains(.control) {
            return super.pressesBegan(presses, with: event)
        }
        let option = key.modifierFlags.contains(.alternate)
        switch key.keyCode {
        case .keyboardUpArrow: option ? keyHome() : keyUp()
        case .keyboardDownArrow: option ? keyEnd() : keyDown()
        case .keyboardLeftArrow: keyLeft()
        case .keyboardRightArrow: keyRight()
        case .keyboardHome, .keyboardPageUp: keyHome()
        case .keyboardEnd, .keyboardPageDown: keyEnd()
        case .keyboardEscape: keyEscape()
        case .keyboardSpacebar where typeBuffer.text.isEmpty || ProcessInfo.processInfo.systemUptime - lastType > TypeSelectBuffer.timeout:
            keyReturn()
        case .keypadEnter, .keyboardReturnOrEnter: keyReturn()
        case .keyboardTab: keyMove(key.modifierFlags.contains(.shift) ? -1 : 1)
        default:
            let chars = key.charactersIgnoringModifiers
            guard !chars.isEmpty, chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
                  !(chars.unicodeScalars.first.map { (0xF700...0xF8FF).contains($0.value) } ?? false) else {
                return super.pressesBegan(presses, with: event)
            }
            lastType = ProcessInfo.processInfo.systemUptime
            let prefix = typeBuffer.add(chars, at: lastType)
            let level = activeLevel
            if panels[level].typeSelect(prefix) { closePanels(after: level) }
        }
    }

    private var lastType: Double = -.infinity

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

    override func accessibilityPerformEscape() -> Bool {
        dismiss()
        return true
    }

    // MARK: Closing

    /// Closes the menu and gives the keyboard back.
    func dismiss() {
        guard !closing else { return }
        closing = true
        submenuTimer?.invalidate()
        if Self.current === self { Self.current = nil }
        resignFirstResponder()
        removeFromSuperview()
        if let previous = previousResponder, (previous as? UIView)?.window != nil || !(previous is UIView) {
            previous.becomeFirstResponder()
        }

        onClose?()
        onClose = nil
    }
}

// MARK: - First responder

extension UIResponder {
    private nonisolated(unsafe) static weak var found: UIResponder?

    /// The first responder now (nil when none).
    @MainActor static func nibCurrentFirstResponder() -> UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(nibFindFirstResponder(_:)), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func nibFindFirstResponder(_ sender: Any?) { UIResponder.found = self }
}
