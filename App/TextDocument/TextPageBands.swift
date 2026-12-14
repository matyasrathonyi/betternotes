import UIKit
import NibFormat
import NibTextLayout

/// Headers and footers in the page view (tap into the top or bottom margin of a page to edit them).
/// Every sheet shows its bands, drawn by `PageBands` (NibKit) like the PDF; a tap in a sheet's top or bottom margin opens
/// the band editor there: a text view over the band with a small bar for alignment, page number and page count fields,
/// Different First Page and Remove. Bold, italic and underline come from the keyboard shortcuts and the edit menu.
/// Closing the editor stores the band in the document's page setup (undoable).

/// One header or footer on one sheet: draws the band with its page number filled in.
final class PageBandView: UIView {
    let kind: TextPageFormat.BandKind
    private var page = 0, pages = 1
    private var setup = PageSetup.a4

    init(kind: TextPageFormat.BandKind) {
        self.kind = kind
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityIdentifier = kind == .header ? "textdoc.band.header" : "textdoc.band.footer"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(frame r: CGRect, page: Int, pages: Int, setup: PageSetup) {
        if frame != r { frame = r }
        guard page != self.page || pages != self.pages || setup != self.setup else { return }
        self.page = page
        self.pages = pages
        self.setup = setup
        accessibilityLabel = setup.format.band(kind, page: page)?.filled(page: page + 1, pages: pages).text
        setNeedsDisplay()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        // The band's drawing is in page points; this view sits at the band's rect on its sheet.
        ctx.translateBy(x: -frame.minX, y: -frame.minY)
        PageBands.draw(page: page, pages: pages, setup: setup, in: ctx, onDark: traitCollection.userInterfaceStyle == .dark,
                       kinds: [kind])
    }
}

/// Text and formatting of a band in the editor, and back.
@MainActor enum PageBandText {
    static let baseSize: CGFloat = 11
    static let fieldTint = UIColor.systemBlue.withAlphaComponent(0.16)

    static func attributed(_ band: TextPageBand?) -> NSAttributedString {
        let text = band?.text ?? ""
        let p = NSMutableParagraphStyle()
        p.alignment = alignment(band?.align)
        let s = NSMutableAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: baseSize),
                                                                    .foregroundColor: UIColor.label, .paragraphStyle: p])
        for run in band?.runs ?? [] {
            let start = max(0, min(run.start, s.length)), end = max(start, min(run.start + run.length, s.length))
            guard end > start else { continue }
            let r = NSRange(location: start, length: end - start)
            let size = CGFloat(run.size.flatMap { TextFonts.sizeRange.contains($0) ? $0 : nil } ?? Double(baseSize))
            var font: UIFont = run.font.flatMap { TextFonts.families.contains($0) ? $0 : nil }
                .map { TextFonts.font(family: $0, size: Double(size), bold: false, italic: false) as UIFont }
                ?? UIFont.systemFont(ofSize: size)
            var traits: UIFontDescriptor.SymbolicTraits = []
            if run.bold == true { traits.insert(.traitBold) }
            if run.italic == true { traits.insert(.traitItalic) }
            if !traits.isEmpty, let d = font.fontDescriptor.withSymbolicTraits(traits) { font = UIFont(descriptor: d, size: size) }
            s.addAttribute(.font, value: font, range: r)
            if run.underline == true { s.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
            if run.strike == true { s.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
        }
        markFields(s)
        return s
    }

    /// Tints the `{page}` and `{pages}` fields, so they read as fields while editing.
    static func markFields(_ s: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: s.length)
        s.removeAttribute(.backgroundColor, range: all)
        for field in [TextPageBand.pageField, TextPageBand.pageCountField] {
            var search = all
            while true {
                let r = (s.string as NSString).range(of: field, options: [], range: search)
                guard r.location != NSNotFound else { break }
                s.addAttribute(.backgroundColor, value: fieldTint, range: r)
                search = NSRange(location: NSMaxRange(r), length: s.length - NSMaxRange(r))
            }
        }
    }

    static func band(from s: NSAttributedString, align: TextAlign?) -> TextPageBand {
        var runs: [TextRun] = []
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, r, _ in
            var run = TextRun(start: r.location, length: r.length)
            if let f = a[.font] as? UIFont {
                let t = f.fontDescriptor.symbolicTraits
                if t.contains(.traitBold) { run.bold = true }
                if t.contains(.traitItalic) { run.italic = true }
                if abs(f.pointSize - baseSize) > 0.01 { run.size = Double(f.pointSize) }
                if let family = f.familyName as String?, TextFonts.families.contains(family) { run.font = family }
            }
            if (a[.underlineStyle] as? Int ?? 0) != 0 { run.underline = true }
            if (a[.strikethroughStyle] as? Int ?? 0) != 0 { run.strike = true }
            guard run.bold != nil || run.italic != nil || run.size != nil || run.font != nil || run.underline != nil || run.strike != nil
            else { return }
            // Joins a run that continues the previous one with the same formatting.
            if var last = runs.last, last.start + last.length == run.start {
                var a = last, b = run
                a.start = 0; a.length = 0; b.start = 0; b.length = 0
                if a == b {
                    last.length += run.length
                    runs[runs.count - 1] = last
                    return
                }
            }
            runs.append(run)
        }
        return TextPageBand(text: s.string, runs: runs, align: align)
    }

    static func alignment(_ a: TextAlign?) -> NSTextAlignment {
        switch a {
        case .center: .center
        case .right: .right
        default: .left
        }
    }
}

