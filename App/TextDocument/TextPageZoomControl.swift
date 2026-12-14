import UIKit
import NibEditing
import NibTextLayout

/// Page view zoom and scrolling to the caret: pinch at the pointer, Command-scroll and Option-scroll, smart zoom
/// (a two-finger double tap) and View > Zoom In, Zoom Out, Actual Size, Zoom to Fit. The default stays the fit to
/// the width; a page zoomed wider than the text area scrolls sideways in `pageScroller`. The zoom belongs to this editor
/// (its window), never to the document. Pageless text does not zoom. The pinch is the Mac's (pointer first): on the
/// iPad two fingers on text are left as they are.
extension TextDocumentViewController {
    static let pageZoomCommands: [MacMenuBar.Command] = [.zoomIn, .zoomOut, .actualSize, .zoomToFit]
    /// One step of Zoom In and Zoom Out (the whiteboard's).
    static let pageZoomStep: CGFloat = 1.25

    func installPageZoom() {
        textView.scrollsRectItself = { [weak self] rect, animated in
            self?.scrollPageTextToShow(rect, animated: animated) ?? false
        }
        guard InputStyleMode.isPointerFirst else { return }
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pagePinched(_:)))
        pinch.name = "textdoc.pagePinch"
        textHost.addGestureRecognizer(pinch)
        let target = PageZoomTarget(editor: self)
        objc_setAssociatedObject(textHost, &PageZoomTarget.key, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        MacPointerEvents.track(target)
    }

    private var currentPageZoom: TextPageZoom? {
        guard pageView != nil, textHost.bounds.width > 0 else { return nil }
        return TextPageZoom(host: textHost.bounds.size, fitWidth: TextPageView.fitWidth(pageFormat), zoom: pageZoom)
    }

    /// Zooms the pages to `zoom` (times the fit), keeping the text under `point` (the text area's points; nil: its
    /// centre) where it is.
    func setPageZoom(_ zoom: CGFloat, keeping point: CGPoint?) {
        guard let old = currentPageZoom else { return }
        let new = TextPageZoom(host: old.host, fitWidth: old.fitWidth, zoom: zoom)
        guard abs(new.zoom - old.zoom) > 0.0001 else { return }
        let p = point ?? CGPoint(x: old.host.width / 2, y: old.host.height / 2)
        let o = new.offsets(keeping: p, from: old, offsetX: pageScroller.contentOffset.x, textOffsetY: textView.contentOffset.y)
        pageZoom = new.zoom
        let held = textView
        held.holdsScrollToVisible = true
        // UIKit's own scroll to the caret comes in this layout pass or the next turn of the run loop.
        DispatchQueue.main.async { held.holdsScrollToVisible = false }
        view.setNeedsLayout()
        view.layoutIfNeeded()
        pageScroller.contentOffset = CGPoint(x: min(max(o.x, 0), new.maxOffsetX), y: 0)
        let top = -textView.adjustedContentInset.top
        let bottom = max(top, textView.contentSize.height + textView.adjustedContentInset.bottom - textView.bounds.height)
        textView.contentOffset.y = min(max(o.textY, top), bottom)
    }

    @objc private func pagePinched(_ g: UIPinchGestureRecognizer) {
        guard pageView != nil else { return }
        switch g.state {
        case .began:
            pinchStartZoom = pageZoom
        case .changed:
            setPageZoom(pinchStartZoom * g.scale, keeping: g.location(in: textHost))
        default:
            break
        }
    }

    private var pinchStartZoom: CGFloat {
        get { (objc_getAssociatedObject(textHost, &PageZoomTarget.pinchKey) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1 }
        set { objc_setAssociatedObject(textHost, &PageZoomTarget.pinchKey, NSNumber(value: Double(newValue)), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    func runPageZoomCommand(_ command: MacMenuBar.Command) {
        guard let z = currentPageZoom else { return }
        switch command {
        case .zoomIn: setPageZoom(z.zoom * Self.pageZoomStep, keeping: nil)
        case .zoomOut: setPageZoom(z.zoom / Self.pageZoomStep, keeping: nil)
        case .actualSize: setPageZoom(1 / z.base, keeping: nil)  // the paper at 100 %
        case .zoomToFit: setPageZoom(1, keeping: nil)
        default: break
        }
    }

    /// Page view: brings a caret-sized `rect` (text view points) into the part of the text view the keyboard leaves,
    /// with the least scroll, or leaves the text where it is when the rectangle is in view already. False for pageless
    /// text and for rectangles taller than that part (UIKit scrolls those).
    func scrollPageTextToShow(_ rect: CGRect, animated: Bool) -> Bool {
        guard pageView != nil, rect.origin.y.isFinite, rect.height.isFinite, !rect.isNull else { return false }
        let visibleHeight = min(textView.bounds.height, (keyboardTop - textHost.frame.minY) / max(pageScale, 0.01))
        let margin: CGFloat = 8
        guard visibleHeight > rect.height + 2 * margin else { return false }
        let top = textView.contentOffset.y, bottom = top + visibleHeight
        var y = top
        let low = -textView.adjustedContentInset.top
        if rect.minY < top + margin { y = rect.minY - margin } else if rect.maxY > bottom - margin { y = rect.maxY + margin - visibleHeight }
        // The start of the document shows the top of its first page.
        if y < top, textView.selectedRange.location == 0 { y = low }
        guard y != top else { return true }
        let high = max(low, textView.contentSize.height + textView.adjustedContentInset.bottom - textView.bounds.height)
        textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: min(max(y, low), high)), animated: animated)
        return true
    }

    /// A page zoomed wider than the area: the caret the keys or typing moved stays in view sideways (the text view
    /// itself only scrolls up and down). A click's caret is in view already, so nothing moves then.
    func pageScrollerFollowsCaret() {
        guard pageScroller.isScrollEnabled, textView.isFirstResponder, let end = textView.selectedTextRange?.end else { return }
        let caret = textView.caretRect(for: end)
        guard caret.width.isFinite, caret.origin.x.isFinite else { return }
        let r = textView.convert(caret, to: pageScroller).insetBy(dx: -24, dy: 0)
        let visible = CGRect(origin: pageScroller.contentOffset, size: pageScroller.bounds.size)
        guard r.minX < visible.minX || r.maxX > visible.maxX else { return }
        let x = r.minX < visible.minX ? r.minX : r.maxX - visible.width
        let maxX = max(0, pageScroller.contentSize.width - visible.width)
        pageScroller.contentOffset = CGPoint(x: min(max(x, 0), maxX), y: 0)
    }

    fileprivate func pageSmartZoom(at point: CGPoint) {
        guard let z = currentPageZoom else { return }
        setPageZoom(z.smartTarget(paperWidth: CGFloat(PageSetup(pageFormat).paper.w)), keeping: point)
    }

    fileprivate func pagePointerZoom(by factor: CGFloat, at point: CGPoint) {
        setPageZoom(pageZoom * factor, keeping: point)
    }
}

/// The text area as a `MacPointerEvents` surface (Command-scroll, smart zoom) while it shows pages.
private final class PageZoomTarget: PointerZoomTarget {
    nonisolated(unsafe) static var key = 0
    nonisolated(unsafe) static var pinchKey = 0
    weak var editor: TextDocumentViewController?

    init(editor: TextDocumentViewController) { self.editor = editor }

    var pointerView: UIView { editor?.textHost ?? UIView() }
    var acceptsPointerZoom: Bool { editor?.pageView != nil }
    func pointerZoom(by factor: CGFloat, at point: CGPoint) { editor?.pagePointerZoom(by: factor, at: point) }
    func smartZoom(at point: CGPoint) { editor?.pageSmartZoom(at: point) }
    func wheelNotch(delta: CGFloat, at time: TimeInterval) -> Bool { false }
}
