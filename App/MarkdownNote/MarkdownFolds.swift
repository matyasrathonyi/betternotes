import UIKit
import NibEditing
import NibMarkdown

/// Folding headings and indented lines in a Markdown note on the Mac: pointing at a foldable line shows a grey
/// down-chevron in the margin at once (no fade); a click folds at once (no animation): the lines below go
/// (`MarkdownFolding`), the chevron turns right in the accent colour and stays, and a light grey "…" follows the line.
/// Another click unfolds. Folds are the view's state: the file is never changed. The caret steps over folded lines.
enum MarkdownFold {
    @MainActor static let isOn = InputStyleMode.isPointerFirst
    /// The chevron's box left of the text, and the gap between them (15 pt box, 10 pt glyph).
    static let chevronBox: CGFloat = 15 / 0.77
    static let chevronGap: CGFloat = 2
}

extension NSAttributedString.Key {
    /// On a folded line's last character: `MarkdownLayoutFragment` draws a "…" after it.
    nonisolated static let mdFoldEnd = NSAttributedString.Key("nib.md.foldEnd")
}

extension MarkdownNoteViewController {
    // MARK: State

    /// A note opened or reloaded: nothing folded.
    func clearFolds() {
        foldRanges = []
        foldHidden = []
        hoverFoldLine = nil
        for b in foldChevrons.values { b.removeFromSuperview() }
        foldChevrons = [:]
        calloutFolds = [:]
        for b in calloutChevrons.values { b.removeFromSuperview() }
        calloutChevrons = [:]
    }

    /// The folded lines' starts: the line above each fold's hidden lines.
    var foldedStarts: [Int] { foldRanges.compactMap { foldedLine($0) } }

    private func foldedLine(_ r: NSRange) -> Int? {
        let u = document.units
        guard r.location > 0, r.location <= u.count else { return nil }
        // Back over the folded line's line break (CR LF counts once), then to the line's start.
        var i = r.location - 1
        if i > 0, u[i] == 10, u[i - 1] == 13 { i -= 1 }
        while i > 0, u[i - 1] != 10, u[i - 1] != 13 { i -= 1 }
        return i
    }

    /// Folds and unfolds the line that starts at `start`.
    func toggleFold(line start: Int) {
        guard MarkdownFold.isOn, !loading else { return }
        let before = foldHidden
        if let i = foldRanges.firstIndex(where: { foldedLine($0) == start }) {
            foldRanges.remove(at: i)
        } else {
            guard let r = MarkdownFolding.hiddenRange(document, line: start) else { return }
            foldRanges.append(r)
        }
        foldHidden = Self.merged(foldRanges)
        restyleFolds(before + foldHidden + [NSRange(location: start, length: 0)])
        // The caret never stays on a folded line: from the folded line's end on (as after a move up onto it).
        skipFoldedCaret(from: Int.max)
        layOutFoldChevrons()
    }