/// The band's text view keeps its own undo: typing in a header is undone there while it is open, and leaves no steps
/// behind in the document's undo that would point at a closed editor. The stored change is one undoable step.
final class BandTextView: UITextView {
    private let ownUndo = UndoManager()
    override var undoManager: UndoManager? { ownUndo }
    // Optional and made on first use: UIKit can make a text view through an initializer Swift does not see (its
    // stored properties then read as zero), and it lays that one out too.
    private var raster: PageRasterState?

    /// Drawn at the sheet's scale (`place`): its layers at the screen's pixels (`TextPageRasterWalk`).
    var pageRasterScale: CGFloat? {
        get { raster?.scale }
        set {
            guard newValue != raster?.scale else { return }
            if raster == nil { raster = PageRasterState() }
            raster?.scale = newValue
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        raster?.didLayout(self)
    }
}

/// The band editor's bar (a type of its own so the document's text view leaves its touches alone).
final class PageBandBar: UIView {}

/// The band editor: a text view over the band on its sheet and a bar beside it.
@MainActor final class PageBandEditor: NSObject, UITextViewDelegate {
    let kind: TextPageFormat.BandKind
    let page: Int
    private weak var editor: TextDocumentViewController?
    let text = BandTextView()
    /// What the editor loaded, so closing it unchanged writes nothing (and keeps fields Nib does not edit).
    private var loaded: TextPageBand?
    private var loadedText = NSAttributedString()
    private var committing = false
    /// A commit is writing the band (its `setPageFormat` call registers the band's undo step).
    var isCommitting: Bool { committing }
    /// The setup before this session's silent commits (saves and merges while typing): the session's one undo step
    /// goes back to it when editing ends. Cleared when a merge changes the setup (undo is cleared then too).
    private var undoBase: TextPageFormat?
    nonisolated(unsafe) private var observer: NSObjectProtocol?
    let bar = PageBandBar()
    private let outline = CAShapeLayer()
    private var align: TextAlign?
    private var alignButtons: [UIButton] = []
    private var optionsButton: UIButton!

