import UIKit
import NibEditing
import NibMarkdown

/// Foldable callouts on the Mac:
/// - `> [!type]-` starts folded and `> [!type]+` open; a click on the chevron after the title folds and unfolds, and
///   the file is never changed (the fold is the view's state).
/// - Folded, only the header shows, in a box closed under it; the chevron points right instead of down.
/// - The motion: the box's height changes over 100 ms on cubic-bezier(0.02, 0.01, 0.47, 1). The lines below the
///   box move with it, up when folding and down when unfolding. The chevron turns over
///   100 ms, ease-in-out.
/// The text stays the note's own: the caret on a callout shows its source (the body included), as before.
enum MarkdownCalloutFold {
    static let duration: TimeInterval = 0.1
    static let curve = (CGPoint(x: 0.02, y: 0.01), CGPoint(x: 0.47, y: 1))
}

extension MarkdownNoteViewController {
    // MARK: State

    /// Whether a callout is folded now; nil when it has no fold marker.
    func calloutFolded(_ block: MDBlock) -> Bool? {
        guard let marker = MarkdownStyler.calloutFold(block, units: document.units) else { return nil }
        return calloutFolds[block.range.location] ?? (marker == .folded)
    }

    /// Text edited: the folds of callouts below move with them; one the edit touches keeps its state only when its
    /// header start did not move.
    func mapCalloutFolds(old: NSRange, newLength: Int) {
        guard !calloutFolds.isEmpty else { return }
        let delta = newLength - old.length
        var out: [Int: Bool] = [:]
        for (start, folded) in calloutFolds {
            if start > old.location + old.length { out[start + delta] = folded } else if start < old.location { out[start] = folded }
        }
        calloutFolds = out
    }

    /// After a styling pass, for a callout drawn as a box: a folded one's body lines collapse and its header closes the
    /// box. Attributes only.
    func layOutCalloutFold(_ s: NSMutableAttributedString, block: MDBlock) {
        guard MarkdownFold.isOn, mode == .livePreview, calloutFolded(block) == true,
              let body = MarkdownStyler.calloutBody(block, units: document.units), NSMaxRange(body) <= s.length,
              s.attribute(.mdCallout, at: block.range.location, effectiveRange: nil) != nil else { return }
        var hidden = MDStyle()
        hidden.syntax = .hiddenLine
        s.setAttributes(styles.attributes(hidden), range: body)
        let header = NSRange(location: block.range.location, length: body.location - block.range.location)
        s.enumerateAttribute(.mdCallout, in: header) { value, r, _ in
            guard var c = MarkdownCallouts.parse(value) else { return }
            c.last = true
            s.addAttribute(.mdCallout, value: MarkdownCallouts.value(c), range: r)
        }
        s.enumerateAttribute(.paragraphStyle, in: header) { value, r, _ in
            guard let p = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
            p.paragraphSpacing = MarkdownCallouts.padding
            s.addAttribute(.paragraphStyle, value: p, range: r)
        }
    }

    // MARK: Chevrons

