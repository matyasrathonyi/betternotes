import UIKit

/// Pointer first (the Mac): the keyboard in an editor panel (`PointerPanel`), as in a macOS popover with keyboard
/// navigation: the arrow keys move a focus ring to the nearest control in that direction, Tab and Shift-Tab step
/// through them in reading order, Return and Space press the one with the ring (a switch flips, a menu button opens
/// its menu, a list row is chosen), Left and Right on a segmented control or a slider change its value. Escape
/// closes the panel (`PointerPanel`). The panel's controls are found again at each key, so a page pushed inside the
/// panel is navigable at once.
@MainActor final class PanelKeyboard {
    private weak var root: UIView?
    private weak var current: UIView?
    private let ring = UIView()

    init(root: UIView) {
        self.root = root
        ring.isUserInteractionEnabled = false
        ring.backgroundColor = .clear
        ring.layer.borderWidth = 3
        ring.layer.cornerCurve = .continuous
        ring.isAccessibilityElement = false
    }

    enum Move { case up, down, left, right, next, previous }

    /// The letters and digits that type to select (macOS menus and lists: typing a name moves to it).
    private static let typeKeys = "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init)

    /// The key commands the panel's first responder offers, calling `action` on its target.
    static func commands(_ action: Selector) -> [UIKeyCommand] {
        let arrows: [(String, UIKeyModifierFlags)] = [
            (UIKeyCommand.inputUpArrow, []), (UIKeyCommand.inputDownArrow, []), (UIKeyCommand.inputLeftArrow, []),
            (UIKeyCommand.inputRightArrow, []), ("\t", []), ("\t", .shift), ("\r", []), (" ", []),
        ]
        let letters: [(String, UIKeyModifierFlags)] = typeKeys.map { ($0, []) }
        let keys = arrows + letters
        return keys.map { input, flags in
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }

    /// Handles one of `commands`.
    func handle(_ command: UIKeyCommand) {
        switch (command.input, command.modifierFlags.contains(.shift)) {
        case (UIKeyCommand.inputUpArrow, _): move(.up)
        case (UIKeyCommand.inputDownArrow, _): move(.down)
        case (UIKeyCommand.inputLeftArrow, _): if !adjust(by: -1) { move(.left) }
        case (UIKeyCommand.inputRightArrow, _): if !adjust(by: 1) { move(.right) }
        case ("\t", false): move(.next)
        case ("\t", true): move(.previous)
        case (let input?, _) where Self.typeKeys.contains(input): typeSelect(input)
        default: press()
        }
    }

    // MARK: Type to select

    private var typed = ""
    private var typedAt: CFTimeInterval = 0

    /// Moves the ring to the next control whose name starts with what was typed in the last second (one letter again:
    /// the next one with that letter, as in a macOS menu).
    private func typeSelect(_ key: String) {
        let now = CACurrentMediaTime()
        if now - typedAt > 1 { typed = "" }
        typedAt = now
        let repeatLetter = typed == key
        if !repeatLetter { typed += key }
        let all = targets()
        guard !all.isEmpty else { return }
        let start = current.flatMap { cur in all.firstIndex { $0 === cur } }
        // A new search includes the control with the ring (it may already match); a repeated letter moves on.
        let first = start.map { typed.count > 1 && !repeatLetter ? $0 : $0 + 1 } ?? 0
        for k in 0..<all.count {
            let v = all[(first + k) % all.count]
            if Self.name(of: v).hasPrefix(typed) { return show(v) }
        }
    }

    /// A control's name as read for type to select: its spoken label, else its title or its row's text, folded.
    private static func name(of v: UIView) -> String {
        var text = v.accessibilityLabel
        if text?.isEmpty ?? true, let b = v as? UIButton { text = b.configuration?.title ?? b.currentTitle }
        if text?.isEmpty ?? true, let cell = v as? UITableViewCell {
            text = (cell.contentConfiguration as? UIListContentConfiguration)?.text
        }
        if text?.isEmpty ?? true, let cell = v as? UICollectionViewCell {
            text = (cell.contentConfiguration as? UIListContentConfiguration)?.text
        }
        return (text ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // MARK: Finding the controls

    /// The panel's visible, enabled controls and list rows, in reading order (top to bottom, then leading to trailing).
    private func targets() -> [UIView] {
        guard let root else { return [] }
        var found: [UIView] = []
        func walk(_ v: UIView) {
            guard !v.isHidden, v.alpha > 0.01, v !== ring else { return }
            if let c = v as? UIControl {
                // Not a title (the navigation bar's title is a control too).
                if c.isEnabled, c.isUserInteractionEnabled, !c.accessibilityTraits.contains(.header), visible(c) { found.append(c) }
                return
            }
            if v is UITableViewCell || v is UICollectionViewCell {
                if v.isUserInteractionEnabled, visible(v), selectable(v) { found.append(v) }
                // A row may hold its own controls (a switch): those are the targets then.
                let before = found.count
                v.subviews.forEach(walk)
                if found.count > before, let i = found[..<before].lastIndex(where: { $0 === v }) { found.remove(at: i) }
                return
            }
            guard v.isUserInteractionEnabled else { return }
            v.subviews.forEach(walk)
        }
        walk(root)
        return found.sorted {
            let a = frame(of: $0), b = frame(of: $1)
            if abs(a.midY - b.midY) > min(a.height, b.height) / 2 { return a.midY < b.midY }
            return a.midX < b.midX
        }
    }

    private func frame(of v: UIView) -> CGRect {
        guard let root else { return .zero }
        return v.convert(v.bounds, to: root)
    }

    private func visible(_ v: UIView) -> Bool {
        guard let root, v.window != nil else { return false }
        var p: UIView? = v.superview
        while let s = p, s !== root {
            if s.isHidden || s.alpha <= 0.01 { return false }
            p = s.superview
        }
        let f = frame(of: v)
        return f.width > 1 && f.height > 1 && root.bounds.intersects(f)
    }

    private func selectable(_ cell: UIView) -> Bool {
        if let t = Self.ancestor(of: cell, as: UITableView.self) { return t.allowsSelection }
        if let c = Self.ancestor(of: cell, as: UICollectionView.self) { return c.allowsSelection }
        return false
    }

    private static func ancestor<T: UIView>(of v: UIView, as: T.Type) -> T? {
        var p = v.superview
        while let s = p {
            if let t = s as? T { return t }
            p = s.superview
        }
        return nil
    }

    // MARK: Moving the ring

    private func move(_ m: Move) {
        let all = targets()
        guard !all.isEmpty else { return clear() }
        guard let cur = current, let i = all.firstIndex(where: { $0 === cur }) else {
            return show(m == .previous || m == .up || m == .left ? all[all.count - 1] : all[0])
        }
        switch m {
        case .next: return show(all[(i + 1) % all.count])
        case .previous: return show(all[(i - 1 + all.count) % all.count])
        default: break
        }
        let from = frame(of: cur)
        var best: (UIView, CGFloat)?
        for v in all where v !== cur {
            let f = frame(of: v)
            let dx = f.midX - from.midX, dy = f.midY - from.midY
            // Sideways: the gap between the two frames' edges (a full-width row and the small control at its end
            // line up), with their centres only as a tie-break.
            let gapX = max(0, max(f.minX, from.minX) - min(f.maxX, from.maxX))
            let gapY = max(0, max(f.minY, from.minY) - min(f.maxY, from.maxY))
            let along: CGFloat, across: CGFloat
            switch m {
            case .up: along = -dy; across = gapX + abs(dx) / 10
            case .down: along = dy; across = gapX + abs(dx) / 10
            case .left: along = -dx; across = gapY + abs(dy) / 10
            default: along = dx; across = gapY + abs(dy) / 10
            }
            // Ahead of the ring (beyond half its size), nearest along the way, a sideways step counting double.
            let half = (m == .up || m == .down) ? from.height / 2 : from.width / 2
            guard along > half * 0.5 else { continue }
            let score = along + 2 * across
            if best == nil || score < best!.1 { best = (v, score) }
        }
        if let best { show(best.0) } else if m == .up || m == .down {
            // The ends of a list: Up from the first wraps to nothing, so the ring stays.
            show(cur)
        }
    }

    private func show(_ v: UIView) {
        guard let root else { return }
        current = v
        if let cell = v as? UITableViewCell, let table = Self.ancestor(of: cell, as: UITableView.self),
           let path = table.indexPath(for: cell) {
            table.scrollToRow(at: path, at: .none, animated: false)
        } else if let cell = v as? UICollectionViewCell, let cv = Self.ancestor(of: cell, as: UICollectionView.self),
                  let path = cv.indexPath(for: cell) {
            cv.scrollToItem(at: path, at: [], animated: false)
        }
        let f = frame(of: v).insetBy(dx: -2, dy: -2)
        ring.frame = f
        ring.layer.cornerRadius = min(10, f.height / 2)
        ring.layer.borderColor = UIColor.tintColor.withAlphaComponent(0.6).resolvedColor(with: root.traitCollection).cgColor
        if ring.superview !== root { root.addSubview(ring) }
        root.bringSubviewToFront(ring)
        UIAccessibility.post(notification: .layoutChanged, argument: v)
    }

    func clear() {
        current = nil
        ring.removeFromSuperview()
    }

    // MARK: Pressing

    private func press() {
        guard let v = current, targets().contains(where: { $0 === v }) else { return clear() }
        let place = frame(of: v)
        switch v {
        case let s as UISwitch:
            s.setOn(!s.isOn, animated: true)
            s.sendActions(for: .valueChanged)
        case let c as UIControl:
            c.performPrimaryAction()
        case let cell as UITableViewCell:
            guard let table = Self.ancestor(of: cell, as: UITableView.self), let path = table.indexPath(for: cell) else { return }
            let target = table.delegate?.tableView?(table, willSelectRowAt: path) ?? path
            table.selectRow(at: target, animated: false, scrollPosition: .none)
            table.delegate?.tableView?(table, didSelectRowAt: target)
        case let cell as UICollectionViewCell:
            guard let cv = Self.ancestor(of: cell, as: UICollectionView.self), let path = cv.indexPath(for: cell) else { return }
            if cv.delegate?.collectionView?(cv, shouldSelectItemAt: path) == false { return }
            cv.selectItem(at: path, animated: false, scrollPosition: [])
            cv.delegate?.collectionView?(cv, didSelectItemAt: path)
        default:
            break
        }
        // The press may have changed the page: the ring stays on its control, or on the one that took its place when the
        // page was rebuilt (a chosen tile); a page pushed in its place starts without a ring.
        DispatchQueue.main.async { [weak self] in
            guard let self, let cur = current else { return }
            let all = targets()
            if all.contains(where: { $0 === cur }) { return show(cur) }
            let centre = CGPoint(x: place.midX, y: place.midY)
            if let same = all.first(where: { frame(of: $0).contains(centre) }) { show(same) } else { clear() }
        }
    }

    /// Left and Right on a segmented control or slider with the ring: the next segment, or a twentieth of the range.
    private func adjust(by step: Int) -> Bool {
        switch current {
        case let seg as UISegmentedControl:
            let n = seg.selectedSegmentIndex + step
            guard n >= 0, n < seg.numberOfSegments, seg.isEnabledForSegment(at: n) else { return true }
            seg.selectedSegmentIndex = n
            seg.sendActions(for: .valueChanged)
            return true
        case let slider as UISlider:
            slider.setValue(slider.value + Float(step) * (slider.maximumValue - slider.minimumValue) / 20, animated: true)
            slider.sendActions(for: .valueChanged)
            return true
        default:
            return false
        }
    }
}
