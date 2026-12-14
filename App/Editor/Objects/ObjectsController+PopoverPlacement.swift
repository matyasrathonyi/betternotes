import UIKit

/// A popover opened from an object bar belongs next to the button that opened it, never over the
/// button or the bar.
/// Text Box Style and the font size open above a bar that sits over its box, Stroke Settings above
/// the bar.
///
/// In order: on the side of the bar away from the selection; on the selection's side, right against
/// the bar (the popover may cover the selection, never the bar); beside the bar at the end nearer the
/// button; and when nothing fits, on the roomier side against the bar (UIKit then shortens it). The
/// popover points at `shapeColorAnchor`, a clear view laid at the button's x, so the arrow sits on
/// the button in the first two cases.
extension ObjectsController {
    /// The selection's or the edited box's frame in `hostView`, if one is on screen.
    func selectionFrameInHost() -> CGRect? {
        if let e = editing, let slot = stack.objectsSlot(for: e.pageID) {
            return slot.overlay.convert(e.textView.frame, to: hostView)
        }
        guard let sel = selection, let slot = stack.objectsSlot(for: sel.pageID) else { return nil }
        return slot.overlay.convert(slot.overlay.view(sel.bounds), to: hostView)
    }

    /// Where a popover of `size` opened from `button` (in an object bar) goes: the anchor to present
    /// from and the arrows to allow.
    func placeBarPopover(from button: UIView, size: CGSize) -> (anchor: UIView, arrows: UIPopoverArrowDirection) {
        guard button.window != nil, button.isDescendant(of: hostView) else { return (button, [.up, .down]) }
        let a = button.convert(button.bounds, to: hostView)
        // The bar the button sits in, and the second bar over it while that is open.
        var barView: UIView? = button
        while let v = barView, !(v is ObjectBar || v is ObjectSubBar) { barView = v.superview }
        var bar = barView.map { $0.convert($0.bounds, to: hostView) } ?? a
        if !styleBar.isHidden, styleBar.superview != nil, barView === actionBar || barView === formatBar {
            bar = bar.union(styleBar.frame)
        }
        // A sub-bar (the tool's defaults) has no selection to keep clear.
        let ownsSelection = barView === actionBar || barView === formatBar || barView === styleBar
        var occupied = bar
        if ownsSelection, let sel = selectionFrameInHost() { occupied = occupied.union(sel.intersection(hostView.bounds)) }

        let keyboardTop = hostView.keyboardLayoutGuide.layoutFrame.minY
        let top = chromeBottom() + 8
        let bottom = min(hostView.bounds.maxY - hostView.safeAreaInsets.bottom, keyboardTop) - 8
        let arrow: CGFloat = 13
        let selectionBelow = occupied.maxY > bar.maxY + 1
        let anchor = shapeColorAnchor
        if anchor.superview !== hostView { hostView.addSubview(anchor) }
        let x = a.minX + 4, w = max(1, a.width - 8)

        // 1. Away from the selection: the arrow lands on the bar's far edge at the button.
        let awayAbove = selectionBelow || !ownsSelection && bar.midY > hostView.bounds.midY
        if awayAbove, occupied.minY - arrow - top >= size.height {
            anchor.frame = CGRect(x: x, y: occupied.minY, width: w, height: occupied.height)
            return (anchor, .down)
        }
        if !awayAbove, bottom - occupied.maxY - arrow >= size.height {
            anchor.frame = CGRect(x: x, y: occupied.minY, width: w, height: occupied.height)
            return (anchor, .up)
        }
        // 2. Against the bar on the selection's side (over the selection, never the bar).
        anchor.frame = CGRect(x: x, y: bar.minY, width: w, height: bar.height)
        let roomUnder = bottom - bar.maxY - arrow, roomOver = bar.minY - arrow - top
        if awayAbove, roomUnder >= size.height { return (anchor, .up) }
        if !awayAbove, roomOver >= size.height { return (anchor, .down) }
        // 3. Beside the bar, at the end nearer the button (the arrow on that end, level with the bar).
        let roomLeft = bar.minX - arrow - 8, roomRight = hostView.bounds.maxX - bar.maxX - arrow - 8
        let nearLeft = a.midX < bar.midX
        let fitsLeft = roomLeft >= size.width, fitsRight = roomRight >= size.width
        if fitsLeft || fitsRight {
            let left = fitsLeft && (nearLeft || !fitsRight)
            anchor.frame = CGRect(x: left ? bar.minX : bar.maxX - 1, y: bar.minY, width: 1, height: bar.height)
            return (anchor, left ? .right : .left)
        }
        // 4. The roomier side against the bar, at the button.
        return (anchor, roomUnder >= roomOver ? .up : .down)
    }

    /// Presents `vc` from an object bar's button, placed by `placeBarPopover`.
    func barPopover(_ vc: UIViewController, from button: UIView) {
        let place = placeBarPopover(from: button, size: vc.preferredContentSize)
        popover(vc, from: place.anchor, arrow: place.arrows)
    }
}
