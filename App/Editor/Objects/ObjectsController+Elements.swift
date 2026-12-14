import UIKit

/// The Element tool: the
/// Elements popover under the toolbar button, putting an element on the page as an image (selected,
/// tool back to Lasso), and the lasso's Create Element.
extension ObjectsController {
    func showElements(from anchor: UIView) {
        // Toggle (as Images): a second tap on the button closes the card. Without this, a tap that
        // UIKit's outside dismiss let through to the button presented the card again.
        guard !isBlocked, !isSuspended, !PopoverToggle.closesInstead(from: anchor) else { return }
        let page = ElementsPage(insert: { [weak self] ref in self?.insertElement(ref) },
                                insertGIF: { [weak self] data in self?.insertImage(data: data, ext: "gif", actionName: "Add GIF") })
        page.onClose = { [weak self] in self?.elementsShown?(false) }
        // Elements has no sub-bar. The Text,
        // Shapes or Sticky Note mode before it ends, so its sub-bar goes, and the card hangs from the
        // Elements button, over where the sub-bar was, not under it.
        // The old sub-bar slides behind the toolbar first, then the card grows (the bar retracts
        // in about 200 ms before the card).
        let retracts = [textSubBar, shapeSubBar, stickySubBar].contains { !$0.isHidden }
        leaveTextMode()
        elementsShown?(true)
        let present = { [weak self, weak anchor] in
            guard let self, let anchor, anchor.window != nil else { return }
            host.present(PopoverPage.popover(page, from: anchor, style: anchor.traitCollection.userInterfaceStyle, arrows: .up,
                                             clearsSubBar: false))
        }
        if retracts, !UIAccessibility.isReduceMotionEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + SubBarDock.outDuration, execute: present)
        } else {
            present()
        }
    }

    func insertElement(_ ref: ElementLibrary.Ref) {
        guard let a = ElementLibrary.shared.asset(ref) else { return host.showError("Betternotes could not read that element.") }
        ElementLibrary.shared.noteUsed(ref)
        insertImage(data: a.data, ext: a.ext, size: a.size, actionName: "Add Element")
    }

    /// Lasso More > Create Element: the selected ink and objects become an element (a transparent
    /// picture at 3x) in My Elements and Recents.
    func createElement() {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID),
              let png = selectionImage(sel, page: session.pages[i], scale: 3, opaque: false)?.pngData() else { return }
        do {
            try ElementLibrary.shared.add(png: png)
        } catch {
            host.showError("Betternotes could not save the element.")
        }
    }
}