    init(kind: TextPageFormat.BandKind, page: Int, editor: TextDocumentViewController) {
        self.kind = kind
        self.page = page
        self.editor = editor
        super.init()
        let band = Self.stored(editor.pageFormat, kind, page)
        load(band)
        text.typingAttributes = [.font: UIFont.systemFont(ofSize: PageBandText.baseSize), .foregroundColor: UIColor.label,
                                 .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = PageBandText.alignment(band?.align); return p }()]
        applyDefaultFont()
        text.backgroundColor = .clear
        text.isScrollEnabled = false
        text.textContainerInset = .zero
        text.textContainer.lineFragmentPadding = 0
        text.allowsEditingTextAttributes = true
        text.delegate = self
        text.accessibilityIdentifier = "textdoc.band.text"
        text.inputAssistantItem.leadingBarButtonGroups = []
        text.inputAssistantItem.trailingBarButtonGroups = []
        outline.fillColor = nil
        outline.strokeColor = UIColor.systemBlue.withAlphaComponent(0.55).cgColor
        outline.lineDashPattern = [4, 3]
        outline.lineWidth = 1
        buildBar()
        // Undo, Page Setup or another change of the stored setup while this is open: show what is stored now.
        observer = NotificationCenter.default.addObserver(forName: TextDocumentViewController.pageFormatChanged, object: editor,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.committing, let editor = self.editor else { return }
                let now = Self.stored(editor.pageFormat, self.kind, self.page)
                if now != self.loaded {
                    self.load(now)
                    self.refreshAlign()
                    self.refreshOptions()
                    editor.placeBandEditor()
                }
            }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func load(_ band: TextPageBand?) {
        undoBase = nil
        loaded = band
        align = band?.align
        let s = PageBandText.attributed(band)
        loadedText = s
        text.attributedText = s
    }

    /// The band page `page` takes from the stored setup, blank ones included (`band(_:page:)` hides those).
    static func stored(_ f: TextPageFormat, _ kind: TextPageFormat.BandKind, _ page: Int) -> TextPageBand? {
        let first = page == 0 && f.differentFirstPage == true
        return switch kind {
        case .header: first ? f.firstHeader : f.header
        case .footer: first ? f.firstFooter : f.footer
        }
    }

    // MARK: Bar

