import CoreGraphics
import Foundation

/// The height of a panel that hangs from its button and ends at its content (the editor's More panel, the board's
/// panels: `PanelController` in the app). Three places size it: `present` (the page's largest height), the fit after
/// every layout, and the shrink when the card is taller than the room under its button. They must agree on one
/// height, or each undoes the other on every layout.
///
/// A past crash: with the button so low that the room under it was negative, `present` gave the page
/// a negative largest height, the fit kept that, its child size was raised to 60, and the shrink set the negative
/// room again. The popover flipped between the two sizes inside its own layout until the stack ran out. Here the
/// room never counts for less than `minimumHeight`, so every rule lands on the same height in one pass.
public enum PanelFit {
    /// The shortest a fitted panel gets from the room under its button (a smaller room: the panel keeps this height
    /// and UIKit places it where it fits).
    public static let minimumHeight: CGFloat = 120

    /// The tallest a panel may be with `room` under its button: the room in whole points, never under the minimum.
    public static func limit(room: CGFloat) -> CGFloat {
        max(minimumHeight, floor(room))
    }

    /// The page's largest height once it opens under its button (`present`): its own, no taller than the room.
    public static func maxHeight(page: CGFloat, room: CGFloat) -> CGFloat {
        min(page, max(minimumHeight, room))
    }

    /// The fitted height: the content in whole points, no taller than the room, the learned cap or the page's
    /// largest height, and not under the minimum unless the page itself is smaller.
    public static func height(content: CGFloat, maxHeight: CGFloat, room: CGFloat?, cap: CGFloat?) -> CGFloat {
        var h = ceil(content)
        if let room { h = min(h, limit(room: room)) }
        if let cap { h = min(h, cap) }
        return min(maxHeight, max(h, minimumHeight))
    }

    /// The height a card of `height` must shrink to with `room` under its button, or nil when it fits. A fitted
    /// height (`height(content:...)`) never needs one.
    public static func shrinkTarget(height: CGFloat, room: CGFloat) -> CGFloat? {
        let l = limit(room: room)
        return height > l + 0.5 ? l : nil
    }
}
