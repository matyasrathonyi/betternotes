import UIKit

extension UIScrollView {
    /// The vertical offset that shows `rect` (content coordinates) between the top and the bottom inset: the current
    /// one when it shows already, otherwise the nearest that does, within the content. Nil when the view has no room
    /// between its insets. (Markdown notes' and text documents' own scroll to the caret on the iPhone.)
    func offsetShowing(_ rect: CGRect) -> CGFloat? {
        guard !rect.isNull, rect.minY.isFinite, rect.maxY.isFinite else { return nil }
        let inset = adjustedContentInset
        let room = bounds.height - inset.top - inset.bottom
        guard room > 0 else { return nil }
        var y = contentOffset.y
        if rect.minY < y + inset.top {
            y = rect.minY - inset.top
        } else if rect.maxY > y + bounds.height - inset.bottom {
            y = rect.maxY - bounds.height + inset.bottom
        }
        let lowest = -inset.top
        let highest = max(lowest, contentSize.height + inset.bottom - bounds.height)
        return min(max(y, lowest), highest)
    }

    /// Scrolls down just far enough that `rect` shows above the bottom inset (the keyboard and the row over it);
    /// never up. On the iPhone, after Returns near the keyboard, UIKit's own scroll to the caret stopped short in
    /// text documents and Markdown notes and left the caret's line half or wholly under the keyboard.
    func scrollDownToShow(_ rect: CGRect) {
        guard let y = offsetShowing(rect), y > contentOffset.y + 0.5 else { return }
        setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: false)
    }
}