    static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var out: [NSRange] = []
        for r in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = out.last, r.location <= NSMaxRange(last) {
                out[out.count - 1] = NSUnionRange(last, r)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// The blocks over `ranges` styled again (what folding hid or showed, and folded lines' "…").
    func restyleFolds(_ ranges: [NSRange]) {
        guard !ranges.isEmpty else { return }
        var blocks = Set<Int>()
        for r in ranges {
            guard let a = document.blockIndex(at: min(r.location, max(0, document.length - 1))) else { continue }
            var b = a
            while b + 1 < document.blocks.count, document.blocks[b + 1].range.location < NSMaxRange(r) { b += 1 }
            blocks.formUnion(a...b)
        }
        restyle(blocks: Array(blocks), selection: mode == .livePreview ? textView.selectedRange : nil)
        layOutFoldChevrons()
    }

    /// Text edited: each fold keeps the lines it hid:
    /// an edit above moves it, one below leaves it, one inside it changes it; a Return at the folded line's end moves
    /// the fold to the new line; an edit across its edges, one that joins the folded line to it, or a Backspace on the line below opens it. Nothing is
    /// worked out again (a heading below that stops being one does not make the fold longer). Returns the ranges to
    /// style again when a fold opened (nil: the edit's own restyle covers it).
    func mapFolds(old: NSRange, newLength: Int) -> [NSRange]? {
        guard !foldRanges.isEmpty else { return nil }
        let delta = newLength - old.length
        var opened: [NSRange] = []
        foldRanges = foldRanges.compactMap { r -> NSRange? in
            let end = NSMaxRange(r)
            if old.location >= end { return r }
            // Inside it; a deletion of its last line break (Backspace on the line below) opens it.
            if old.location >= r.location, NSMaxRange(old) <= end, !(old.length > 0 && NSMaxRange(old) == end) {
                return NSRange(location: r.location, length: r.length + delta)
            }
            // Above it: a deletion that takes the folded line's line break joins the hidden lines to it.
            if NSMaxRange(old) <= r.location, !(old.length > 0 && NSMaxRange(old) == r.location) {
                return NSRange(location: r.location + delta, length: r.length)
            }
            opened.append(r)
            return nil
        }
        foldHidden = Self.merged(foldRanges)
        DispatchQueue.main.async { [weak self] in self?.layOutFoldChevrons() }
        return opened.isEmpty ? nil : opened.map { NSRange(location: min($0.location, old.location), length: $0.length + max(0, delta)) }
    }

    /// After a styling pass over `span`: the folded lines' hidden lines and "…" marks there.
    func layOutFolds(_ s: NSMutableAttributedString, in span: NSRange) {
        guard MarkdownFold.isOn, !foldedStarts.isEmpty else { return }
        var hidden = MDStyle()
        hidden.syntax = .hiddenLine
        let attributes = styles.attributes(hidden)
        for r in foldHidden {
            let i = NSIntersectionRange(r, span)
            if i.length > 0, NSMaxRange(i) <= s.length { s.setAttributes(attributes, range: i) }
        }
        let ns = s.string as NSString
        for start in foldedStarts where start < ns.length {
            guard !foldHidden.contains(where: { NSLocationInRange(start, $0) }) else { continue }
            var end = start
            while end < ns.length, ![10, 13].contains(ns.character(at: end)) { end += 1 }
            // An empty folded line (a Return at a folded line's end): the mark on its line break.
            let at = end > start ? end - 1 : end
            guard at < ns.length, NSLocationInRange(at, span) else { continue }
            s.addAttribute(.mdFoldEnd, value: true, range: NSRange(location: at, length: 1))
        }
    }

    /// A caret on a folded (hidden) line goes on to the next shown line when it came from above, else back to the end
    /// of the folded line. True when it moved.
    @discardableResult
    func skipFoldedCaret(from previous: Int) -> Bool {
        let sel = textView.selectedRange
        let units = document.units
        guard MarkdownFold.isOn, sel.length == 0, let r = foldHidden.first(where: {
            NSLocationInRange(sel.location, $0) || sel.location == units.count && NSMaxRange($0) == units.count && $0.length > 0
        }) else { return false }
        // The folded line's end: before the terminator of the line above the hidden ones.
        var lineEnd = max(0, r.location - 1)
        if lineEnd > 0, units[lineEnd] == 10, units[lineEnd - 1] == 13 { lineEnd -= 1 }
        let down = previous < r.location && NSMaxRange(r) < units.count
        let target = down ? NSMaxRange(r) : lineEnd
        guard target != sel.location else { return false }
        textView.selectedRange = NSRange(location: target, length: 0)
        return true
    }

    // MARK: Chevrons

    func installFoldHover() {
        guard MarkdownFold.isOn else { return }
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(foldHover(_:)))
        textView.addGestureRecognizer(hover)
    }

