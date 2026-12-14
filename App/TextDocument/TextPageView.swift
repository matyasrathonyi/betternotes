import UIKit
import NibFormat
import NibTextLayout

/// The text document's page view, the default on iPad and Mac (pageless is
/// an option): paper sheets behind the editor and whole blocks pushed to the next sheet where `TextPaginator` breaks
/// the pages in `.wholeBlocks` mode. A document set to Pageless in Page Setup (`TextPageFormat.pageless`) and every
/// document on a phone show the pageless editor instead.
///
/// The push is display only. As the text content storage's delegate this hands TextKit a copy of a pushed paragraph
/// with more space before it; the text storage, undo and the saved document never see it. Page breaks are worked out
/// off the main thread after an edit settles; until then a pushed block keeps its push (by block id) while typing.
@MainActor final class TextPageView: NSObject, NSTextContentStorageDelegate {
    /// Whether a document with this page setup shows on sheets. Phones never do (an A4 sheet is wider than
    /// the phone and scaling the sheets to fit is its own change); the document's choice is kept for iPad and Mac.
    /// `-NibTextPageView YES|NO` overrides the document's choice (UI tests name the mode they mean).
    static func shows(_ format: TextPageFormat) -> Bool {
        if PhoneLayout.isPhoneAnywhere { return false }
        if let forced = launchOverride { return forced }
        return format.pageless != true
    }

    /// `-NibTextPageView YES|NO`, nil when not given.
    nonisolated static let launchOverride: Bool? = {
        guard UserDefaults.standard.object(forKey: "NibTextPageView") != nil else { return nil }
        return UserDefaults.standard.bool(forKey: "NibTextPageView")
    }()

    /// Room between the tool row and the first sheet, and under the last one.
    static let deskMargin: CGFloat = 24

    /// The narrowest text area that shows the page unscaled: the paper and the desk on both sides.
    static func fitWidth(_ format: TextPageFormat) -> CGFloat {
        CGFloat(PageSetup(format).paper.w) + 2 * deskMargin
    }