    private func buildBar() {
        bar.backgroundColor = EditorPalette.panel
        bar.layer.cornerRadius = 10
        bar.layer.shadowColor = UIColor.black.cgColor
        bar.layer.shadowOpacity = 0.18
        bar.layer.shadowRadius = 4
        bar.layer.shadowOffset = CGSize(width: 0, height: 1)
        bar.accessibilityIdentifier = "textdoc.band.bar"
        func button(_ symbol: String?, title: String?, id: String, label: String) -> UIButton {
            var c = UIButton.Configuration.plain()
            if let symbol { c.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)) }
            if let title {
                c.title = title
                c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                    var a = a; a.font = UIFont.systemFont(ofSize: 13, weight: .medium); return a
                }
            }
            c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
            c.baseForegroundColor = .label
            let b = UIButton(configuration: c)
            b.accessibilityIdentifier = id
            b.accessibilityLabel = label
            return b
        }
        let aligns: [(TextAlign?, String, String)] = [(nil, "text.alignleft", "left"), (.center, "text.aligncenter", "center"),
                                                      (.right, "text.alignright", "right")]
        for (value, symbol, name) in aligns {
            let b = button(symbol, title: nil, id: "textdoc.band.align.\(name)", label: "Align \(name.capitalized)")
            b.addAction(UIAction { [weak self] _ in self?.setAlign(value) }, for: .touchUpInside)
            alignButtons.append(b)
        }
        let insert = button(nil, title: "Insert", id: "textdoc.band.insert", label: "Insert")
        insert.configuration?.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10))
        insert.configuration?.imagePlacement = .trailing
        insert.configuration?.imagePadding = 4
        insert.showsMenuAsPrimaryAction = true
        insert.menu = UIMenu(children: [
            UIAction(title: "Page Number", image: UIImage(systemName: "number")) { [weak self] _ in self?.insert(TextPageBand.pageField) },
            UIAction(title: "Page Count", image: UIImage(systemName: "number.square")) { [weak self] _ in
                self?.insert(TextPageBand.pageCountField)
            },
        ])
        let options = button(nil, title: "Options", id: "textdoc.band.options", label: "Options")
        options.configuration?.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10))
        options.configuration?.imagePlacement = .trailing
        options.configuration?.imagePadding = 4
        options.showsMenuAsPrimaryAction = true
        optionsButton = options
        refreshOptions()
        let done = button(nil, title: "Done", id: "textdoc.band.done", label: "Done")
        done.configuration?.baseForegroundColor = .systemBlue
        done.addAction(UIAction { [weak self] _ in self?.editor?.endBandEditing() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: alignButtons + [insert, options, done])
        stack.spacing = 2
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
        refreshAlign()
    }

    private func refreshOptions() {
        let first = editor?.pageFormat.differentFirstPage == true
        let name = kind == .header ? "Header" : "Footer"
        optionsButton.menu = UIMenu(children: [
            UIAction(title: "Different First Page", state: first ? .on : .off) { [weak self] _ in self?.toggleFirstPage() },
            UIAction(title: "Remove \(name)", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.remove()
            },
        ])
    }

    private func refreshAlign() {
        for (i, b) in alignButtons.enumerated() {
            let on = [nil, TextAlign.center, .right][i] == align
            b.configuration?.background.backgroundColor = on ? UIColor.label.withAlphaComponent(0.12) : .clear
            b.isSelected = on
        }
    }

    private func setAlign(_ a: TextAlign?) {
        align = a
        let p = NSMutableParagraphStyle()
        p.alignment = PageBandText.alignment(a)
        let s = NSMutableAttributedString(attributedString: text.attributedText)
        s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
        let sel = text.selectedRange
        text.attributedText = s
        text.selectedRange = sel
        text.typingAttributes[.paragraphStyle] = p
        refreshAlign()
        commit()
        editor?.placeBandEditor()
    }

    private func insert(_ field: String) {
        var attrs = text.typingAttributes
        attrs[.backgroundColor] = nil
        let s = NSAttributedString(string: field, attributes: attrs)
        let r = text.selectedRange
        text.textStorage.replaceCharacters(in: r, with: s)
        text.selectedRange = NSRange(location: r.location + s.length, length: 0)
        textViewDidChange(text)
    }

    private func toggleFirstPage() {
        guard let editor else { return }
        commit()
        var f = editor.pageFormat
        f.differentFirstPage = f.differentFirstPage == true ? nil : true
        editor.setPageFormat(f)
        // On the first page the editor now shows the band that page takes.
        if page == 0 {
            load(Self.stored(f, kind, page))
            refreshAlign()
        }
        refreshOptions()
        editor.placeBandEditor()
    }

    private func remove() {
        text.attributedText = NSAttributedString()
        commit()
        editor?.endBandEditing()
    }

    /// Stores the text as the band of this page (nothing when unchanged). `silently` (a save or merge while typing):
    /// no undo step and nothing while text is being composed; the session's undo step comes with the last commit.
    func commit(silently: Bool = false) {
        guard let editor else { return }
        if silently && text.markedTextRange != nil { return }
        // Untouched: nothing to write (a band from another writer keeps runs and fields Nib does not edit).
        var band = PageBandText.band(from: text.attributedText, align: align)
        if band == PageBandText.band(from: loadedText, align: loaded?.align) {
            if !silently, let base = undoBase {
                undoBase = nil
                editor.setPageFormat(editor.pageFormat, undoFrom: base)
            }
            return
        }
        var f = editor.pageFormat
        band.extra = loaded?.extra ?? [:]
        f.setBand(kind, page: page, band)
        guard f != editor.pageFormat else { return }
        committing = true
        if silently {
            if undoBase == nil { undoBase = editor.pageFormat }
            editor.setPageFormat(f, undoable: false)
        } else {
            editor.setPageFormat(f, undoFrom: undoBase)
            undoBase = nil
        }
        committing = false
        loaded = Self.stored(editor.pageFormat, kind, page)
        loadedText = NSAttributedString(attributedString: text.attributedText)
    }

    /// A merge changed the stored setup: undo was cleared, and an undo step back to the setup before it would put back
    /// what the other device changed.
    func forgetUndoBase() { undoBase = nil }

    /// An input method is composing in the band (marked text).
    var isComposing: Bool { text.markedTextRange != nil }

    /// Registers the undo step of the silent commits so far (before another Page Setup change).
    func flushUndo() {
        guard let base = undoBase, let editor else { return }
        undoBase = nil
        editor.setPageFormat(editor.pageFormat, undoFrom: base)
    }

    // MARK: Placing

    /// Lays the text view over the band's place on `sheet` (in `document`'s coordinates) and the bar beside it, in
    /// `container`, a view over the document (not inside it: the document's own text gestures would take the bar's and
    /// the band's touches and move the caret into the body).
    /// `scale`: the page view's (a narrow window); the band's text is drawn at it, the bar is not.
    func place(on sheet: CGRect, setup: PageSetup, scale: CGFloat, document: UIView, in container: UIView) {
        let width = max(40, setup.paper.w - setup.margins.left - setup.margins.right)
        let fit = text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let h = max(ceil(fit), 16)
        let x = sheet.minX + setup.margins.left
        let y = kind == .header ? sheet.minY + PageBands.edge : sheet.maxY - PageBands.edge - h
        let textRect = container.convert(CGRect(x: x, y: y, width: width, height: h), from: document)
        let sheetRect = container.convert(sheet, from: document)
        // At the band's own width (its lines break as on the sheet), scaled like the sheet.
        text.transform = CGAffineTransform(scaleX: scale, y: scale)
        text.pageRasterScale = scale
        text.bounds.size = CGSize(width: width, height: h)
        text.center = CGPoint(x: textRect.midX, y: textRect.midY)
        let barSize = bar.systemLayoutSizeFitting(CGSize(width: 0, height: 40), withHorizontalFittingPriority: .fittingSizeLevel,
                                                  verticalFittingPriority: .required)
        let bw = max(barSize.width, 280)
        let barY = kind == .header ? textRect.maxY + 10 : textRect.minY - 10 - 40
        bar.frame = CGRect(x: min(textRect.minX, sheetRect.maxX - bw - 8), y: barY, width: bw, height: 40)
        outline.path = UIBezierPath(roundedRect: textRect.insetBy(dx: -6, dy: -4), cornerRadius: 4).cgPath
        if text.superview !== container {
            container.layer.addSublayer(outline)
            container.addSubview(text)
            container.addSubview(bar)
        }
    }

    func remove(from container: UIView) {
        outline.removeFromSuperlayer()
        text.removeFromSuperview()
        bar.removeFromSuperview()
    }

    /// A band typed from empty in a document with a default font (`TextDocument.defaultFont`) takes that family, as
    /// the document's paragraphs do (TextDocFont.swift): stored as the run's `font` (`PageBandText.band`). Bold and
    /// italic and the size stay; a band that has text goes on in its font, as UIKit types it. `replacingAll`: what is
    /// typed now replaces all of the band's text.
    private func applyDefaultFont(replacingAll: Bool = false) {
        guard let family = editor?.defaultFontFamily, replacingAll || text.textStorage.length == 0 else { return }
        let current = text.typingAttributes[.font] as? UIFont
        if let current, TextFonts.families.contains(current.familyName) { return }
        let traits = current?.fontDescriptor.symbolicTraits ?? []
        text.typingAttributes[.font] = TextFonts.font(family: family, size: Double(current?.pointSize ?? PageBandText.baseSize),
                                                      bold: traits.contains(.traitBold), italic: traits.contains(.traitItalic)) as UIFont
    }

    // MARK: UITextViewDelegate

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        if !replacement.isEmpty, range.location == 0, range.length == text.textStorage.length { applyDefaultFont(replacingAll: true) }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        let sel = textView.selectedRange
        PageBandText.markFields(textView.textStorage)
        textView.selectedRange = sel
        editor?.placeBandEditor()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        // Focus went elsewhere (a tap in the body): keep what was typed and close.
        editor?.endBandEditing()
    }
}

