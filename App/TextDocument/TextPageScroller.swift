import UIKit

/// Mac page view: the text's vertical scroller, which keeps working after zooming.
///
/// In page view the text view keeps the paper's width in its own points and `textScaler`'s transform scales it
/// (`TextDocumentViewController.placeTextView`). Its own scroll indicator is scaled with it: drawn 1.5 to 3 times too
/// wide, its track shortened by the scaled insets until it had no height left (from about 240 %), and with the page
/// wider than the area it sat past the area's right edge. This scroll view has no content of its own: it is a strip
/// at the area's right edge, unscaled, whose only visible part is its vertical scroller. Its content height and offset
/// are the text view's times the page scale, both ways (`sync`, `scrollViewDidScroll`), so the thumb has the size and
/// place of the visible part of the pages, drags them and pages on a click in its track, at the system's normal size
/// at every zoom. The text view stays the scroll view of the text (wheel, keys, caret, TextKit's viewport); its own
/// vertical indicator is off while this one shows.
///
/// Catalyst's scroll view handles its scroller itself (a hit test there lands on the scroll view, not on a scroller
/// view), so the strip takes a press over its whole width; over the paper (a page zoomed wider than the area) only
/// while the scroller shows (`MacScrollerShown`), so the caret and selection still reach the text's right edge.
///
/// Pointer-first (Mac) page view only. Pageless text and the iPad keep the text view's own indicator.
final class TextPageScroller: UIScrollView, UIScrollViewDelegate {
    /// The strip's width: the system scroller's (15) and a point of air.
    static let width: CGFloat = MacScrollerShown.strip

    private weak var text: UITextView?
    private var scale: CGFloat = 1
    /// Set while the text's offset or size is copied here, so the copy does not scroll the text back.
    private var syncing = false
    private var sizeWatch: NSKeyValueObservation?
    private var lastFlash: CFTimeInterval = 0
    /// When the strip last scrolled or followed the text (an overlay scroller shows for a moment after).
    private var lastScroll: CFTimeInterval = 0
    /// Whether a point of the strip lies over the paper (set by the editor).
    var isOverPaper: ((CGPoint) -> Bool)?

    init() {
        super.init(frame: .zero)
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = true
        bounces = false
        alwaysBounceVertical = false
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        delaysContentTouches = false
        backgroundColor = .clear
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        accessibilityIdentifier = "textdoc.pageVScroller"
        isHidden = true
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The text view whose scrolling this scroller shows.
    func attach(to text: UITextView) {
        self.text = text
        // The text's height changes while typing and as TextKit measures further pages.
        sizeWatch = text.observe(\.contentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.sync() }
        }
    }

    /// Shows the scroller at the right edge of an area of `host` size for text scaled by `scale`, or hides it and gives
    /// the text view its own indicator back. `bottomReserve`: room left at the bottom (the sideways scroller's).
    func place(host: CGSize, scale: CGFloat, bottomReserve: CGFloat, active: Bool) {
        if isHidden == active { isHidden = !active }
        if let text, text.showsVerticalScrollIndicator == active { text.showsVerticalScrollIndicator = !active }
        guard active else { return }
        let frame = CGRect(x: host.width - Self.width, y: 0, width: Self.width, height: host.height)
        if self.frame != frame { self.frame = frame }
        if verticalScrollIndicatorInsets.bottom != bottomReserve { verticalScrollIndicatorInsets.bottom = bottomReserve }
        self.scale = scale
        sync()
    }

    /// Copies the text's scroll height and offset (times the page scale).
    func sync() {
        guard !isHidden, let text, bounds.height > 0 else { return }
        let inset = text.adjustedContentInset
        let height = max((text.contentSize.height + inset.top + inset.bottom) * scale, bounds.height)
        syncing = true
        defer { syncing = false }
        let size = CGSize(width: bounds.width, height: height)
        if contentSize != size { contentSize = size }
        let y = min(max(0, (text.contentOffset.y + inset.top) * scale), height - bounds.height)
        if abs(contentOffset.y - y) > 0.25 {
            contentOffset = CGPoint(x: 0, y: y)
            lastScroll = CACurrentMediaTime()
        }
    }

    /// The text scrolled (wheel, keys, the caret): the thumb follows and shows, as the text's own one would.
    func textScrolled() {
        guard !isHidden, !syncing else { return }
        sync()
        guard !isDragging, !isTracking else { return }
        let now = CACurrentMediaTime()
        if now - lastFlash > 0.3 {
            lastFlash = now
            flashScrollIndicators()
        }
    }

    /// The thumb was dragged or the track clicked: the text scrolls there.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !syncing, let text, scale > 0 else { return }
        lastScroll = CACurrentMediaTime()
        let inset = text.adjustedContentInset
        let top = -inset.top
        let bottom = max(top, text.contentSize.height + inset.bottom - text.bounds.height)
        let y = min(max(contentOffset.y / scale - inset.top, top), bottom)
        syncing = true
        defer { syncing = false }
        if abs(text.contentOffset.y - y) > 0.01 { text.contentOffset.y = y }
    }


    /// A press over the paper goes to the text while the scroller is hidden; hover and wheel always reach the strip.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.type == .touches, !MacScrollerShown.shows(lastScroll: lastScroll), isOverPaper?(point) == true {
            return nil
        }
        return super.hitTest(point, with: event)
    }
}

/// Mac: whether a scroller of the app's own strips (`TextPageScroller`, the notebook's in `PageStackView`) shows, so
/// a press on its strip over content is the scroller's. Shown: scroll bars set to Always in System Settings, or a
/// scroll in the last moment (an overlay scroller fades about a second after). "Automatic" with a mouse also shows
/// them all the time; that is not readable here, so over content the strip then waits for a scroll.
enum MacScrollerShown {
    /// The system scroller's width (15) and a point of air.
    static let strip: CGFloat = 16
    static let afterScroll: CFTimeInterval = 1.5

    static func shows(lastScroll: CFTimeInterval) -> Bool {
        CACurrentMediaTime() - lastScroll < afterScroll
            || UserDefaults.standard.string(forKey: "AppleShowScrollBars") == "Always"
    }
}
