#if DEBUG
import CoreText
import UIKit
import NibTextLayout

/// DEBUG checks for the page view:
/// - `textdoc.pagemode` (an accessibility label): "pages" or "pageless", the mode the open document shows.
/// - `textdoc.pagecheck` (an accessibility label): `PageViewCheck`'s report against the paginator after every pass, and
///   how long the pass took.
/// - `-NibTextPageOverlay YES`: the paginator's blocks drawn over the editor, a red outline per slice and a blue line at
///   each text block's first baseline, so a screenshot shows where the editor and the paginator differ.
/// - `-NibTextShotPages 1,20,33`: scrolls to each page in turn, 6 s apart, and names it in `textdoc.pageshot`
///   ("page 20"), so a UI test can take a screenshot of each.
extension TextDocumentViewController {
    private static var checkLabels: [ObjectIdentifier: UILabel] = [:]
    private static var overlays: [ObjectIdentifier: CAShapeLayer] = [:]
    private static var baselines: [ObjectIdentifier: CAShapeLayer] = [:]
    private static var shotsStarted = Set<ObjectIdentifier>()
    private static var probeTimers = Set<ObjectIdentifier>()

    private func probe(_ id: String) -> UILabel {
        let key = ObjectIdentifier(self)
        if let l = Self.checkLabels[key], l.accessibilityIdentifier == id { return l }
        if let l = view.subviews.first(where: { $0.accessibilityIdentifier == id }) as? UILabel { return l }
        let l = UILabel(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
        l.alpha = 0.02
        l.isAccessibilityElement = true
        l.accessibilityIdentifier = id
        view.addSubview(l)
        if id == "textdoc.pagecheck" { Self.checkLabels[key] = l }
        return l
    }

    func pageViewDebugApplied() {
        guard let pageView, let report = pageView.check() else { return }
        let t = pageView.lastTimes
        var detail = ""
        if let i = report.lineBreakExamples.first, let result = pageView.result, i < result.layout.blocks.count {
            let paragraphs = visibleBlocks().paragraphs
            let mine = i < paragraphs.count ? pageView.measure(paragraphs[i])?.lineStarts ?? [] : []
            detail = " firstLineBreakMismatch block \(i) editor \(mine) paginator \(result.layout.blocks[i].lineRanges.map(\.lowerBound))"
        }
        // The faces in play on this OS: the editor's heading face against Core Text's emphasized system face, which
        // the paginator once used for headings.
        let emphasized = CTFontCreateUIFontForLanguage(.emphasizedSystem, 32, nil).map { CTFontCopyPostScriptName($0) as String } ?? "-"
        detail += tablePieceCheck()
        detail += " fonts heading \(UIFont.systemFont(ofSize: 32, weight: .bold).fontName) emphasized \(emphasized)"
        let text = "\(report)\(detail) paginateMs \(String(format: "%.1f", t.paginate)) applyMs \(String(format: "%.1f", t.apply)) passes \(t.passes) scale \(String(format: "%.3f", pageScale))"
        probe("textdoc.pagecheck").accessibilityLabel = text
        pageFitProbe()
        print("NIB-PAGECHECK \(text)")
        // The Mac run (no accessibility reader, stdout not kept): the report in the log too, only with the probe.
        if DebugBoards.arg("-NibTextProbeWord") != nil { NSLog("NIB-PAGECHECK %@", text) }
        if UserDefaults.standard.bool(forKey: "NibTextPageOverlay") { drawPageOverlay() }
        if let pages = DebugBoards.arg("-NibTextShotPages"), !Self.shotsStarted.contains(ObjectIdentifier(self)) {
            Self.shotsStarted.insert(ObjectIdentifier(self))
            // `table`: the first two pages of the table split over the most pages.
            let list = pages == "table" ? longestTablePages() : pages.split(separator: ",").compactMap { Int($0) }
            showShotPages(list)
        }
    }

    /// Split tables: every sheet piece of a table view against the paginator's slice of that table on that page.
    private func tablePieceCheck() -> String {
        guard let pageView, let result = pageView.result else { return "" }
        let inset = textView.textContainerInset
        var pieces = 0, mismatches = 0, worst = 0.0
        for view in textView.subviews.compactMap({ $0 as? TableBlockView }) where !view.isHidden {
            guard let id = view.blockID else { continue }
            view.layoutIfNeeded()
            let slices = result.pages.flatMap { p in p.slices.filter { $0.blockID == id }.map { (p.index, $0) } }
            guard slices.count > 1 else { continue }
            let frames = view.pieceFrames
            pieces += slices.count
            if frames.count != slices.count { mismatches += abs(frames.count - slices.count) }
            for ((page, slice), f) in zip(slices, frames) {
                let top = Double(view.frame.minY + f.minY - inset.top)
                let expected = pageView.geometry.bodyTop(page) + slice.y
                let off = abs(top - expected) + abs(Double(f.height) - slice.height)
                worst = max(worst, off)
                if off > 1 { mismatches += 1 }
            }
        }
        return " tablePieces \(pieces) tablePieceMismatch \(mismatches) maxTablePieceOffset \(String(format: "%.1f", worst))"
    }

    /// `-NibTextProbeWord <word>` (narrow window self-check): `textdoc.fitprobe` says, in window points, where the first
    /// occurrence of the word, the caret and the first sheet are, the selection and the page view's scale, so a UI test
    /// can tap the word on screen and see where the caret went.
    func pageFitProbe() {
        guard let word = DebugBoards.arg("-NibTextProbeWord") else { return }
        // TextKit lays text out again without a layout pass of this view: read again every half second as well.
        if !Self.probeTimers.contains(ObjectIdentifier(self)) {
            Self.probeTimers.insert(ObjectIdentifier(self))
            Task { [weak self] in
                while let self {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard self.view.window != nil else {
                        Self.probeTimers.remove(ObjectIdentifier(self))
                        return
                    }
                    self.pageFitProbe()
                }
            }
        }
        func rect(_ r: CGRect) -> String {
            let w = textView.convert(r, to: nil)
            return String(format: "%.1f,%.1f,%.1f,%.1f", w.minX, w.minY, w.width, w.height)
        }
        let ns = textView.text as NSString
        let range = ns.range(of: word)
        var wordRect = "-"
        if range.location != NSNotFound, let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
           let end = textView.position(from: start, offset: range.length), let r = textView.textRange(from: start, to: end) {
            wordRect = rect(textView.firstRect(for: r))
        }
        var caretRect = "-"
        if let sel = textView.selectedTextRange { caretRect = rect(textView.caretRect(for: sel.end)) }
        let sheet = pageView?.sheets.first.map { rect($0.frame) } ?? "-"
        let title = rect(textView.caretRect(for: textView.beginningOfDocument))
        let hint = hintLabel.isHidden || hintLabel.superview == nil ? "-" : rect(hintLabel.frame)
        let area = { () -> String in
            let w = textHost.convert(textHost.bounds, to: nil)
            return String(format: "%.1f,%.1f,%.1f,%.1f", w.minX, w.minY, w.width, w.height)
        }()
        let sel = textView.selectedRange
        let label = "word \(range.location) \(range.length) rect \(wordRect) "
            + "sel \(sel.location) \(sel.length) caret \(caretRect) sheet \(sheet) scale \(String(format: "%.3f", pageScale)) "
            + "offset \(Int(textView.contentOffset.y)) insetTop \(Int(textView.textContainerInset.top)) host \(Int(textHost.frame.minY)) "
            + "layouts \(layoutPasses) applied \(pageView?.appliedCount ?? 0) title \(title) hint \(hint) area \(area)"
        let p = probe("textdoc.fitprobe")
        // Printed when it changes, for the Mac run (no accessibility reader there).
        if p.accessibilityLabel != label { NSLog("NIB-FITPROBE %@", label) }
        p.accessibilityLabel = label
    }

    private func longestTablePages() -> [Int] {
        guard let result = pageView?.result else { return [] }
        var pages: [String: [Int]] = [:]
        for p in result.pages {
            for s in p.slices where result.layout.blocks[s.blockIndex].kind == .table { pages[s.blockID, default: []].append(p.index + 1) }
        }
        return Array((pages.values.max { $0.count < $1.count } ?? []).prefix(2))
    }

    /// Pages or pageless changed: `textdoc.pagemode` says which ("pages" or "pageless"), and pageless clears the overlay
    /// and the last check (a stale report would read as the pageless editor's).
    func pageViewDebugModeChanged() {
        probe("textdoc.pagemode").accessibilityLabel = pageView == nil ? (pageTooNarrow ? "pageless narrow" : "pageless") : "pages"
        guard pageView == nil else { return }
        let key = ObjectIdentifier(self)
        Self.overlays[key]?.path = nil
        Self.baselines[key]?.path = nil
        Self.checkLabels[key]?.accessibilityLabel = "pageless"
    }

    private func drawPageOverlay() {
        guard let pageView, let result = pageView.result else { return }
        let key = ObjectIdentifier(self)
        let outline = Self.overlays[key] ?? CAShapeLayer()
        let lines = Self.baselines[key] ?? CAShapeLayer()
        if Self.overlays[key] == nil {
            outline.fillColor = nil
            outline.strokeColor = UIColor.systemRed.withAlphaComponent(0.8).cgColor
            outline.lineWidth = 1
            lines.fillColor = nil
            lines.strokeColor = UIColor.systemBlue.withAlphaComponent(0.8).cgColor
            lines.lineWidth = 1
            outline.zPosition = 10
            lines.zPosition = 10
            textView.layer.addSublayer(outline)
            textView.layer.addSublayer(lines)
            Self.overlays[key] = outline
            Self.baselines[key] = lines
        }
        let inset = textView.textContainerInset
        let width = pageView.geometry.setup.bodyRect.width
        let boxes = UIBezierPath()
        let base = UIBezierPath()
        for page in result.pages {
            for s in page.slices {
                let y = inset.top + pageView.geometry.bodyTop(page.index) + s.y
                boxes.append(UIBezierPath(rect: CGRect(x: inset.left, y: y, width: width, height: s.height)))
                if s.units.lowerBound == 0, let b = result.layout.blocks[s.blockIndex].firstBaseline {
                    base.move(to: CGPoint(x: inset.left - 12, y: y + b))
                    base.addLine(to: CGPoint(x: inset.left + width + 12, y: y + b))
                }
            }
        }
        outline.path = boxes.cgPath
        lines.path = base.cgPath
    }

    private func showShotPages(_ pages: [Int]) {
        guard let first = pages.first, let pageView else { return }
        let sheet = pageView.geometry.sheet(first - 1)
        let y = textView.textContainerInset.top + sheet.minY - TextPageView.deskMargin
        let maxY = max(0, textView.contentSize.height + textView.contentInset.bottom - textView.bounds.height)
        textView.setContentOffset(CGPoint(x: 0, y: min(max(0, y), maxY)), animated: false)
        layoutBlockViews()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            // Again, in case TextKit moved the offset while laying out estimated fragments.
            textView.setContentOffset(CGPoint(x: 0, y: min(max(0, y), maxY)), animated: false)
            probe("textdoc.pageshot").accessibilityLabel = "page \(first)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.4) { [weak self] in self?.showShotPages(Array(pages.dropFirst())) }
        }
    }
}
#endif