    /// The chevrons placed again on the next turn of the run loop, after the text's layout (once however often asked).
    func queueCalloutChevrons() {
        guard MarkdownFold.isOn, !calloutChevronsQueued else { return }
        calloutChevronsQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.calloutChevronsQueued = false
            self.layOutCalloutChevrons()
        }
    }

    /// Over the title of each foldable callout drawn as a box: a click there folds and unfolds it, and a
    /// chevron after the title in the callout's colour, down when open, right when folded.
    func layOutCalloutChevrons() {
        guard MarkdownFold.isOn else { return }
        var want: [Int: (CGRect, CGRect, Bool, UIColor)] = [:]
        if mode == .livePreview {
            let storage = textView.textStorage
            for block in document.blocks where block.kind == .callout {
                guard let folded = calloutFolded(block), block.range.location < storage.length,
                      let c = MarkdownCallouts.parse(storage.attribute(.mdCallout, at: block.range.location, effectiveRange: nil))
                else { continue }
                var end = block.range.location
                let u = document.units
                while end < u.count, u[end] != 10, u[end] != 13 { end += 1 }
                guard let a = textView.position(from: textView.beginningOfDocument, offset: block.range.location),
                      let p = textView.position(from: textView.beginningOfDocument, offset: end) else { continue }
                let first = textView.caretRect(for: a), caret = textView.caretRect(for: p)
                guard caret.height > 1 else { continue }
                want[block.range.location] = (first, caret, folded, MarkdownCallouts.color(c.kind))
            }
        }
        for (s, b) in calloutChevrons where want[s] == nil {
            b.removeFromSuperview()
            calloutChevrons[s] = nil
        }
        for (s, (first, caret, folded, color)) in want {
            let b = calloutChevrons[s] ?? makeCalloutChevron()
            calloutChevrons[s] = b
            let side: CGFloat = MarkdownCallouts.calloutEm ?? 16 / 0.77
            let left = min(first.minX, caret.minX)
            // The chevron 0.25 em after the title.
            let gap = MarkdownCallouts.calloutEm.map { $0 * 0.25 } ?? 4 / 0.77
            b.frame = CGRect(x: left, y: caret.minY, width: caret.maxX + gap + side - left, height: caret.height)
            // Bounds and centre, not the frame: its transform (the turn) may be animating.
            b.chevron.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            b.chevron.center = CGPoint(x: b.bounds.width - side / 2, y: caret.height / 2)
            let turn = folded ? CGAffineTransform(rotationAngle: -.pi / 2) : .identity
            if b.chevron.transform != turn { b.chevron.transform = turn }
            b.chevron.tintColor = color
            if b.superview == nil { textView.addSubview(b) }
        }
    }

    private func makeCalloutChevron() -> CalloutFoldControl {
        let b = CalloutFoldControl()
        b.addAction(UIAction { [weak self, weak b] _ in
            guard let self, let b, let start = self.calloutChevrons.first(where: { $0.value === b })?.key else { return }
            self.toggleCalloutFold(start: start)
        }, for: .touchUpInside)
        return b
    }

    // MARK: Fold and unfold

    func toggleCalloutFold(start: Int) {
        guard MarkdownFold.isOn, !loading, let bi = document.blockIndex(at: start),
              case let block = document.blocks[bi], block.range.location == start, let folded = calloutFolded(block)
        else { return }
        let folding = !folded
        let before = boxRect(block)
        let visible = textView.bounds
        // Pictures of how things are now, before the lines collapse or come back. Folding: the box (after a screen
        // update, so the chevrons hidden for it are out of it) and what is below it. Unfolding: what is below it.
        var boxShot: UIView?, belowShot: UIView?
        if let box = before, box.intersects(visible) {
            if folding {
                boxShot = picture(CGRect(x: visible.minX, y: box.minY, width: visible.width, height: box.height), afterUpdates: true)
            }
            let below = CGRect(x: visible.minX, y: box.maxY, width: visible.width, height: max(0, visible.maxY - box.maxY))
            if below.height > 0 { belowShot = picture(below, afterUpdates: false) }
        }
        calloutFolds[start] = folding
        restyle(blocks: [bi], selection: textView.selectedRange)
        textView.layoutIfNeeded()
        let after = boxRect(document.blocks[bi])
        layOutCalloutChevrons()
        layOutFoldChevrons()
        if let b = calloutChevrons[start] {
            // The chevron turns from where it was.
            b.chevron.transform = folding ? .identity : CGAffineTransform(rotationAngle: -.pi / 2)
            textView.bringSubviewToFront(b)
            UIView.animate(withDuration: MarkdownCalloutFold.duration, delay: 0, options: [.curveEaseInOut]) {
                b.chevron.transform = folding ? CGAffineTransform(rotationAngle: -.pi / 2) : .identity
            }
        }
        guard let from = before, let to = after, from.intersects(visible) else { return }
        if folding, let shot = boxShot {
            animateFold(shot: shot, below: belowShot, top: from.minY, fromHeight: from.height, toHeight: to.height,
                        chevron: calloutChevrons[start])
        } else if !folding {
            animateUnfold(below: belowShot, top: from.minY, fromHeight: from.height, toHeight: to.height)
        }
    }

    /// A picture of part of the text view (its own coordinates, inside what shows), without the callout chevrons: the
    /// live chevron turns over it. An image, not a snapshot view: those draw nothing in a hierarchy render.
    private func picture(_ rect: CGRect, afterUpdates: Bool) -> UIView {
        for b in calloutChevrons.values { b.isHidden = true }
        defer { for b in calloutChevrons.values { b.isHidden = false } }
        // The text view is clear (the page colour is behind it): the picture is too, over the page colour.
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let image = UIGraphicsImageRenderer(bounds: rect, format: format).image { _ in
            textView.drawHierarchy(in: textView.bounds, afterScreenUpdates: afterUpdates)
        }
        let v = UIImageView(image: image)
        v.backgroundColor = Self.pageColor
        v.frame = CGRect(origin: .zero, size: rect.size)
        return v
    }

    /// The box's lines in the text view's coordinates: from its first line's layout fragment to its last shown one's.
    private func boxRect(_ block: MDBlock) -> CGRect? {
        guard let tlm = textView.textLayoutManager, let content = tlm.textContentManager,
              let from = content.location(content.documentRange.location, offsetBy: block.range.location),
              let to = content.location(content.documentRange.location, offsetBy: NSMaxRange(block.range)) else { return nil }
        var rect: CGRect?
        tlm.enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { f in
            if f.rangeInElement.location.compare(to) != .orderedAscending { return false }
            if f.layoutFragmentFrame.height > 0.5 { rect = rect.map { $0.union(f.layoutFragmentFrame) } ?? f.layoutFragmentFrame }
            return true
        }
        guard let r = rect else { return nil }
        let inset = textView.textContainerInset
        return CGRect(x: 0, y: r.minY + inset.top, width: textView.bounds.width, height: r.height)
    }

    /// Folding: the old box's picture shrinks to the new height over the text view and the picture of the lines below
    /// it rises with it, then the pictures go. The text is already folded underneath: below the rising
    /// picture it shows as it now is, so nothing appears at the end.
    private func animateFold(shot: UIView, below: UIView?, top: CGFloat, fromHeight: CGFloat, toHeight: CGFloat,
                             chevron: UIView?) {
        let visible = textView.bounds
        let page = UIView(frame: CGRect(x: visible.minX, y: top, width: visible.width, height: max(0, visible.maxY - top)))
        page.isUserInteractionEnabled = false
        let clip = UIView(frame: CGRect(x: 0, y: 0, width: visible.width, height: fromHeight))
        clip.clipsToBounds = true
        shot.frame.origin = .zero
        clip.addSubview(shot)
        if let below {
            below.frame.origin = CGPoint(x: 0, y: fromHeight)
            page.addSubview(below)
        }
        page.addSubview(clip)
        textView.addSubview(page)
        if let chevron { textView.bringSubviewToFront(chevron) }
        let a = UIViewPropertyAnimator(duration: MarkdownCalloutFold.duration, controlPoint1: MarkdownCalloutFold.curve.0,
                                       controlPoint2: MarkdownCalloutFold.curve.1) {
            clip.frame.size.height = toHeight
            below?.frame.origin.y = toHeight
        }
        a.addCompletion { _ in page.removeFromSuperview() }
        a.startAnimation()
    }

    /// Unfolding: the text is open underneath; a page-coloured cover with the old picture of the lines below the box
    /// starts at the folded box's bottom and moves down to the open box's bottom, so the box grows above it and the
    /// lines below move with it. No picture of the new state is needed.
    private func animateUnfold(below: UIView?, top: CGFloat, fromHeight: CGFloat, toHeight: CGFloat) {
        let visible = textView.bounds
        let cover = UIView(frame: CGRect(x: visible.minX, y: top + fromHeight, width: visible.width,
                                         height: max(0, visible.maxY - top - fromHeight) + max(0, toHeight - fromHeight)))
        cover.backgroundColor = Self.pageColor
        cover.isUserInteractionEnabled = false
        if let below {
            below.frame.origin = .zero
            cover.addSubview(below)
        }
        textView.addSubview(cover)
        let a = UIViewPropertyAnimator(duration: MarkdownCalloutFold.duration, controlPoint1: MarkdownCalloutFold.curve.0,
                                       controlPoint2: MarkdownCalloutFold.curve.1) {
            cover.frame.origin.y = top + toHeight
        }
        a.addCompletion { _ in cover.removeFromSuperview() }
        a.startAnimation()
    }
}

/// The title of a foldable callout: a click folds or unfolds it. Clear but for the chevron at its right end.
final class CalloutFoldControl: UIControl {
    let chevron = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let config = UIImage.SymbolConfiguration(pointSize: 10 / 0.77, weight: .semibold)
        chevron.image = UIImage(systemName: "chevron.down", withConfiguration: config)
        chevron.contentMode = .center
        chevron.isUserInteractionEnabled = false
        addSubview(chevron)
        isAccessibilityElement = true
        accessibilityLabel = "Fold Callout"
        accessibilityTraits = .button
        // Hover (the Mac): a circle on the chevron, as the fold chevrons beside headings.
        PointerChrome.install(on: self, tooltip: "Fold Callout", shape: .circle(diameter: MarkdownFold.chevronBox))
    }

    required init?(coder: NSCoder) { fatalError() }
}