    /// The smallest scale the page view shows at (the 17 pt body text reads as 10 pt, iOS's smallest caption size). Below it the document shows
    /// pageless until the window is wider: A4 portrait needs 386 pt, so the iPad's narrowest Split View and Slide Over
    /// (320 pt) show pageless, the 11 inch iPad in portrait with the sidebar (459 pt) shows pages at 0.71.
    static let minimumScale: CGFloat = 0.6
    /// Betternotes' notebook surround in light mode; in dark mode a step above the near-black page so sheets read.
    static let deskColor = EditorPalette.dynamic(UIColor(red: 0x26 / 255, green: 0x26 / 255, blue: 0x2A / 255, alpha: 1),
                                                 light: EditorPalette.surround.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)))

    /// Paper and margins of every sheet: the document's page setup (`TextDocument.page`), A4 until it is read.
    private(set) var geometry = PageViewLayout(setup: .a4, gap: 12)
    private weak var editor: TextDocumentViewController?
    private let textView: UITextView
    /// Behind the text: one view per sheet.
    let sheetLayer = UIView()
    private(set) var sheets: [UIView] = []
    /// Each sheet's header and footer (TextPageBands.swift), by sheet.
    private var bandViews: [(header: PageBandView, footer: PageBandView)] = []
    /// The band being edited in place: hidden on its sheet while the editor shows it.
    var editingBand: (kind: TextPageFormat.BandKind, page: Int)? {
        didSet { if oldValue?.page != editingBand?.page || oldValue?.kind != editingBand?.kind { layoutBands() } }
    }
    /// Space before each pushed block, by block id.
    private(set) var pushes: [String: CGFloat] = [:]
    private(set) var result: PaginatedText?
    private var pending: Task<Void, Never>?
    private var generation = 0
    /// Scroll room under the text so the last sheet and the desk under it can be reached.
    private(set) var extraBottom: CGFloat = 0
    /// How long the last pass took on the main thread and off it, in milliseconds (`textdoc.pagecheck`).
    private(set) var lastTimes = (paginate: 0.0, apply: 0.0, passes: 0)
    /// Passes applied since the document opened (DEBUG checks that nothing keeps paginating once the window settles).
    private(set) var appliedCount = 0
    var onApplied: (() -> Void)?

    init(editor: TextDocumentViewController, textView: UITextView) {
        self.editor = editor
        self.textView = textView
        super.init()
        sheetLayer.isUserInteractionEnabled = false
        sheetLayer.accessibilityIdentifier = "textdoc.sheets"
        textView.insertSubview(sheetLayer, at: 0)
    }

    /// The document went pageless: sheets, pending passes and table gaps go. The editor then has the content storage
    /// lay every paragraph out again without the pushes.
    func remove() {
        pending?.cancel()
        generation &+= 1
        pushes = [:]
        result = nil
        sheetLayer.removeFromSuperview()
        sheets = []
        bandViews = []
        extraBottom = 0
        let s = textView.textStorage
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, _, _ in
            if let att = v as? BlockAttachment, !att.tableGaps.isEmpty { att.tableGaps = [:] }
        }
    }

    // MARK: Geometry

    /// Takes a new page setup. Returns whether it changed; the caller lays the editor out again for the new column.
    @discardableResult
    func setSetup(_ setup: PageSetup) -> Bool {
        guard setup != geometry.setup else { return false }
        geometry.setup = setup
        // The pushes stay until the next pass measures them against the new sheets and replaces them.
        result = nil
        return true
    }

    /// Text container insets that put the body of every sheet under the text column, centred in `width`.
    func insets(width: CGFloat) -> UIEdgeInsets {
        let body = geometry.setup.bodyRect
        let paperX = max(Self.deskMargin, (width - geometry.setup.paper.w) / 2)
        let left = paperX + body.minX
        return UIEdgeInsets(top: Self.deskMargin + body.minY, left: left, bottom: geometry.setup.paper.h - body.maxY + Self.deskMargin,
                            right: max(0, width - left - body.width))
    }

    /// Sheets for the pages the paginator made, plus any the editor's text runs onto past them.
    private func layoutSheets(pageCount: Int) {
        while sheets.count < pageCount {
            let s = PageSheetView()
            let bands = (PageBandView(kind: .header), PageBandView(kind: .footer))
            s.addSubview(bands.0)
            s.addSubview(bands.1)
            sheetLayer.addSubview(s)
            sheets.append(s)
            bandViews.append(bands)
        }
        while sheets.count > pageCount {
            sheets.removeLast().removeFromSuperview()
            bandViews.removeLast()
        }
        let inset = textView.textContainerInset
        for (i, s) in sheets.enumerated() {
            let r = geometry.sheet(i).offsetBy(dx: inset.left, dy: inset.top)
            if s.frame != r {
                s.frame = r
                s.layer.shadowPath = UIBezierPath(rect: CGRect(origin: .zero, size: r.size)).cgPath
            }
        }
        layoutBands()
        sheetLayer.frame = CGRect(x: 0, y: 0, width: textView.bounds.width, height: sheets.last?.frame.maxY ?? 0)
        if textView.subviews.first !== sheetLayer { textView.sendSubviewToBack(sheetLayer) }
        let contentBottom = (sheets.last?.frame.maxY ?? 0) + Self.deskMargin
        let textBottom = textView.contentSize.height
        extraBottom = max(0, contentBottom - textBottom)
    }

    /// The sheets again at the text view's current insets (the window or a column beside the text changed its width).
    func placeSheets() {
        guard !sheets.isEmpty else { return }
        layoutSheets(pageCount: sheets.count)
    }

    /// Headers and footers on every sheet, with the page count they show.
    func layoutBands() {
        let setup = geometry.setup
        for (i, pair) in bandViews.enumerated() {
            for v in [pair.header, pair.footer] {
                let r = PageBands.rect(v.kind, page: i, pages: sheets.count, setup: setup)
                v.isHidden = r == nil || (editingBand?.kind == v.kind && editingBand?.page == i)
                guard let r else { continue }
                v.update(frame: r, page: i, pages: sheets.count, setup: setup)
            }
        }
    }

    /// The sheet and band under `point` (text view coordinates): the header band is everything above the body on that
    /// sheet, the footer band everything below it.
    func band(at point: CGPoint) -> (kind: TextPageFormat.BandKind, page: Int)? {
        let body = geometry.setup.bodyRect
        for (i, s) in sheets.enumerated() where s.frame.contains(point) {
            let y = point.y - s.frame.minY
            if y < body.minY { return (.header, i) }
            if y > body.maxY { return (.footer, i) }
            return nil
        }
        return nil
    }

    // MARK: Pagination

    /// Pages again once edits settle (a quarter second), so typing never waits for it.
    func setNeedsPaginate(after delay: Duration = .milliseconds(250)) {
        generation &+= 1
        let mine = generation
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.paginate(generation: mine)
        }
    }

    private func paginate(generation mine: Int) async {
        guard let editor, textView.markedTextRange == nil else { return }
        let visible = editor.visibleBlocks()
        let setup = geometry.setup
        let started = ContinuousClock.now
        let doc = visible.document
        let result = await Task.detached(priority: .userInitiated) {
            TextPaginator.paginate(doc, setup: setup, mode: .wholeBlocks, style: .pageView)
        }.value
        let paginateTime = started.duration(to: .now)
        // Another edit came in meanwhile: its own pass applies.
        guard mine == generation, !Task.isCancelled else { return }
        lastTimes.paginate = Double(paginateTime.components.attoseconds) / 1e15 + Double(paginateTime.components.seconds) * 1000
        apply(result, paragraphs: visible.paragraphs)
    }

    /// Measures the editor, works out the pushes and applies them until every page start sits where the paginator put
    /// it (one pass when TextKit stacks paragraphs as expected; at most three).
    private func apply(_ result: PaginatedText, paragraphs: [NSRange]) {
        guard let tlm = textView.textLayoutManager else { return }
        let started = ContinuousClock.now
        self.result = result
        let starts = PageViewPushes.starts(result, view: geometry)
        var targets: [Int: Double] = [:]
        for s in starts where s.blockIndex < paragraphs.count { targets[s.blockIndex] = s.target }
        let ids = paragraphs.map { blockID(at: $0.location) }
        var index: [String: Int] = [:]
        for (i, id) in ids.enumerated() { if let id { index[id] = i } }
        applyTableGaps(PageViewPushes.tableGaps(result, view: geometry), paragraphs: paragraphs, ids: ids)
        var passes = 0
        for _ in 0..<3 {
            passes += 1
            tlm.ensureLayout(for: tlm.documentRange)
            var involved = Set(targets.keys)
            for id in pushes.keys { if let i = index[id] { involved.insert(i) } }
            var items: [PageViewPushes.Item] = []
            for i in involved {
                guard let m = measure(paragraphs[i]) else { continue }
                let natural = Double(naturalSpacing(at: paragraphs[i].location))
                let current = ids[i].flatMap { pushes[$0] }.map(Double.init) ?? natural
                items.append(.init(blockIndex: i, current: current, natural: natural, measured: m.anchorY, target: targets[i]))
            }
            var next: [String: CGFloat] = [:]
            for (i, space) in PageViewPushes.solve(items) where targets[i] != nil {
                if let id = ids[i] { next[id] = CGFloat(space) }
            }
            // Pushes of blocks no longer in the document go too.
            let changed = Set(next.keys).union(pushes.keys).filter { abs((next[$0] ?? -1) - (pushes[$0] ?? -1)) > 0.25 }
            if changed.isEmpty { break }
            pushes = next
            invalidate(changed.compactMap { index[$0] }.map { paragraphs[$0] })
        }
        tlm.ensureLayout(for: tlm.documentRange)
        textView.layoutIfNeeded()
        let bottom = tlm.usageBoundsForTextContainer.maxY
        layoutSheets(pageCount: geometry.pageCount(contentBottom: bottom, minimum: result.pages.count))
        let t = started.duration(to: .now)
        lastTimes.apply = Double(t.components.attoseconds) / 1e15 + Double(t.components.seconds) * 1000
        lastTimes.passes = passes
        appliedCount += 1
        onApplied?()
    }

    /// Opens the room between the rows of every table the paginator split, so each row sits on its sheet. A table whose
    /// gaps changed is laid out again (its attachment is taller); the pushes after it are then measured with it.
    private func applyTableGaps(_ gaps: [String: [Int: Double]], paragraphs: [NSRange], ids: [String?]) {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager else { return }
        let s = textView.textStorage
        for (i, p) in paragraphs.enumerated() where p.location < s.length {
            guard let att = s.attribute(.attachment, at: p.location, effectiveRange: nil) as? BlockAttachment,
                  att.block.type == .table else { continue }
            let mine = ids[i].flatMap { gaps[$0] }?.mapValues { CGFloat($0) } ?? [:]
            guard mine != att.tableGaps else { continue }
            att.tableGaps = mine
            if let start = tcm.location(tcm.documentRange.location, offsetBy: p.location),
               let end = tcm.location(start, offsetBy: 1), let range = NSTextRange(location: start, end: end) {
                tlm.invalidateLayout(for: range)
            }
        }
    }

    /// Asks the content storage for these paragraphs again (and so this delegate), which lays them out again.
    private func invalidate(_ ranges: [NSRange]) {
        guard let storage = textView.textLayoutManager?.textContentManager.flatMap({ $0 as? NSTextContentStorage })?.textStorage
        else { return }
        editor?.isApplyingPageView = true
        storage.beginEditing()
        for r in ranges where NSMaxRange(r) <= storage.length { storage.edited(.editedAttributes, range: r, changeInLength: 0) }
        storage.endEditing()
        editor?.isApplyingPageView = false
    }

    private func blockID(at location: Int) -> String? {
        let s = textView.textStorage
        guard location < s.length else { return nil }
        return s.attribute(.nibBlockID, at: location, effectiveRange: nil) as? String
    }

    private func naturalSpacing(at location: Int) -> CGFloat {
        let s = textView.textStorage
        guard location < s.length else { return 0 }
        return (s.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0
    }

    // MARK: Measuring

    /// A paragraph as TextKit laid it out, in container coordinates: the first baseline (an attachment's top), the
    /// bottom of its content and where its lines start.
    func measure(_ paragraph: NSRange) -> PageViewCheck.EditorBlock? {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager,
              let loc = tcm.location(tcm.documentRange.location, offsetBy: paragraph.location),
              let frag = tlm.textLayoutFragment(for: loc) else { return nil }
        let frame = frag.layoutFragmentFrame
        let s = textView.textStorage
        if paragraph.location < s.length, s.attribute(.attachment, at: paragraph.location, effectiveRange: nil) is BlockAttachment {
            let a = frag.frameForTextAttachment(at: loc)
            return .init(blockIndex: 0, anchorY: frame.minY + a.minY, bottom: frame.minY + a.maxY, lineStarts: nil)
        }
        guard let first = frag.textLineFragments.first, let last = frag.textLineFragments.last else { return nil }
        let baseline = frame.minY + first.typographicBounds.minY + first.glyphOrigin.y
        // The empty line TextKit adds after a final newline is not a line of the block.
        let lines = frag.textLineFragments.filter { $0.characterRange.length > 0 || $0 === first }
        return .init(blockIndex: 0, anchorY: baseline, bottom: frame.minY + (lines.last ?? last).typographicBounds.maxY,
                     lineStarts: lines.map { $0.characterRange.location })
    }

    /// Every visible block measured, for the self-check.
    func check() -> PageViewCheck.Report? {
        guard let result, let editor, let tlm = textView.textLayoutManager else { return nil }
        tlm.ensureLayout(for: tlm.documentRange)
        let paragraphs = editor.visibleBlocks().paragraphs
        var blocks: [PageViewCheck.EditorBlock] = []
        for (i, p) in paragraphs.enumerated() {
            guard var m = measure(p) else { continue }
            m.blockIndex = i
            blocks.append(m)
        }
        return PageViewCheck.compare(result, view: geometry, editor: blocks)
    }

    // MARK: NSTextContentStorageDelegate

    nonisolated func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        let storage = UncheckedRef(textContentStorage)
        return MainActor.assumeIsolated { () -> UncheckedRef<NSTextParagraph?> in
            guard !pushes.isEmpty, range.length > 0, let text = storage.value.textStorage, NSMaxRange(range) <= text.length,
                  let id = text.attribute(.nibBlockID, at: range.location, effectiveRange: nil) as? String,
                  let push = pushes[id] else { return UncheckedRef(nil) }
            let copy = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
            let own = (copy.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0
            copy.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: copy.length)) { value, r, _ in
                let p = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                p.paragraphSpacingBefore = push
                copy.addAttribute(.paragraphStyle, value: p, range: r)
            }
            copy.addAttribute(.nibPagePush, value: max(0, push - own), range: NSRange(location: 0, length: copy.length))
            return UncheckedRef(NSTextParagraph(attributedString: copy))
        }.value
    }

    nonisolated func textContentManager(_ textContentManager: NSTextContentManager, shouldEnumerate textElement: NSTextElement,
                                        options: NSTextContentManager.EnumerationOptions) -> Bool {
        let ref = UncheckedRef(self)
        let editor = MainActor.assumeIsolated { UncheckedRef(ref.value.editor) }.value
        return editor?.textContentManager(textContentManager, shouldEnumerate: textElement, options: options) ?? true
    }
}

/// One sheet of the page view. Light: white paper with the notebook pages' shadow (PageViews.swift).
/// Dark: the near-black page with a hairline edge, because a black shadow does not show on the dark desk and the sheet
/// read as a dark patch, not a page. A white sheet would not suit the light text of
/// the dark appearance.
final class PageSheetView: UIView {
    /// The edge in dark appearance: white at 18 % (about #3F3F42 over the #26262A desk, #2E2E31 over the page).
    static let darkEdge = UIColor(white: 1, alpha: 0.18)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = TextDocumentViewController.pageColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 2.5
        layer.shadowOffset = .zero
        isUserInteractionEnabled = false
        updateEdge()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.updateEdge() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func updateEdge() {
        let dark = traitCollection.userInterfaceStyle == .dark
        layer.borderWidth = dark ? 1 : 0
        layer.borderColor = dark ? Self.darkEdge.cgColor : nil
    }
}
