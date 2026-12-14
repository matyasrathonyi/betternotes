import UIKit

/// Nothing that opens from the top toolbar may cut
/// through the live sub-bar under it: a popover anchored in the toolbar whose surface would
/// cross the visible sub-bar is anchored at the sub-bar's bottom instead. A system alert that lands on
/// the sub-bar (the ruler's angle alert, placed by UIKit above the keyboard) fades it out while it is up.
@MainActor
enum SubBarClearance {
    /// The floating sub-bars (the notebook's and the whiteboard's), one per editor.
    private static let bars = NSHashTable<UIView>.weakObjects()

    static func register(_ bar: UIView) { bars.add(bar) }

    /// The sub-bar showing in `view`'s window, if any.
    static func visibleBar(near view: UIView) -> UIView? {
        allVisible(near: view).first
    }

    /// The sub-bar when it hangs under the tool row (docked at the top, horizontal). Bars
    /// docked at the bottom or the sides are not in the way of toolbar panels, which may cover them.
    static func barUnderToolRow(near view: UIView, rowBottom: CGFloat? = nil) -> UIView? {
        guard let window = view.window else { return nil }
        return allVisible(near: view).first { bar in
            let b = bar.convert(bar.bounds, to: window)
            guard b.width > b.height else { return false }
            if let rowBottom { return b.minY < rowBottom + 24 }
            return b.midY < window.bounds.midY
        }
    }

    private static func allVisible(near view: UIView) -> [UIView] {
        guard let window = view.window else { return [] }
        return bars.allObjects.filter {
            // A bar sliding in counts as shown; one faded out under an alert does not.
            $0.window === window && !$0.isHidden && $0.alpha > 0.01 && $0.bounds.height > 0
                && ($0.mask == nil || $0.mask?.tag == SubBarDock.slideMaskTag)
        }
    }

    /// The rect (in `anchor`'s coordinates) to anchor a downward popover `width` wide at, so it opens
    /// under the sub-bar; nil when the anchor is not above the sub-bar or the popover would not reach it.
    static func sourceRect(for anchor: UIView, popoverWidth width: CGFloat) -> CGRect? {
        guard let window = anchor.window else { return nil }
        let a = anchor.convert(anchor.bounds, to: window)
        guard let bar = barUnderToolRow(near: anchor, rowBottom: a.maxY), !anchor.isDescendant(of: bar) else { return nil }
        let b = bar.convert(bar.bounds, to: window)
        guard a.maxY <= b.minY + 1 else { return nil }
        // Where UIKit puts the surface: centred under the anchor, kept 10 pt inside the window.
        let margin: CGFloat = 10
        let minX = max(margin, min(a.midX - width / 2, window.bounds.width - margin - width))
        guard minX < b.maxX + 8, minX + width > b.minX - 8 else { return nil }
        var r = anchor.bounds
        // The arrow's tip 4 pt under the sub-bar, so it does not read as coming from the sub-bar.
        r.size.height += b.maxY - a.maxY + 4
        return r
    }

    /// Anchors `popover` under the sub-bar when its surface would cross it (arrows that allow `.up`).
    static func apply(to popover: UIPopoverPresentationController?, anchor: UIView, popoverWidth: CGFloat) {
        guard let popover, popover.permittedArrowDirections.contains(.up),
              let r = sourceRect(for: anchor, popoverWidth: popoverWidth) else { return }
        popover.sourceRect = r
        popover.permittedArrowDirections = .up
    }

    /// Fades the sub-bar in `view`'s window out (a mask, so the bar's own hide state and alpha stay
    /// untouched) until the returned closure runs.
    static func fadeOut(near view: UIView) -> () -> Void {
        guard let bar = visibleBar(near: view) else { return {} }
        let mask = UIView(frame: bar.bounds)
        mask.backgroundColor = .black
        mask.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bar.mask = mask
        NibMotion.animate(NibMotion.panel, animations: { mask.alpha = 0 })
        return { [weak bar, weak mask] in
            guard let bar, let mask, bar.mask === mask else { return }
            NibMotion.animate(NibMotion.panel, animations: { mask.alpha = 1 }) { _ in
                if bar.mask === mask { bar.mask = nil }
            }
        }
    }
}
