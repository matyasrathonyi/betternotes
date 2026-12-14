import UIKit
import NibEditing

/// Page view sharpness (`TextPageRaster`): gives the layers under a scaled text view the screen's scale times the page
/// scale, so text, placeholders, tables, images, page bands and marks are drawn at the screen's pixels at every zoom.
/// The text view's own point size is untouched (the paper's width, so lines break as the paginator measured them);
/// only how many pixels each layer draws changes.
///
/// TextKit 2 makes and reuses its fragment views while it lays out (scrolling, typing), so the walk runs after every
/// layout pass of a text view that has a page scale (`SpellMarkTextView.pageRasterScale`, `BandTextView`), and again
/// when the screen's scale changes (a window moved to another display). A layer already at its scale costs one
/// comparison; at 100 % on the screen the walk is skipped once every layer is back at the screen's scale.
@MainActor
enum TextPageRasterWalk {
    /// DEBUG `-NibPageRasterOld YES`: layers keep UIKit's scale, the older behaviour (before and after captures).
    static let off: Bool = {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "NibPageRasterOld")
        #else
        false
        #endif
    }()

    /// The screen's scale for `view` (its trait; the main screen's before it is in a window).
    static func displayScale(_ view: UIView) -> CGFloat {
        let s = view.traitCollection.displayScale
        return s > 0 ? s : (view.window?.screen.scale ?? 2)
    }

    /// Gives every drawing layer under `root` (itself included) the scale for `page`. Returns the number of layers
    /// that changed.
    /// Page sheets (with their header and footer) more than one screen from the visible part keep the screen's
    /// scale: there is one per page, so a long document at the largest zoom would hold every page's bands
    /// magnified.
    @discardableResult
    static func apply(to root: UIView, page: CGFloat) -> Int {
        guard !off else { return 0 }
        let display = displayScale(root)
        var changed = 0
        let b = root.bounds
        let near = b.insetBy(dx: -b.width, dy: -b.height)
        visit(root.layer, display: display, page: page, root: root, near: near, changed: &changed)
        return changed
    }

    private static func visit(_ layer: CALayer, display: CGFloat, page: CGFloat, root: UIView, near: CGRect,
                              changed: inout Int) {
        var page = page
        if page != 1, let sheet = layer.delegate as? PageSheetView,
           !sheet.convert(sheet.bounds, to: root).intersects(near) {
            page = 1
        }
        if let view = layer.delegate as? UIView {
            // An image view's contents are its image at the image's own scale; a scale of ours would resize it.
            if !(view is UIImageView) {
                let target = TextPageRaster.contentsScale(display: display, page: page, size: layer.bounds.size)
                if TextPageRaster.differs(view.contentScaleFactor, target) {
                    view.contentScaleFactor = target
                    view.setNeedsDisplay()
                    changed += 1
                }
            }
            // A table cell's or column's own text view walks itself when it lays out (new fragments while typing).
            if let nested = view as? SpellMarkTextView, nested.pageRasterScale != page {
                nested.pageRasterScale = page
            }
        } else if layer is CAShapeLayer || layer is CATextLayer {
            // Layers drawn from a path or a string (marks, outlines): the same scale.
            let target = TextPageRaster.contentsScale(display: display, page: page, size: layer.bounds.size)
            if TextPageRaster.differs(layer.contentsScale, target) {
                layer.contentsScale = target
                layer.setNeedsDisplay()
                changed += 1
            }
        }
        guard let subs = layer.sublayers else { return }
        for s in subs { visit(s, display: display, page: page, root: root, near: near, changed: &changed) }
    }
}

/// A text view under the page view's scale keeps its layers at the screen's pixels (`TextPageRasterWalk`).
@MainActor
final class PageRasterState {
    /// The page scale the text view is shown at; nil: not in a page view (or 100 %).
    var scale: CGFloat?
    /// The page and screen scales of the last walk; nil before the first one (every layer is UIKit's own then).
    private var applied: (page: CGFloat, display: CGFloat)?
    private var watchesDisplay = false

    /// After a layout pass of `view`: walks it when a page scale is set, or once more to bring the layers back after
    /// one was taken away.
    func didLayout(_ view: UIView) {
        let page = scale ?? 1
        let display = TextPageRasterWalk.displayScale(view)
        // At 100 % nothing to do until a walk has touched the layers; after that, walks while the text view is
        // magnified or shrunk (views made and reused while scrolling and typing), and once more when it comes back to
        // 100 % or the screen's scale changes (a scale set by hand is not UIKit's to update).
        if page == 1, applied == nil || (applied?.page == 1 && applied?.display == display) { return }
        if !watchesDisplay {
            watchesDisplay = true
            // A window moved to a screen of another scale: lay out (and walk) again.
            view.registerForTraitChanges([UITraitDisplayScale.self]) { (v: UIView, _: UITraitCollection) in v.setNeedsLayout() }
        }
        TextPageRasterWalk.apply(to: view, page: page)
        applied = (page, display)
    }
}