    @objc func foldHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            let p = g.location(in: textView)
            let start = lineStart(atY: p.y)
            if start != hoverFoldLine {
                hoverFoldLine = start
                layOutFoldChevrons()
            }
        default:
            if hoverFoldLine != nil {
                hoverFoldLine = nil
                layOutFoldChevrons()
            }
        }
    }

    private func lineStart(atY y: CGFloat) -> Int? {
        let x = textView.textContainerInset.left + 2
        guard let pos = textView.closestPosition(to: CGPoint(x: x, y: y)) else { return nil }
        let o = textView.offset(from: textView.beginningOfDocument, to: pos)
        let ns = textView.textStorage.string as NSString
        guard o <= ns.length else { return nil }
        let start = ns.lineRange(for: NSRange(location: min(o, max(0, ns.length - 1)), length: 0)).location
        guard let r = lineRect(start), y >= r.minY - 2, y <= r.maxY + 2 else { return nil }
        return start
    }

    private func lineRect(_ start: Int) -> CGRect? {
        guard let a = textView.position(from: textView.beginningOfDocument, offset: start) else { return nil }
        let caret = textView.caretRect(for: a)
        guard caret.height > 1 else { return nil }
        return caret
    }

    /// Accent right-chevrons beside folded lines, a grey down-chevron beside the foldable line under the pointer.
    func layOutFoldChevrons() {
        guard MarkdownFold.isOn else { return }
        var want: [Int: Bool] = [:]  // line start: folded
        for s in foldedStarts where !foldHidden.contains(where: { NSLocationInRange(s, $0) }) { want[s] = true }
        if let h = hoverFoldLine, want[h] == nil, !foldHidden.contains(where: { NSLocationInRange(h, $0) }),
           MarkdownFolding.foldable(document, line: h) {
            want[h] = false
        }
        for (s, b) in foldChevrons where want[s] == nil {
            // Revealed on hover (rule 13): it fades out on the rule set's timing instead of vanishing.
            foldChevrons[s] = nil
            UIView.animate(withDuration: HoverShape.fadeOut, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: { b.alpha = 0 }, completion: { _ in if b.alpha == 0 { b.removeFromSuperview() } })
        }
        for (s, folded) in want {
            // Upright on the line's text: the caret's box at the line's end (a hidden marker at its start has a tiny one).
            guard let caret = lineRect(lineEnd(s)), let text = lineRect(firstShown(s)) else { continue }
            let b = foldChevrons[s] ?? makeChevron(line: s)
            foldChevrons[s] = b
            let config = UIImage.SymbolConfiguration(pointSize: 10 / 0.77, weight: .semibold)
            b.setImage(UIImage(systemName: folded ? "chevron.right" : "chevron.down", withConfiguration: config), for: .normal)
            b.tintColor = folded ? textView.tintColor : UIColor.label.withAlphaComponent(0.33)
            let box = MarkdownFold.chevronBox
            b.frame = CGRect(x: max(0, text.minX - box - MarkdownFold.chevronGap),
                             y: caret.midY - box / 2, width: box, height: box)
            b.accessibilityLabel = folded ? "Unfold" : "Fold"
            b.toolTip = folded ? "Unfold" : "Fold"
            if b.superview == nil {
                textView.addSubview(b)
                // A folded line's chevron is always there; the hovered line's fades in.
                if !folded { b.alpha = 0; PointerChrome.fade(b, in: true) }
            }
        }
    }

    private func lineEnd(_ start: Int) -> Int {
        let u = document.units
        var i = start
        while i < u.count, u[i] != 10, u[i] != 13 { i += 1 }
        return i
    }

    /// The line's first character that is not a space (a nested item's bullet): the chevron stands left of it.
    private func firstShown(_ start: Int) -> Int {
        let u = document.units
        var i = start
        while i < u.count, u[i] == 32 || u[i] == 9 { i += 1 }
        return i < u.count && u[i] != 10 && u[i] != 13 ? i : start
    }

    private func makeChevron(line start: Int) -> UIButton {
        let b = UIButton(type: .custom)
        b.accessibilityLabel = "Fold"
        // Hover on the chevron itself: a circle as wide as its box.
        PointerChrome.install(on: b, shape: .circle(diameter: MarkdownFold.chevronBox))
        b.addAction(UIAction { [weak self] _ in self?.toggleFold(line: start) }, for: .primaryActionTriggered)
        return b
    }
}