/// Holds the band editor over the document: touches outside the editor's views fall through to the document.
final class BandOverlayView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Taps in a sheet's top or bottom margin open the band editor.
@MainActor final class PageBandTapDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var editor: TextDocumentViewController?

    /// Only touches in a band reach it, so taps in the body never wait for it.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let editor, editor.canEditDirectly, let pageView = editor.pageView else { return false }
        return pageView.band(at: touch.location(in: editor.textView)) != nil
    }

    /// The text view's own taps (caret placement, word selection) wait for it, so a tap in a margin opens the band
    /// editor without also moving the caret in the body and taking the keyboard back.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer && other.view === editor?.textView
    }
}

extension TextDocumentViewController {
    /// Installed once in viewDidLoad, before the document says Pages or Pageless; the tap's delegate lets touches through
    /// only while the page view is on.
    func installBandEditing() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(bandTap(_:)))
        bandTapDelegate.editor = self
        tap.delegate = bandTapDelegate
        textView.addGestureRecognizer(tap)
    }

    @objc func bandTap(_ g: UITapGestureRecognizer) {
        guard let pageView, let hit = pageView.band(at: g.location(in: textView)) else { return }
        beginBandEditing(hit.kind, page: hit.page)
    }

    func beginBandEditing(_ kind: TextPageFormat.BandKind, page: Int) {
        guard canEditDirectly, let pageView, page < pageView.sheets.count else { return }
        if let current = bandEditor {
            if current.kind == kind, current.page == page { return }
            endBandEditing()
        }
        let e = PageBandEditor(kind: kind, page: page, editor: self)
        bandEditor = e
        pageView.editingBand = (kind, page)
        placeBandEditor()
        e.text.becomeFirstResponder()
        e.text.selectedRange = NSRange(location: e.text.textStorage.length, length: 0)
        let begin = "band: begin \(kind) page \(page) offset \(Int(textView.contentOffset.y)) text \(e.text.frame.integral)"
        debugNote(begin)
        // A footer sits at the sheet's bottom: once the keyboard is up, scroll it and its bar above the keyboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak e] in
            guard let self, let e, self.bandEditor === e else { return }
            let r = self.textView.convert(e.text.frame.union(e.bar.frame), from: self.bandOverlay).insetBy(dx: 0, dy: -16)
            // Not scrollRectToVisible: on this TextKit 2 view it scrolls by the layout's estimates, pages away.
            let tv = self.textView
            let visible = min(tv.bounds.height, (self.keyboardTop - self.textHost.frame.minY) / self.pageScale)
            var y = tv.contentOffset.y
            if r.maxY > y + visible { y = r.maxY - visible }
            if r.minY < y { y = r.minY }
            y = max(y, -tv.adjustedContentInset.top)
            self.debugNote("\(begin) | scroll to \(r.integral) from offset \(Int(tv.contentOffset.y)) to \(Int(y))")
            if abs(y - tv.contentOffset.y) > 0.5 { tv.setContentOffset(CGPoint(x: tv.contentOffset.x, y: y), animated: true) }
        }
    }

    func placeBandEditor() {
        guard let e = bandEditor, let pageView, e.page < pageView.sheets.count else { return }
        if bandOverlay.superview == nil { view.insertSubview(bandOverlay, aboveSubview: textHost) }
        bandOverlay.frame = textHost.frame
        e.place(on: pageView.sheets[e.page].frame, setup: pageView.geometry.setup, scale: pageScale, document: textView, in: bandOverlay)
    }

    func endBandEditing() {
        guard let e = bandEditor else { return }
        bandEditor = nil
        // Its commit is a band step for `setPageFormat`'s undo groups.
        closingBand = e
        e.commit()
        closingBand = nil
        e.remove(from: bandOverlay)
        pageView?.editingBand = nil
        pageView?.layoutBands()
    }
}
