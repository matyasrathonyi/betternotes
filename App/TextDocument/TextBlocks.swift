import UIKit
import NibFormat
import NibEditing
import NibTextLayout

/// How a text document's blocks become one attributed string for a TextKit 2 `UITextView` and back
/// (FORMAT.md section 11). One block is one paragraph. Paragraph attributes carry the block's type,
/// id, indent and check state; tables, dividers, images, tables of contents and columns are one
/// attachment character holding their block.
extension NSAttributedString.Key {
    static let nibBlockType = NSAttributedString.Key("nib.blockType")
    static let nibBlockID = NSAttributedString.Key("nib.blockID")
    static let nibIndent = NSAttributedString.Key("nib.indent")
    static let nibChecked = NSAttributedString.Key("nib.checked")
    static let nibCollapsed = NSAttributedString.Key("nib.collapsed")
    static let nibBlockExtra = NSAttributedString.Key("nib.blockExtra")
    static let nibInlineCode = NSAttributedString.Key("nib.inlineCode")
    static let nibInlineEquation = NSAttributedString.Key("nib.inlineEquation")
    static let nibRunExtra = NSAttributedString.Key("nib.runExtra")
    /// Comment anchors (FORMAT.md section 11, run field `comments`): the sorted ids of the comments over the characters.
    static let nibComments = NSAttributedString.Key("nib.comments")
    /// Suggested edits (run fields `suggestInsert`, `suggestDelete`): the suggestion's id.
    static let nibSuggestInsert = NSAttributedString.Key("nib.suggestInsert")
    static let nibSuggestDelete = NSAttributedString.Key("nib.suggestDelete")
    /// The block's paragraph formatting (`TextParagraphFormatBox`), on the whole paragraph; absent when it has none.
    static let nibParagraphFormat = NSAttributedString.Key("nib.paragraphFormat")
    /// A run's font family (`TextRun.font`, one of `TextFonts.families`) and size in points (`TextRun.size`). The
    /// `.font` attribute shows them; these are what is saved.
    static let nibFontFamily = NSAttributedString.Key("nib.runFontFamily")
    static let nibFontSize = NSAttributedString.Key("nib.runFontSize")
    /// Display only (TextPageView): how much space the page view added before this paragraph to push it to the next
    /// sheet. Never in the text storage.
    static let nibPagePush = NSAttributedString.Key("nib.pagePush")
    /// A conflict copy's mark (`ConflictMarkBox`, TextDocSync.swift): drawn with a bar, kept through edits.
    static let nibConflict = NSAttributedString.Key("nib.conflict")
    /// Table cells only: the stored formatting of these characters (`TextRunBox`, a `TextCellFormat` run without its
    /// range). The font, colour and line attributes show it; this is what is saved. Absent on plain characters.
    static let nibCellRun = NSAttributedString.Key("nib.cellRun")
}

/// A table cell run's formatting (start and length 0) carried through an attribute. Archivable, like
/// `TextParagraphFormatBox`, so UIKit can copy attributed cell text.
nonisolated final class TextRunBox: NSObject, NSSecureCoding, @unchecked Sendable {
    let value: TextRun
    init(_ value: TextRun) {
        var v = value
        v.start = 0
        v.length = 0
        self.value = v
    }
    override func isEqual(_ object: Any?) -> Bool { (object as? TextRunBox)?.value == value }
    override var hash: Int { value.hashValue }

    static var supportsSecureCoding: Bool { true }

    func encode(with coder: NSCoder) {
        if let data = try? JSONEncoder().encode(value) { coder.encode(data as NSData, forKey: "run") }
    }

    init?(coder: NSCoder) {
        guard let data = coder.decodeObject(of: NSData.self, forKey: "run") as Data?,
              let run = try? JSONDecoder().decode(TextRun.self, from: data) else { return nil }
        value = run
    }
}

/// Box for unknown JSON members carried through an attribute.
nonisolated final class JSONBox: NSObject, @unchecked Sendable {
    let value: JSONObject
    init(_ value: JSONObject) { self.value = value }
    override func isEqual(_ object: Any?) -> Bool { (object as? JSONBox)?.value == value }
}

/// A block's paragraph formatting carried through an attribute.
/// Archivable, so copying formatted text (UIKit may archive the attributes) works and keeps the format.
nonisolated final class TextParagraphFormatBox: NSObject, NSSecureCoding, @unchecked Sendable {
    let value: TextParagraphFormat
    init(_ value: TextParagraphFormat) { self.value = value }
    override func isEqual(_ object: Any?) -> Bool { (object as? TextParagraphFormatBox)?.value == value }
    override var hash: Int { value.hashValue }

    static var supportsSecureCoding: Bool { true }

    func encode(with coder: NSCoder) {
        if let a = value.align { coder.encode(a.rawValue as NSString, forKey: "align") }
        let numbers: [(String, Double?)] = [("lineSpacing", value.lineSpacing), ("spaceBefore", value.spaceBefore),
                                            ("spaceAfter", value.spaceAfter), ("firstLineIndent", value.firstLineIndent),
                                            ("hangingIndent", value.hangingIndent)]
        for (key, v) in numbers { if let v { coder.encode(NSNumber(value: v), forKey: key) } }
    }

    init?(coder: NSCoder) {
        func number(_ key: String) -> Double? { (coder.decodeObject(of: NSNumber.self, forKey: key))?.doubleValue }
        value = TextParagraphFormat(align: (coder.decodeObject(of: NSString.self, forKey: "align") as String?).map(TextAlign.init(rawValue:)),
                                    lineSpacing: number("lineSpacing"), spaceBefore: number("spaceBefore"),
                                    spaceAfter: number("spaceAfter"), firstLineIndent: number("firstLineIndent"),
                                    hangingIndent: number("hangingIndent"))
    }
}

@MainActor
enum TextStyles {
    static var textColor: UIColor { .label }
    nonisolated static let listIndent: CGFloat = 28

    /// A block's face. The named styles (Normal text, Title, Subtitle, Headings 1 to 3) take theirs from
    /// `TextNamedStyles` (NibKit), the table the paginator reads too.
    static func font(for type: TextBlockType) -> UIFont {
        if let named = TextNamedStyles.style(for: type) {
            return .systemFont(ofSize: named.size, weight: named.bold ? .bold : .regular)
        }
        return switch type {
        case .code, .equation: .monospacedSystemFont(ofSize: 15, weight: .regular)
        default: .systemFont(ofSize: 17)
        }
    }

    /// The paragraph style of a block: the numbers come from `TextLayoutStyle.paragraphMetrics` (NibKit), the rule the
    /// paginator lays pages out with, so the page view and the editor agree.
    static func paragraph(for type: TextBlockType, indent: Int, format: TextParagraphFormat = TextParagraphFormat()) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        let m = TextLayoutStyle.editor.paragraphMetrics(type: type, indent: indent, format: format)
        p.firstLineHeadIndent = m.firstLineHeadIndent
        p.headIndent = m.headIndent
        p.tailIndent = -m.tailInset
        p.paragraphSpacingBefore = m.spacingBefore
        p.paragraphSpacing = m.spacingAfter
        p.lineHeightMultiple = m.lineHeightMultiple
        // Without a stored alignment the paragraph keeps the natural alignment it always had (centred equations).
        if let a = format.align { p.alignment = alignment(a) } else if type == .equation { p.alignment = .center }
        // Core Text, which the paginator breaks lines with, has no line break strategy. None is TextKit's documented
        // default too (pageless keeps its look); stated so both sides name the same setting.
        p.lineBreakStrategy = []
        return p
    }

    static func alignment(_ a: TextAlign) -> NSTextAlignment {
        switch a {
        case .left: .left
        case .center: .center
        case .right: .right
        case .justified: .justified
        case .other: .natural
        }
    }

    /// Attributes of a block's paragraph (typing attributes too).
    static func attributes(for block: TextBlock) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            .font: font(for: block.type),
            .foregroundColor: block.type == .quote || TextNamedStyles.style(for: block.type)?.secondary == true
                ? UIColor.secondaryLabel : textColor,
            // Atomic blocks ignore paragraph formatting (FORMAT.md section 11), as the paginator does.
            .paragraphStyle: paragraph(for: block.type, indent: block.indent,
                                       format: block.type.isAtomic ? TextParagraphFormat() : block.paragraphFormat),
            .nibBlockType: block.type.rawValue,
            .nibBlockID: block.id,
        ]
        if !block.paragraphFormat.isEmpty { a[.nibParagraphFormat] = TextParagraphFormatBox(block.paragraphFormat) }
        if block.indent != 0 { a[.nibIndent] = block.indent }
        if let c = block.checked { a[.nibChecked] = c }
        if let c = block.collapsed { a[.nibCollapsed] = c }
        if !block.extra.isEmpty { a[.nibBlockExtra] = JSONBox(block.extra) }
        if let c = block.conflict { a[.nibConflict] = ConflictMarkBox(c) }
        if block.checked == true { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue; a[.foregroundColor] = UIColor.secondaryLabel }
        return a
    }

    // MARK: Table cells

    /// A run without formatting (no stored fields).
    static func isPlain(_ run: TextRun) -> Bool {
        run.bold == nil && run.italic == nil && run.underline == nil && run.strike == nil && run.rgba == nil && run.highlight == nil
            && run.link == nil && run.font == nil && run.size == nil && run.extra.isEmpty
    }

    /// A cell's paragraph: its alignment, no line break strategy (as the paginator breaks cells with Core Text).
    static func cellParagraph(_ align: TextAlign?) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        // As the paginator draws cells (`EditorBlockHeights.cellAlign`): justified shows left-aligned.
        p.alignment = alignment(EditorBlockHeights.cellAlign(align))
        p.lineBreakStrategy = []
        return p
    }

    /// The attributes of characters with `run`'s formatting in a cell. The faces come from NibKit
    /// (`EditorBlockHeights.tableCellFont`), the ones the paginator measures and draws cells with.
    static func cellAttributes(run: TextRun?, header: Bool, align: TextAlign?) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            .font: EditorBlockHeights.tableCellFont(header: header, run: run) as UIFont,
            .foregroundColor: run?.rgba?.uiColor ?? (run?.link != nil ? UIColor.link : textColor),
            .paragraphStyle: cellParagraph(align),
        ]
        guard let run, !isPlain(run) else { return a }
        if run.underline == true { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if run.strike == true { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let h = run.highlight { a[.backgroundColor] = h.uiColor }
        a[.nibCellRun] = TextRunBox(run)
        return a
    }

    /// A cell's text with its stored formatting (`TextCellFormat`).
    static func cellText(_ text: String, format: TextCellFormat, header: Bool) -> NSAttributedString {
        let s = NSMutableAttributedString(string: text, attributes: cellAttributes(run: nil, header: header, align: format.align))
        let len = s.length
        for run in format.runs {
            let start = max(0, min(run.start, len)), end = max(start, min(run.start + run.length, len))
            guard end > start else { continue }
            s.setAttributes(cellAttributes(run: run, header: header, align: format.align), range: NSRange(location: start, length: end - start))
        }
        return s
    }

    /// The stored formatting of a cell's text: its runs read from `nibCellRun`, and `align`.
    static func cellFormat(from text: NSAttributedString, align: TextAlign?) -> TextCellFormat {
        var runs: [TextRun] = []
        text.enumerateAttribute(.nibCellRun, in: NSRange(location: 0, length: text.length)) { v, r, _ in
            guard let box = v as? TextRunBox else { return }
            var run = box.value
            run.start = r.location
            run.length = r.length
            runs.append(run)
        }
        return TextCellFormat(runs: runs, align: align)
    }

    // MARK: Blocks to text

    static func attributedString(_ doc: TextDocument, assetRoot: URL?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, block) in doc.blocks.enumerated() {
            if i > 0 {
                // The newline belongs to the previous paragraph.
                out.append(NSAttributedString(string: "\n", attributes: attributes(for: doc.blocks[i - 1])))
            }
            out.append(paragraph(block, assetRoot: assetRoot))
        }
        if doc.blocks.isEmpty { out.append(NSAttributedString(string: "", attributes: attributes(for: TextBlock(type: .title)))) }
        return out
    }

    static func paragraph(_ block: TextBlock, assetRoot: URL?) -> NSAttributedString {
        let base = attributes(for: block)
        if block.type.isAtomic {
            let att = BlockAttachment(block: block, assetRoot: assetRoot)
            let s = NSMutableAttributedString(attachment: att)
            s.addAttributes(base, range: NSRange(location: 0, length: s.length))
            return s
        }
        let s = NSMutableAttributedString(string: block.text, attributes: base)
        let len = s.length
        for run in block.runs {
            let start = max(0, min(run.start, len)), end = max(start, min(run.start + run.length, len))
            guard end > start else { continue }
            let r = NSRange(location: start, length: end - start)
            let blockFont = base[.font] as? UIFont ?? .systemFont(ofSize: 17)
            let family = run.font.flatMap { TextFonts.families.contains($0) ? $0 : nil }
            let size = run.size.flatMap { TextFonts.sizeRange.contains($0) ? CGFloat($0) : nil }
            let font = runFont(block: blockFont, bold: run.bold == true, italic: run.italic == true, family: family, size: size)
            var a: [NSAttributedString.Key: Any] = [:]
            if run.bold == true || run.italic == true || family != nil || size != nil { a[.font] = font }
            // Saved as stored: a family this build does not offer, or a size out of range, is kept but not shown.
            if let f = run.font { a[.nibFontFamily] = f }
            if let z = run.size { a[.nibFontSize] = z }
            if run.underline == true { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.strike == true { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let c = run.rgba { a[.foregroundColor] = c.uiColor }
            if let h = run.highlight { a[.backgroundColor] = h.uiColor }
            if let link = run.link, link.kind == .url, let u = link.url.flatMap(URL.init(string:)) { a[.link] = u }
            if case .bool(true)? = run.extra["code"] {
                a[.nibInlineCode] = true
                a[.font] = UIFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                a[.backgroundColor] = UIColor.tertiarySystemFill
            }
            if case .bool(true)? = run.extra["equation"] {
                a[.nibInlineEquation] = true
                a[.font] = UIFont(name: "TimesNewRomanPS-ItalicMT", size: font.pointSize + 1) ?? font
            }
            let comments = run.commentIDs
            // Ids of overlapping runs add up. A `comments` value this build does not read (not all strings) stays as
            // it was, in the run's unknown fields.
            var readable = false
            if case .array(let raw)? = run.extra["comments"], raw.count == comments.count { readable = true }
            if !comments.isEmpty {
                let earlier = s.attribute(.nibComments, at: r.location, effectiveRange: nil) as? [String] ?? []
                a[.nibComments] = Array(Set(earlier + comments)).sorted()
            }
            if let id = run.suggestInsert { a[.nibSuggestInsert] = id }
            if let id = run.suggestDelete { a[.nibSuggestDelete] = id }
            let extra = run.extra.filter { $0.key != "code" && $0.key != "equation" && !($0.key == "comments" && readable)
                && !($0.key == "suggestInsert" && run.suggestInsert != nil) && !($0.key == "suggestDelete" && run.suggestDelete != nil) }
            if !extra.isEmpty { a[.nibRunExtra] = JSONBox(extra) }
            s.addAttributes(a, range: r)
        }
        return s
    }

    /// The face of a run: the block's font, or the run's family, at the run's size, with bold and italic added. A family
    /// face comes from `TextFonts.font` (NibKit), the call the paginator uses, so both sides draw the same glyphs.
    static func runFont(block: UIFont, bold: Bool, italic: Bool, family: String?, size: CGFloat?) -> UIFont {
        let blockTraits = block.fontDescriptor.symbolicTraits
        let pointSize = size ?? block.pointSize
        if let family {
            return TextFonts.font(family: family, size: Double(pointSize), bold: bold || blockTraits.contains(.traitBold),
                                  italic: italic || blockTraits.contains(.traitItalic)) as UIFont
        }
        var traits = blockTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let d = block.fontDescriptor.withSymbolicTraits(traits) ?? block.fontDescriptor
        return UIFont(descriptor: d, size: pointSize)
    }

    // MARK: Text to blocks

    /// Reads the blocks back. `fixIDs` gets the paragraph ranges whose id was a duplicate (a Return
    /// split a block) and their new ids, so the caller can write them into the text.
    /// `trailing` is the block of the empty paragraph after a final newline (it has no characters).
    static func document(from text: NSAttributedString, base: TextDocument, trailing: [NSAttributedString.Key: Any]? = nil,
                         fixIDs: (([(NSRange, String)]) -> Void)? = nil) -> TextDocument {
        var blocks: [TextBlock] = []
        var seen = Set<String>()
        var fixes: [(NSRange, String)] = []
        let ns = text.string as NSString
        var location = 0
        repeat {
            let pr = ns.paragraphRange(for: NSRange(location: location, length: 0))
            var content = pr
            if content.length > 0, ns.character(at: content.location + content.length - 1) == 10 { content.length -= 1 }
            let attrs = pr.length > 0 || text.length > location
                ? text.attributes(at: min(pr.location, max(0, text.length - 1)), effectiveRange: nil) : [:]
            var block = block(content, in: text, attrs: attrs)
            if blocks.isEmpty && block.type != .title && text.length > 0 && base.blocks.first?.type == .title {
                block.type = .title
            }
            if seen.contains(block.id) {
                // A split block: the new half is a block of its own, not the other device's version.
                block.id = UUID().uuidString
                block.conflict = nil
                fixes.append((pr, block.id))
            }
            seen.insert(block.id)
            blocks.append(block)
            location = pr.location + pr.length
        } while location < ns.length
        if ns.length > 0, ns.character(at: ns.length - 1) == 10 {
            let attrs = trailing ?? text.attributes(at: ns.length - 1, effectiveRange: nil)
            var b = block(NSRange(location: ns.length, length: 0), in: text, attrs: attrs)
            if seen.contains(b.id) { b.id = UUID().uuidString; b.conflict = nil }
            if b.type.isAtomic || b.type == .title { b.type = .paragraph }
            blocks.append(b)
        }
        if !fixes.isEmpty { fixIDs?(fixes) }
        var doc = base
        doc.blocks = blocks
        return doc
    }

    private static func block(_ r: NSRange, in text: NSAttributedString, attrs: [NSAttributedString.Key: Any]) -> TextBlock {
        let ns = text.string as NSString
        if r.length == 1, ns.character(at: r.location) == 0xFFFC,
           let att = text.attribute(.attachment, at: r.location, effectiveRange: nil) as? BlockAttachment {
            var b = att.block
            if let id = attrs[.nibBlockID] as? String { b.id = id }
            return b
        }
        let type = TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "paragraph")
        var block = TextBlock(id: attrs[.nibBlockID] as? String ?? UUID().uuidString,
                              type: type.isAtomic ? .paragraph : type, text: ns.substring(with: r))
        block.indent = attrs[.nibIndent] as? Int ?? 0
        block.checked = type == .check ? (attrs[.nibChecked] as? Bool ?? false) : nil
        block.collapsed = type == .toggle ? (attrs[.nibCollapsed] as? Bool) : nil
        block.extra = (attrs[.nibBlockExtra] as? JSONBox)?.value ?? [:]
        block.paragraphFormat = (attrs[.nibParagraphFormat] as? TextParagraphFormatBox)?.value ?? TextParagraphFormat()
        block.conflict = (attrs[.nibConflict] as? ConflictMarkBox)?.value
        block.runs = runs(in: text, range: r, type: type)
        return block
    }

    private static func runs(in text: NSAttributedString, range r: NSRange, type: TextBlockType) -> [TextRun] {
        guard r.length > 0 else { return [] }
        let baseFont = font(for: type)
        let baseBold = baseFont.fontDescriptor.symbolicTraits.contains(.traitBold)
        var out: [TextRun] = []
        text.enumerateAttributes(in: r) { a, sub, _ in
            var run = TextRun(start: sub.location - r.location, length: sub.length)
            if let f = a[.font] as? UIFont, a[.nibInlineCode] == nil, a[.nibInlineEquation] == nil {
                let t = f.fontDescriptor.symbolicTraits
                if t.contains(.traitBold) && !baseBold { run.bold = true }
                if t.contains(.traitItalic) { run.italic = true }
            }
            if (a[.underlineStyle] as? Int ?? 0) != 0 { run.underline = true }
            if type != .check, (a[.strikethroughStyle] as? Int ?? 0) != 0 { run.strike = true }
            if let c = a[.foregroundColor] as? UIColor, !isDefault(c, type: type) { run.rgba = RGBA(c) }
            if let h = a[.backgroundColor] as? UIColor, a[.nibInlineCode] == nil { run.highlight = RGBA(h) }
            if let u = a[.link] as? URL { run.link = TextLink(kind: .url, url: u.absoluteString) }
            if let u = a[.link] as? String { run.link = TextLink(kind: .url, url: u) }
            if a[.nibInlineCode] != nil { run.extra["code"] = .bool(true) }
            if a[.nibInlineEquation] != nil { run.extra["equation"] = .bool(true) }
            if let e = a[.nibRunExtra] as? JSONBox { run.extra.merge(e.value) { a, _ in a } }
            if let ids = a[.nibComments] as? [String], !ids.isEmpty, run.extra["comments"] == nil { run.commentIDs = ids }
            if let id = a[.nibSuggestInsert] as? String { run.suggestInsert = id }
            if let id = a[.nibSuggestDelete] as? String { run.suggestDelete = id }
            run.font = a[.nibFontFamily] as? String
            run.size = a[.nibFontSize] as? Double
            let plain = run.bold == nil && run.italic == nil && run.underline == nil && run.strike == nil && run.rgba == nil
                && run.highlight == nil && run.link == nil && run.font == nil && run.size == nil && run.extra.isEmpty
            if !plain { out.append(run) }
        }
        return out
    }

    private static func isDefault(_ c: UIColor, type: TextBlockType) -> Bool {
        c == textColor || c == UIColor.secondaryLabel || c == UIColor.label
    }
}

// MARK: Atomic blocks

/// An attachment that holds a whole block (table, divider, image, table of contents, columns) and
/// shows it with a live view.
nonisolated final class BlockAttachment: NSTextAttachment, @unchecked Sendable {
    var block: TextBlock
    let assetRoot: URL?
    /// Set by the editor: table edits, table of contents taps.
    nonisolated(unsafe) weak var host: BlockAttachmentHost?
    /// A table's rows measured at the last width (`EditorBlockHeights`), kept so typing in a cell measures one row.
    nonisolated(unsafe) private var tableCache: EditorBlockHeights.TableHeights?
    /// Page view only: room opened before these rows so each row sits on the sheet the paginator put it on
    /// (`PageViewPushes.tableGaps`), by row. Display only, never saved.
    nonisolated(unsafe) var tableGaps: [Int: CGFloat] = [:]
    /// While a column border is dragged: the widths shown (not saved until the drag ends).
    nonisolated(unsafe) var liveColumnWidths: [Double]?

    init(block: TextBlock, assetRoot: URL?) {
        self.block = block
        self.assetRoot = assetRoot
        super.init(data: nil, ofType: nil)
        // The editor hosts the block's live view itself (TextKit 2 in UITextView did not host
        // attachment views here); TextKit only reserves the space.
        allowsTextAttachmentView = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Inside the editor (a host is set) nothing is drawn: the editor's live view covers the space.
    /// Elsewhere the block view is rendered into the image.
    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                        textContainer: NSTextContainer?) -> UIImage? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let me = UncheckedRef(self)
        let size = bounds.size
        return MainActor.assumeIsolated {
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            if me.value.host != nil { return UIGraphicsImageRenderer(size: size, format: format).image { _ in } }
            let view = BlockViews.make(me.value)
            view.frame = CGRect(origin: .zero, size: size)
            view.setNeedsLayout()
            view.layoutIfNeeded()
            return UIGraphicsImageRenderer(size: size, format: format).image { ctx in view.layer.render(in: ctx.cgContext) }
        }
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        // The page view's column has no line fragment padding and is exactly the paginator's body width, which the
        // paginator measures images at (EditorBlockHeights); the pageless editor keeps its 4 pt.
        let me = UncheckedRef(self)
        let pages = MainActor.assumeIsolated { me.value.host?.showsPages ?? false }
        let width = max(100, proposedLineFragment.width - (pages ? 0 : 4))
        let h = MainActor.assumeIsolated { me.value.height(width: width) }
        // An attachment sits on the baseline and TextKit adds the font's descent under it. In the page view the block
        // reaches down into the descent instead, so its line is exactly its height, as the paginator measures it.
        let descent = pages ? min(0, (attributes[.font] as? UIFont)?.descender ?? 0) : 0
        return CGRect(x: 0, y: descent, width: width, height: h)
    }

    /// The table's rows at `width`, by the rule the paginator uses: cells wrap and a row takes its tallest cell.
    /// On an iPhone a table is measured at least `TableBlockView.phoneMinColumn` a column wide and scrolls sideways
    /// in its block (`TableBlockView.contentWidth`); display only, the stored table does not change.
    @MainActor func tableHeights(width: CGFloat) -> EditorBlockHeights.TableHeights {
        let columns = EditorBlockHeights.tableGrid(block.rows).first?.count ?? 1
        let content = TableBlockView.contentWidth(columns: columns, width: width)
        var b = block
        if let live = liveColumnWidths { b.columnWidths = live }
        let t = EditorBlockHeights.tableHeights(b, width: Double(content), reusing: tableCache)
        tableCache = t
        return t
    }

    @MainActor static func columnsHeight(_ columns: [[TextBlock]], width: CGFloat) -> CGFloat {
        ColumnsBlockView.height(columns, width: width)
    }

    /// Heights shared with the paginator (`EditorBlockHeights`, NibKit). In the page view an image taller than a
    /// page's body is scaled to fit it, as the paginator does; the pageless editor shows it whole.
    @MainActor func height(width: CGFloat) -> CGFloat {
        switch block.type {
        case .divider: return EditorBlockHeights.dividerHeight
        case .pageBreak: return EditorBlockHeights.pageBreakHeight
        case .table:
            let t = tableHeights(width: width)
            return CGFloat(t.height) + tableGaps.filter { $0.key > 0 && $0.key < t.grid.count }.values.reduce(0, +)
        case .image:
            let s = block.pixelSize.map { CGSize(width: $0.w, height: $0.h) }
            let maxHeight: Double? = host?.pageBodyHeight.map(Double.init)
            return EditorBlockHeights.imageSize(pixelSize: s, width: Double(width), maxHeight: maxHeight).height
        case .toc: return EditorBlockHeights.tocHeight(entries: host?.headings.count ?? 1)
        case .columns:
            // The page view measures with Core Text, as the paginator does; the pageless editor keeps UIKit's measure.
            if host?.showsPages == true { return EditorBlockHeights.columnsHeight(block.columns ?? [], width: Double(width)) }
            return Self.columnsHeight(block.columns ?? [], width: width)
        default: return 30
        }
    }
}

@MainActor protocol BlockAttachmentHost: AnyObject {
    var headings: [(id: String, level: Int, text: String)] { get }
    /// The page body's height in the page view (an image is scaled to fit it); nil in the pageless editor.
    var pageBodyHeight: CGFloat? { get }
    /// The editor shows the document on sheets (TextPageView.swift): blocks measure as the paginator does.
    var showsPages: Bool { get }
    func attachmentChanged(_ attachment: BlockAttachment)
    /// The block's height changed (a table row added, a column grew): lay it out again.
    func attachmentResized(_ attachment: BlockAttachment)
    func jumpToBlock(_ id: String)
    /// The undo manager table cell edits register with (the document's).
    var activeUndo: UndoManager { get }
    /// The live view showing `attachment` now, if any (the editor makes a new one when a block comes back).
    func tableView(for attachment: BlockAttachment) -> TableBlockView?
    /// A character is about to go into a table cell: inline Markdown typing looks at it (TextMarkdownInline.swift).
    /// True when it took the character in with a conversion.
    func markdownCellTyped(_ table: TableBlockView, cell: TableCellTextView, text: String, range: NSRange) -> Bool
    /// A table cell began or ended editing, or its selection changed: the format controls follow it.
    func tableCellFocusChanged(_ table: TableBlockView, cell: TableCellTextView?)
    /// Table and column cells take edits (Editing mode of a writable document; Suggesting and Viewing do not).
    var canEditBlocks: Bool { get }
    /// The document's default font (`TextDocument.defaultFont`) when this build offers it: text typed into an empty
    /// table cell takes it, as text typed into an empty paragraph does (TextDocFont.swift).
    var defaultFontFamily: String? { get }
}

@MainActor enum BlockViews {
    static func make(_ att: BlockAttachment) -> UIView {
        switch att.block.type {
        case .divider: return DividerBlockView()
        case .pageBreak: return PageBreakBlockView()
        case .table: return TableBlockView(attachment: att)
        case .image: return ImageBlockView(attachment: att)
        case .toc: return TocBlockView(attachment: att)
        default: return ColumnsBlockView(attachment: att)
        }
    }
}

/// A page break (Cmd-Return): a dashed line with its name. In the page view
/// it ends its sheet and the next block starts the next one; PDF export draws nothing for it.
final class PageBreakBlockView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let label = UILabel()
        label.text = "Page break"
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        accessibilityLabel = "Page break"
        accessibilityIdentifier = "textdoc.pageBreak"
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let labelW = (subviews.first?.intrinsicContentSize.width ?? 60) + 16
        ctx.setStrokeColor(UIColor.separator.cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        let y = bounds.midY
        ctx.strokeLineSegments(between: [CGPoint(x: 0, y: y), CGPoint(x: bounds.midX - labelW / 2, y: y),
                                         CGPoint(x: bounds.midX + labelW / 2, y: y), CGPoint(x: bounds.maxX, y: y)])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }
}

final class DividerBlockView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let line = UIView()
        line.backgroundColor = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     line.centerYAnchor.constraint(equalTo: centerYAnchor), line.heightAnchor.constraint(equalToConstant: 1)])
        accessibilityLabel = "Divider"
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// A table whose cells are typed in place (2 x 2 at first). Long press a cell for
/// Add Row, Add Column, Delete Row, Delete Column.
///
/// Cells wrap: each row is as tall as its tallest cell (`EditorBlockHeights.tableHeights`, the rule
/// the paginator shares), and typing grows the row in place. In the page view a table the paginator split across pages
/// opens a gap between two rows (`BlockAttachment.tableGaps`) and shows one bordered piece per sheet.
final class TableBlockView: UIView, UITextViewDelegate {
    /// The page view gaps the rows were last laid out with (`layoutBlockViews` lays the table out again when they change).
    private(set) var laidOutGaps: [Int: CGFloat]?
    private(set) weak var attachment: BlockAttachment?
    /// iPhone only: holds the pieces and cells, and scrolls when the table is wider than its block (more columns than
    /// fit at `phoneMinColumn`). On iPad the pieces and cells stay in this view, as before.
    private let scroller = UIScrollView()
    private var cellHost: UIView { PhoneLayout.isOn ? scroller : self }

    /// iPhone (`PhoneLayout`): no column narrower than this; more columns than fit make the table scroll sideways.
    static let phoneMinColumn: CGFloat = 90

    /// The width a table is laid out at: the block's, or on an iPhone wide enough for `phoneMinColumn` columns.
    @MainActor static func contentWidth(columns: Int, width: CGFloat) -> CGFloat {
        // Phones never show pages (`TextPageView.shows`).
        guard PhoneLayout.isOn else { return width }
        return max(width, CGFloat(max(1, columns)) * phoneMinColumn)
    }
    /// One bordered piece per sheet the table runs over (one when it is not split). Behind the cells.
    private var pieces: [TablePieceView] = []
    private var cells: [[TableCellTextView]] = []
    /// The header row again at the top of each later sheet piece (`TextBlock.repeatHeader`), shown, not editable.
    private var headerCopies: [[UITextView]] = []
    /// One drag handle on each border between two columns.
    private var handles: [ColumnHandle] = []
    private var dragStart: [Double]?
    #if DEBUG
    /// `textdoc.table.fit`: "fits", or the first cell whose text is taller than its row (UI tests).
    private let fitProbe = UILabel(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
    #endif

    init(attachment: BlockAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
        if PhoneLayout.isOn {
            scroller.showsVerticalScrollIndicator = false
            scroller.alwaysBounceVertical = false
            scroller.isScrollEnabled = false
            scroller.contentInsetAdjustmentBehavior = .never
            scroller.accessibilityIdentifier = "textdoc.table.scroll"
            addSubview(scroller)
        }
        rebuild()
        accessibilityIdentifier = "textdoc.table"
        #if DEBUG
        fitProbe.alpha = 0.02
        fitProbe.isAccessibilityElement = true
        fitProbe.accessibilityIdentifier = "textdoc.table.fit"
        addSubview(fitProbe)
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var grid: [[String]] { EditorBlockHeights.tableGrid(attachment?.block.rows) }
    private var formats: [[TextCellFormat]] { EditorBlockHeights.tableFormats(attachment?.block.cellFormats, grid: grid) }

    /// The table's block id and the frames of its sheet pieces in this view (the page view's check).
    var blockID: String? { attachment?.block.id }
    var pieceFrames: [CGRect] { pieces.map(\.frame) }

    /// New cells for a new shape (a row or column added or deleted). Typing never rebuilds, so the caret stays.
    fileprivate func rebuild() {
        // Old cells leave for good: a typing undo that UIKit still holds for one of them must not write into the table
        // under its old row and column.
        cells.joined().forEach { $0.delegate = nil; $0.table = nil; $0.removeFromSuperview() }
        // A new shape: the header copies are made again with the new columns.
        headerCopies.joined().forEach { $0.removeFromSuperview() }
        headerCopies = []
        let cellFormats = formats
        cells = grid.enumerated().map { r, row in
            row.enumerated().map { c, value in
                let t = TableCellTextView()
                SpellMarkUndo.configure(t, .documentCell)
                Self.show(cellFormats[r][c], text: value, header: r == 0, in: t)
                t.backgroundColor = .clear
                t.isScrollEnabled = false
                t.textContainer.lineFragmentPadding = 0
                let border = r == 0 ? EditorBlockHeights.tableBorder / 2 : 0
                t.textContainerInset = UIEdgeInsets(top: EditorBlockHeights.tableCellPaddingY + border, left: EditorBlockHeights.tableCellPaddingX,
                                                    bottom: EditorBlockHeights.tableCellPaddingY, right: EditorBlockHeights.tableCellPaddingX)
                t.tag = r * 1000 + c
                t.table = self
                t.delegate = self
                t.accessibilityIdentifier = "textdoc.table.cell.\(r).\(c)"
                t.addInteraction(UIContextMenuInteraction(delegate: self))
                cellHost.addSubview(t)
                return t
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let attachment, bounds.width > 0, !cells.isEmpty else { return }
        let t = attachment.tableHeights(width: bounds.width)
        let content = CGFloat(t.width)
        if PhoneLayout.isOn {
            if scroller.frame != bounds { scroller.frame = bounds }
            let size = CGSize(width: content, height: bounds.height)
            if scroller.contentSize != size { scroller.contentSize = size }
            let scrolls = content > bounds.width + 0.5
            if scroller.isScrollEnabled != scrolls {
                scroller.isScrollEnabled = scrolls
                scroller.showsHorizontalScrollIndicator = scrolls
                if !scrolls { scroller.contentOffset = .zero }
            }
        }
        let heights = t.rowHeights.map { CGFloat($0) }
        let widths = t.columnWidths.map { CGFloat($0) }
        var lefts: [CGFloat] = [0]
        for w in widths { lefts.append(lefts.last! + w) }
        let gaps = attachment.tableGaps
        laidOutGaps = gaps
        let repeats = EditorBlockHeights.repeatsHeader(attachment.block)
        // Rows in sheet pieces: a gap before a row starts a new piece.
        var spans: [(top: CGFloat, rows: Range<Int>)] = []
        var y: CGFloat = 0
        var start = 0
        var tops: [CGFloat] = []
        for r in heights.indices {
            if r > 0, let g = gaps[r], g > 0 {
                spans.append((tops[start], start..<r))
                y += g
                start = r
            }
            tops.append(y)
            y += heights[r]
        }
        spans.append((tops[start], start..<heights.count))
        while pieces.count < spans.count {
            let p = TablePieceView()
            cellHost.insertSubview(p, at: 0)
            pieces.append(p)
        }
        while pieces.count > spans.count { pieces.removeLast().removeFromSuperview() }
        // A later piece of a table that repeats its header opens with the header row, in the gap above its rows
        // (`PageViewPushes.tableGaps` leaves the room).
        let headerH = heights[0]
        var copyTops: [CGFloat] = []
        for (i, (piece, span)) in zip(pieces, spans).enumerated() {
            let lead: CGFloat = i > 0 && repeats ? headerH : 0
            var rowTops = span.rows.map { tops[$0] - span.top + lead }
            var rowHeights = span.rows.map { heights[$0] }
            if lead > 0 {
                rowTops.insert(0, at: 0)
                rowHeights.insert(headerH, at: 0)
                copyTops.append(span.top - lead)
            }
            let height = (rowTops.last ?? 0) + (rowHeights.last ?? 0)
            piece.frame = CGRect(x: 0, y: span.top - lead, width: content, height: height)
            piece.update(rowTops: rowTops, rowHeights: rowHeights, header: span.rows.lowerBound == 0 || lead > 0,
                         borders: Array(lefts.dropFirst().dropLast()))
        }
        layoutHeaderCopies(tops: copyTops, lefts: lefts, height: headerH)
        layoutHandles(lefts: lefts, height: bounds.height)
        var fit = "fits"
        for (r, row) in cells.enumerated() where r < heights.count {
            for (c, cell) in row.enumerated() {
                guard c < widths.count else { continue }
                let frame = CGRect(x: lefts[c], y: tops[r], width: widths[c], height: heights[r])
                if cell.frame != frame { cell.frame = frame }
                #if DEBUG
                let need = cell.sizeThatFits(CGSize(width: widths[c], height: .greatestFiniteMagnitude)).height
                if fit == "fits", need > heights[r] + 0.5 { fit = "cell \(r).\(c) needs \(need) in \(heights[r])" }
                #endif
            }
        }
        #if DEBUG
        fitProbe.accessibilityLabel = fit
        #endif
    }

    /// The header row's copies at `tops` (one set per later sheet piece), showing the header cells' text.
    private func layoutHeaderCopies(tops: [CGFloat], lefts: [CGFloat], height: CGFloat) {
        while headerCopies.count > tops.count { headerCopies.removeLast().forEach { $0.removeFromSuperview() } }
        while headerCopies.count < tops.count {
            let i = headerCopies.count
            headerCopies.append((cells.first ?? []).indices.map { c in
                let v = UITextView()
                v.isEditable = false
                v.isSelectable = false
                v.isScrollEnabled = false
                v.isUserInteractionEnabled = false
                v.backgroundColor = .clear
                v.textContainer.lineFragmentPadding = 0
                v.textContainerInset = UIEdgeInsets(top: EditorBlockHeights.tableCellPaddingY + EditorBlockHeights.tableBorder / 2,
                                                    left: EditorBlockHeights.tableCellPaddingX, bottom: EditorBlockHeights.tableCellPaddingY,
                                                    right: EditorBlockHeights.tableCellPaddingX)
                v.accessibilityIdentifier = "textdoc.table.repeat.\(i).\(c)"
                cellHost.addSubview(v)
                return v
            })
        }
        for (copies, top) in zip(headerCopies, tops) {
            for (c, v) in copies.enumerated() where c + 1 < lefts.count {
                let frame = CGRect(x: lefts[c], y: top, width: lefts[c + 1] - lefts[c], height: height)
                if v.frame != frame { v.frame = frame }
                if let first = cells.first, c < first.count, let shown = first[c].attributedText, v.attributedText != shown {
                    v.attributedText = shown
                }
            }
        }
    }

    // MARK: Column widths

    /// A handle on each inner column border, on top of the cells: drag it (touch, Pencil or pointer) to widen one
    /// column and narrow its neighbour.
    private func layoutHandles(lefts: [CGFloat], height: CGFloat) {
        let borders = Array(lefts.dropFirst().dropLast())
        let editable = attachment?.host?.canEditBlocks == true
        while handles.count > borders.count { handles.removeLast().removeFromSuperview() }
        while handles.count < borders.count {
            let h = ColumnHandle()
            h.index = handles.count
            h.accessibilityIdentifier = "textdoc.table.columnBorder.\(handles.count)"
            h.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragBorder(_:))))
            cellHost.addSubview(h)
            handles.append(h)
        }
        for (h, x) in zip(handles, borders) {
            let frame = CGRect(x: x - ColumnHandle.width / 2, y: 0, width: ColumnHandle.width, height: height)
            if h.frame != frame { h.frame = frame }
            h.isHidden = !editable
            cellHost.bringSubviewToFront(h)
        }
    }

    @objc private func dragBorder(_ g: UIPanGestureRecognizer) {
        guard let att = attachment, att.host?.canEditBlocks == true, let handle = g.view as? ColumnHandle, bounds.width > 0 else { return }
        let c = handle.index
        switch g.state {
        case .began:
            dragStart = att.tableHeights(width: bounds.width).columnWidths
        case .changed, .ended:
            guard var w = dragStart, c + 1 < w.count else { return }
            let pair = w[c] + w[c + 1]
            let minW = min(EditorBlockHeights.tableMinColumnWidth, pair / 2)
            let left = min(max(minW, w[c] + Double(g.translation(in: self).x)), pair - minW)
            w[c] = left
            w[c + 1] = pair - left
            if g.state == .ended {
                // A drag that ends where it started changes nothing and adds no undo step.
                if w == dragStart { cancelDrag() } else { commitColumnWidths(w) }
                return
            }
            let before = att.tableHeights(width: bounds.width).rowHeights
            att.liveColumnWidths = w
            if att.tableHeights(width: bounds.width).rowHeights != before { att.host?.attachmentResized(att) }
            setNeedsLayout()
            layoutIfNeeded()
        default:
            cancelDrag()
        }
    }

    /// A drag that commits nothing: the stored widths are shown again, and the rows take their heights back.
    private func cancelDrag() {
        guard let att = attachment else { return }
        let wasLive = att.liveColumnWidths != nil
        att.liveColumnWidths = nil
        dragStart = nil
        if wasLive { att.host?.attachmentResized(att) }
        setNeedsLayout()
    }

    /// Saves dragged widths as the table's relative widths (`columnWidths`, summing to 1). Undoable.
    private func commitColumnWidths(_ points: [Double]) {
        guard let att = attachment else { return }
        let total = points.reduce(0, +)
        guard total > 0 else { return }
        let old = att.block.columnWidths
        att.block.columnWidths = points.map { ($0 / total * 10_000).rounded() / 10_000 }
        att.liveColumnWidths = nil
        dragStart = nil
        registerFieldUndo(\.columnWidths, old: old, name: "Column Width")
        att.host?.attachmentChanged(att)
        // Always laid out again: the page view's gaps and header copies follow the committed widths, even when the
        // last move event already gave the rows their heights.
        att.host?.attachmentResized(att)
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// Undo for a change of one of the table's own fields (column widths, repeat header): undo puts `old` back, redo
    /// the value it replaced. Only that field changes, so typing done since is never taken back with it. Held by the
    /// attachment, as format undo is: the table's view may be a new one by the time it runs.
    private func registerFieldUndo<T>(_ field: WritableKeyPath<TextBlock, T>, old: T, name: String) {
        guard let att = attachment else { return }
        Self.registerFieldUndo(att, field, old: old, name: name)
    }

    private static func registerFieldUndo<T>(_ att: BlockAttachment, _ field: WritableKeyPath<TextBlock, T>, old: T, name: String) {
        guard let undo = att.host?.activeUndo else { return }
        let shape = TableEdit.rectangular(att.block.rows ?? []).first?.count ?? 0
        undo.registerUndo(withTarget: att) { att in
            // Viewing does not undo (an undo there would change the document); Suggesting undoes as Editing does.
            guard (att.host as? TextDocumentViewController)?.canEdit ?? true else { return }
            // Widths are per column: after a column was added or deleted (and not undone) they no longer fit.
            guard (TableEdit.rectangular(att.block.rows ?? []).first?.count ?? 0) == shape else { return }
            let current = att.block[keyPath: field]
            att.block[keyPath: field] = old
            att.liveColumnWidths = nil
            registerFieldUndo(att, field, old: current, name: name)
            att.host?.tableView(for: att)?.setNeedsLayout()
            att.host?.attachmentChanged(att)
            att.host?.attachmentResized(att)
        }
        undo.setActionName(name)
    }

    /// Repeat Header Row on or off (on by default). Undoable.
    func setRepeatHeader(_ on: Bool) {
        guard let att = attachment else { return }
        let old = att.block.repeatHeader
        att.block.repeatHeader = on ? nil : false
        registerFieldUndo(\.repeatHeader, old: old, name: "Repeat Header Row")
        setNeedsLayout()
        att.host?.attachmentChanged(att)
        att.host?.attachmentResized(att)
    }

    var repeatsHeader: Bool { attachment.map { EditorBlockHeights.repeatsHeader($0.block) } ?? false }
    var cellCount: (rows: Int, columns: Int) { (cells.count, cells.first?.count ?? 0) }

    // MARK: Rows and columns (the cell menu, Tab, the Mac's Format menu)

    /// Runs a row or column edit for the cell being edited and keeps the caret in a cell.
    func runTableEdit(_ edit: TableEdit, from cell: TableCellTextView) {
        guard owns(cell) else { return }
        let r = cell.tag / 1000, c = cell.tag % 1000
        change(edit)
        let target: (Int, Int) = switch edit {
        case .addRow: (r + 1, c)
        case .addColumn: (r, c + 1)
        case .deleteRow: (min(r, cells.count - 1), c)
        case .deleteColumn: (r, min(c, (cells.first?.count ?? 1) - 1))
        }
        focus(row: target.0, column: target.1)
    }

    func focus(row: Int, column: Int, atEnd: Bool = true) {
        guard row >= 0, row < cells.count, column >= 0, column < cells[row].count else { return }
        let next = cells[row][column]
        next.lastTouch = nil
        next.becomeFirstResponder()
        next.selectedRange = NSRange(location: atEnd ? (next.text as NSString).length : 0, length: 0)
    }

    /// Tab: the next cell, and in the last cell a new row. Shift-Tab: the previous cell.
    func tab(from cell: TableCellTextView, back: Bool) {
        guard owns(cell) else { return }
        let r = cell.tag / 1000, c = cell.tag % 1000
        let columns = cells.first?.count ?? 1
        let index = r * columns + c + (back ? -1 : 1)
        if index < 0 { return }
        if index >= cells.count * columns {
            runTableEdit(.addRow(after: r), from: cell)
            focus(row: r + 1, column: 0)
            return
        }
        focus(row: index / columns, column: index % columns)
    }

    /// The caret goes where the cell was touched (UIKit put it at the start of a cell inside the document's text view).
    func textViewDidBeginEditing(_ textView: UITextView) {
        attachment?.host?.tableCellFocusChanged(self, cell: textView as? TableCellTextView)
        guard let cell = textView as? TableCellTextView, let p = cell.lastTouch else { return }
        cell.lastTouch = nil
        DispatchQueue.main.async {
            guard let at = cell.closestPosition(to: p) else { return }
            cell.selectedTextRange = cell.textRange(from: at, to: at)
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        (textView as? TableCellTextView)?.fontPicked = false
        attachment?.host?.tableCellFocusChanged(self, cell: nil)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard textView.isFirstResponder else { return }
        attachment?.host?.tableCellFocusChanged(self, cell: textView as? TableCellTextView)
    }

    func textViewDidChange(_ textView: UITextView) {
        guard let att = attachment, cells.joined().contains(where: { $0 === textView }) else { return }
        let row = textView.tag / 1000, col = textView.tag % 1000
        var rows = grid
        guard row < rows.count, col < rows[row].count else { return }
        let before = bounds.width > 0 ? att.tableHeights(width: bounds.width).rowHeights : []
        rows[row][col] = textView.text ?? ""
        att.block.rows = rows
        // The runs follow the typed characters (they carry `nibCellRun`).
        Self.carryRuns(in: textView, header: row == 0)
        let stored = att.block.cellFormat(row: row, column: col)
        var typed = stored
        typed.runs = TextStyles.cellFormat(from: textView.attributedText ?? NSAttributedString(), align: stored.align).runs
        if typed != stored { att.block.setCellFormat(typed, row: row, column: col) }
        att.host?.attachmentChanged(att)
        // The format controls again, now that the runs are carried (UIKit's selection change came before them).
        if textView.isFirstResponder, let cell = textView as? TableCellTextView { att.host?.tableCellFocusChanged(self, cell: cell) }
        // A row that grew or shrank: the paragraph is laid out again (the view's frame follows) and the rows move.
        if bounds.width > 0, att.tableHeights(width: bounds.width).rowHeights != before { att.host?.attachmentResized(att) }
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// A cell menu edit (`TableEdit`, NibKit): rows of different lengths are squared first, so a foreign or badly
    /// merged table never traps (release QA C1); a valid table is edited as before.
    fileprivate func change(_ edit: TableEdit) {
        guard attachment?.host?.canEditBlocks ?? true else { return }
        let old = attachment?.block.rows ?? [["", ""], ["", ""]]
        guard let att = attachment, let rows = edit.apply(to: old) else { return }
        let oldRows = att.block.rows, oldFormats = att.block.cellFormats, oldWidths = att.block.columnWidths
        att.block.cellFormats = edit.apply(toFormats: att.block.cellFormats, rows: old)
        att.block.columnWidths = edit.apply(toWidths: att.block.columnWidths, columns: TableEdit.rectangular(old).first?.count ?? 0)
        att.block.rows = rows
        Self.registerShapeUndo(att, rows: oldRows, formats: oldFormats, widths: oldWidths, name: edit.undoName)
        rebuild()
        att.host?.attachmentChanged(att)
        att.host?.attachmentResized(att)
    }

    /// Undo for a row or column edit: the rows, cell formats and widths before it come back together. Held by the
    /// attachment, as format and field undo are.
    private static func registerShapeUndo(_ att: BlockAttachment, rows: [[String]]?, formats: [[TextCellFormat]]?,
                                          widths: [Double]?, name: String) {
        guard let undo = att.host?.activeUndo else { return }
        undo.registerUndo(withTarget: att) { att in
            let current = (rows: att.block.rows, formats: att.block.cellFormats, widths: att.block.columnWidths)
            att.block.rows = rows
            att.block.cellFormats = formats
            att.block.columnWidths = widths
            att.liveColumnWidths = nil
            registerShapeUndo(att, rows: current.rows, formats: current.formats, widths: current.widths, name: name)
            att.host?.tableView(for: att)?.rebuild()
            att.host?.attachmentChanged(att)
            att.host?.attachmentResized(att)
        }
        undo.setActionName(name)
    }

    // MARK: Find and word count (TextDocFind.swift, TextDocWordCount.swift)

    /// The cell being edited: its row, column and selected UTF-16 range.
    func focusedSelection() -> (row: Int, column: Int, range: Range<Int>)? {
        guard let t = cells.joined().first(where: \.isFirstResponder) else { return nil }
        let r = t.selectedRange
        return (t.tag / 1000, t.tag % 1000, r.location..<(r.location + r.length))
    }

    /// The text selected in the cell being edited, if any.
    var selectedText: String? {
        guard let t = cells.joined().first(where: \.isFirstResponder), t.selectedRange.length > 0 else { return nil }
        let ns = (t.text ?? "") as NSString
        guard NSMaxRange(t.selectedRange) <= ns.length else { return nil }
        return ns.substring(with: t.selectedRange)
    }

    /// A found range's rectangles in its cell (a cell wraps, so a match can take more than one line).
    func rects(row: Int, column: Int, range: Range<Int>) -> (UIView, [CGRect])? {
        guard row < cells.count, column < cells[row].count else { return nil }
        let t = cells[row][column]
        guard range.upperBound <= ((t.text ?? "") as NSString).length,
              let start = t.position(from: t.beginningOfDocument, offset: range.lowerBound),
              let end = t.position(from: start, offset: range.count), let r = t.textRange(from: start, to: end) else { return nil }
        let rects = t.selectionRects(for: r).map(\.rect).filter { $0.width > 0 && $0.height > 0 }
        return rects.isEmpty ? nil : (t, rects)
    }

    /// The cells show the block's rows again after a replace; the rows take their new heights.
    func refreshFromBlock() {
        let grid = grid, formats = formats
        for (r, row) in cells.enumerated() where r < grid.count {
            for (c, cell) in row.enumerated() where c < grid[r].count {
                let shown = TextStyles.cellFormat(from: cell.attributedText ?? NSAttributedString(), align: formats[r][c].align)
                if cell.text != grid[r][c] || shown.runs != formats[r][c].runs || cell.alignmentShown != formats[r][c].align {
                    Self.show(formats[r][c], text: grid[r][c], header: r == 0, in: cell)
                }
            }
        }
        setNeedsLayout()
    }

    /// Shows `text` with `format` in `cell`. When the characters are already there only the attributes change, so the
    /// cell's caret and its typing undo stay; otherwise the text is replaced and the selection kept where it fits.
    static func show(_ format: TextCellFormat, text: String, header: Bool, in cell: TableCellTextView) {
        let styled = TextStyles.cellText(text, format: format, header: header)
        let plain = TextStyles.cellAttributes(run: nil, header: header, align: format.align)
        // What an emptied cell types with (UIKit falls back to the view's own font and alignment).
        cell.font = plain[.font] as? UIFont
        cell.textColor = TextStyles.textColor
        cell.textAlignment = (plain[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .left
        cell.alignmentShown = format.align
        let typingBefore = cell.typingAttributes
        defer {
            if styled.length == 0 {
                cell.typingAttributes = plain
            } else if cell.isFirstResponder {
                var t = typingBefore
                t[.paragraphStyle] = plain[.paragraphStyle]
                cell.typingAttributes = t
            }
        }
        if cell.text == text, cell.textStorage.length == styled.length {
            let sel = cell.selectedRange
            let storage = cell.textStorage
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { a, r, _ in storage.setAttributes(a, range: r) }
            storage.endEditing()
            cell.selectedRange = sel
        } else {
            let sel = cell.selectedRange
            cell.attributedText = styled
            if cell.isFirstResponder, NSMaxRange(sel) <= styled.length { cell.selectedRange = sel }
        }
    }

    // MARK: Formatting (the format bar, the phone sheet, the Mac's Format menu)

    /// The cell being typed in.
    var editingCell: TableCellTextView? { cells.joined().first(where: \.isFirstResponder) }

    func owns(_ cell: TableCellTextView) -> Bool { cells.joined().contains { $0 === cell } }

    /// What the controls show for `cell`: the run at the selection's start (at a caret, what typing uses) and the
    /// cell's alignment.
    func formatState(of cell: TableCellTextView) -> (run: TextRun, align: TextAlign?) {
        let sel = cell.selectedRange
        let storage = cell.textStorage
        let attrs = sel.length > 0 && sel.location < storage.length ? storage.attributes(at: sel.location, effectiveRange: nil)
                                                                    : cell.typingAttributes
        let r = cell.tag / 1000, c = cell.tag % 1000
        var run = (attrs[.nibCellRun] as? TextRunBox)?.value ?? TextRun(start: 0, length: 0)
        // UIKit types on in the face of the character before the caret but drops its run (`nibCellRun`) from what it
        // types and from the typing attributes. The cell's stored runs keep it: the run that ends at or covers the
        // caret is what typing goes on with, when the typing face is that run's (a pick for the caret has its own).
        if sel.length == 0, attrs[.nibCellRun] == nil, sel.location > 0, let typingFont = attrs[.font] as? UIFont,
           let stored = attachment?.block.cellFormat(row: r, column: c).runs.last(where: {
               $0.start < sel.location && sel.location <= $0.start + $0.length }),
           (EditorBlockHeights.tableCellFont(header: r == 0, run: stored) as UIFont).fontName == typingFont.fontName {
            run = stored
        }
        return (run, attachment?.block.cellFormat(row: r, column: c).align)
    }

    /// Changes the character formatting of the selection in `cell`, or what is typed next at a caret. Undoable.
    func changeRuns(in cell: TableCellTextView, name: String, _ change: (inout TextRun) -> Void) {
        guard let att = attachment, owns(cell) else { return }
        let r = cell.tag / 1000, c = cell.tag % 1000
        let header = r == 0, align = att.block.cellFormat(row: r, column: c).align
        let sel = cell.selectedRange
        guard sel.length > 0 else {
            var run = formatState(of: cell).run
            change(&run)
            var typing = cell.typingAttributes
            for key in [NSAttributedString.Key.font, .foregroundColor, .underlineStyle, .strikethroughStyle, .backgroundColor, .nibCellRun] {
                typing[key] = nil
            }
            typing.merge(TextStyles.cellAttributes(run: run, header: header, align: align)) { _, new in new }
            cell.typingAttributes = typing
            // The phone's sheet has the cell's keyboard away: UIKit resets the typing attributes when the cell takes it
            // back, so they are held until then (`TextDocumentViewController.phoneFormatSheetClosed`).
            cell.pendingTyping = cell.isFirstResponder ? nil : typing
            return
        }
        let before = att.block.cellFormats
        let storage = cell.textStorage
        storage.beginEditing()
        storage.enumerateAttribute(.nibCellRun, in: sel) { v, sub, _ in
            var run = (v as? TextRunBox)?.value ?? TextRun(start: 0, length: 0)
            change(&run)
            storage.setAttributes(TextStyles.cellAttributes(run: run, header: header, align: align), range: sub)
        }
        storage.endEditing()
        cell.selectedRange = sel
        // Only the runs change: the cell's alignment and unknown fields stay.
        var f = att.block.cellFormat(row: r, column: c)
        f.runs = TextStyles.cellFormat(from: cell.attributedText ?? NSAttributedString(), align: align).runs
        att.block.setCellFormat(f, row: r, column: c)
        formatChanged(from: before, name: name, cell: cell.tag)
    }

    /// Bold, italic, underline or strikethrough on or off over the selection in `cell` (on when its first character
    /// lacks it), or for what is typed next.
    func toggle(_ field: WritableKeyPath<TextRun, Bool?>, in cell: TableCellTextView, name: String) {
        let on = formatState(of: cell).run[keyPath: field] != true
        changeRuns(in: cell, name: name) { $0[keyPath: field] = on ? true : nil }
        attachment?.host?.tableCellFocusChanged(self, cell: cell)
    }

    /// Aligns `cell`'s text. Undoable.
    func setAlignment(_ align: TextAlign, in cell: TableCellTextView) {
        guard let att = attachment, owns(cell) else { return }
        let r = cell.tag / 1000, c = cell.tag % 1000
        var f = att.block.cellFormat(row: r, column: c)
        let stored: TextAlign? = align == .left ? nil : align
        guard f.align != stored else { return }
        let before = att.block.cellFormats
        f.align = stored
        att.block.setCellFormat(f, row: r, column: c)
        let sel = cell.selectedRange
        Self.show(f, text: cell.text ?? "", header: r == 0, in: cell)
        cell.selectedRange = sel
        formatChanged(from: before, name: "Align", cell: cell.tag)
    }

    /// After a format change: undo puts `before` back (when the cells' text is still the same), the document saves and
    /// a row that grew or shrank is laid out again.
    /// A Text Color change within this long of the last one in the same cell is part of the same drag of the colour
    /// control: one undo step for the whole drag.
    private var lastFormatUndo: (name: String, cell: Int, at: Date)?

    private func formatChanged(from before: [[TextCellFormat]]?, name: String, cell: Int) {
        guard let att = attachment else { return }
        let now = Date()
        let coalesce = name == "Text Color" && lastFormatUndo.map { $0.name == name && $0.cell == cell && now.timeIntervalSince($0.at) < 1.5 } == true
        if !coalesce { Self.registerFormatUndo(att, restoring: before, rows: att.block.rows, name: name) }
        lastFormatUndo = (name, cell, now)
        applyStoredFormats()
    }

    /// UIKit can leave Nib's own `nibCellRun` out of what it gives typed characters (a caret placed by a tap): they then
    /// show the run's face without carrying the run, the row was measured as plain text and the format was lost on
    /// save (UI test: 19 pt italic typing stored plain, the cell 3.5 pt taller than its row). Characters
    /// that look formatted without a run take the run before them, or after them at the cell's start.
    private static func carryRuns(in t: UITextView, header: Bool) {
        let s = t.textStorage
        guard s.length > 0 else { return }
        let plainFont = EditorBlockHeights.tableCellFont(header: header, run: nil) as UIFont
        var last: TextRunBox?
        var leading: [NSRange] = []
        var fixes: [(NSRange, TextRunBox)] = []
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, r, _ in
            if let box = a[.nibCellRun] as? TextRunBox {
                fixes += leading.map { ($0, box) }
                leading = []
                last = box
                return
            }
            let looksPlain = (a[.font] as? UIFont).map { $0.isEqual(plainFont) } ?? true
                && a[.underlineStyle] == nil && a[.strikethroughStyle] == nil && a[.backgroundColor] == nil
                && (a[.foregroundColor] as? UIColor).map { $0.isEqual(TextStyles.textColor) } ?? true
            guard !looksPlain else { return }
            if let last { fixes.append((r, last)) } else { leading.append(r) }
        }
        guard !fixes.isEmpty else { return }
        let selection = t.selectedRange
        for (r, box) in fixes { s.addAttribute(.nibCellRun, value: box, range: r) }
        t.selectedRange = selection
    }

    fileprivate func applyStoredFormats() {
        guard let att = attachment else { return }
        let heightsBefore = bounds.width > 0 ? att.tableHeights(width: bounds.width).rowHeights : []
        refreshFromBlock()
        att.host?.attachmentChanged(att)
        if bounds.width > 0, att.tableHeights(width: bounds.width).rowHeights != heightsBefore { att.host?.attachmentResized(att) }
        att.host?.tableCellFocusChanged(self, cell: editingCell)
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// Undo for a format change, held by the attachment (the table's block, which the text's own undo keeps): the
    /// table's view may be a new one by the time it runs.
    private static func registerFormatUndo(_ att: BlockAttachment, restoring formats: [[TextCellFormat]]?, rows: [[String]]?,
                                           name: String) {
        guard let undo = att.host?.activeUndo else { return }
        undo.registerUndo(withTarget: att) { att in
            guard att.block.rows == rows else { return }
            let current = att.block.cellFormats
            att.block.cellFormats = formats
            registerFormatUndo(att, restoring: current, rows: rows, name: name)
            if let view = att.host?.tableView(for: att) {
                view.applyStoredFormats()
            } else {
                att.host?.attachmentChanged(att)
                att.host?.attachmentResized(att)
            }
        }
        undo.setActionName(name)
    }

    func textViewShouldBeginEditing(_ textView: UITextView) -> Bool { attachment?.host?.canEditBlocks ?? true }

    /// Text typed into an empty cell (or over all of its text) of a document with a default font takes that family, as
    /// if it had been picked for the cell: a run `font` in the cell's stored formatting, which pages and export draw.
    /// Not where a font was picked for the caret (`fontPicked`) or the typing already has a family; text typed into a
    /// cell that has characters goes on in their font, as UIKit types it.
    private func applyDefaultFont(in cell: TableCellTextView, range: NSRange) {
        guard let att = attachment, let family = att.host?.defaultFontFamily, !cell.fontPicked,
              range.location == 0, range.length == cell.textStorage.length else { return }
        var typing = cell.typingAttributes
        var run = (typing[.nibCellRun] as? TextRunBox)?.value ?? TextRun(start: 0, length: 0)
        guard run.font == nil else { return }
        run.font = family
        let r = cell.tag / 1000, c = cell.tag % 1000
        for key in [NSAttributedString.Key.font, .foregroundColor, .underlineStyle, .strikethroughStyle, .backgroundColor, .nibCellRun] {
            typing[key] = nil
        }
        typing.merge(TextStyles.cellAttributes(run: run, header: r == 0, align: att.block.cellFormat(row: r, column: c).align)) { _, new in new }
        cell.typingAttributes = typing
    }

    /// Return moves to the next cell, as it did when cells were one line.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard attachment?.host?.canEditBlocks ?? true else { return false }
        if text == "\t", let cell = textView as? TableCellTextView {
            tab(from: cell, back: false)
            return false
        }
        guard text == "\n" else {
            if let cell = textView as? TableCellTextView, !text.isEmpty { applyDefaultFont(in: cell, range: range) }
            if let cell = textView as? TableCellTextView,
               attachment?.host?.markdownCellTyped(self, cell: cell, text: text, range: range) == true { return false }
            return true
        }
        let r = textView.tag / 1000, c = textView.tag % 1000
        let next = c + 1 < cells[r].count ? cells[r][c + 1] : (r + 1 < cells.count ? cells[r + 1].first : nil)
        if let next {
            next.lastTouch = nil
            next.becomeFirstResponder()
            next.selectedRange = NSRange(location: (next.text as NSString).length, length: 0)
        } else {
            textView.resignFirstResponder()
        }
        return false
    }
}

private extension TableEdit {
    var undoName: String {
        switch self {
        case .addRow: "Add Row"
        case .addColumn: "Add Column"
        case .deleteRow: "Delete Row"
        case .deleteColumn: "Delete Column"
        }
    }
}

extension TableBlockView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let tag = interaction.view?.tag, attachment?.host?.canEditBlocks ?? true else { return nil }
        let r = tag / 1000, c = tag % 1000
        return UIContextMenuConfiguration.nib(from: interaction.view, at: location, actionProvider: { _ in
            let add: [UIMenuElement] = [
                UIAction(title: "Add Row") { [weak self] _ in self?.change(.addRow(after: r)) },
                UIAction(title: "Add Column") { [weak self] _ in self?.change(.addColumn(after: c)) },
            ]
            let delete: [UIMenuElement] = [
                UIAction(title: "Delete Row", attributes: .destructive) { [weak self] _ in self?.change(.deleteRow(r)) },
                UIAction(title: "Delete Column", attributes: .destructive) { [weak self] _ in self?.change(.deleteColumn(c)) },
            ]
            var options: [UIMenuElement] = []
            if self.cells.count > 1 {
                let on = self.repeatsHeader
                options.append(UIAction(title: "Repeat Header Row", state: on ? .on : .off) { [weak self] _ in self?.setRepeatHeader(!on) })
            }
            // The Mac's right-click menu: a separator between adding and deleting.
            guard InputStyleMode.isPointerFirst else { return UIMenu(children: add + delete + options) }
            return UIMenu(children: [UIMenu(options: .displayInline, children: add), UIMenu(options: .displayInline, children: delete),
                                     UIMenu(options: .displayInline, children: options)])
        })
    }
}

/// The document's text view. A touch inside a table cell belongs to the cell: the document's own gestures (its tap that
/// places the caret, its long press) do not start there, so the cell's tap puts the caret where it was touched.
final class DocumentTextView: SpellMarkTextView {
    /// Pictures on the clipboard (TextDocAttachments.swift): true when the document took them as image blocks.
    var onPastePictures: (() -> Bool)?
    /// Pictures on the clipboard the document can take: Paste is offered for them.
    var canPastePictures: (() -> Bool)?

    /// Pasted text stays as it is: Markdown typing looks only at typed characters (TextMarkdownInline.swift).
    override func paste(_ sender: Any?) {
        if onPastePictures?() == true { return }
        MarkdownPaste.active = true
        defer { MarkdownPaste.active = false }
        super.paste(sender)
    }

    /// Pictures pasted through the providers route (UIKit's own paste of accepted types): the document takes them.
    var onPasteProviders: (([NSItemProvider]) -> Bool)?

    override func paste(itemProviders: [NSItemProvider]) {
        if onPasteProviders?(itemProviders) == true { return }
        super.paste(itemProviders: itemProviders)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), canPastePictures?() == true { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Cmd-Return (page break), caught as a key press: in the UI test the press arrives here and no key
    /// command for it fires.
    var onCommandReturn: (() -> Void)?

    /// Lists Page Break in the keyboard shortcuts overlay. Whichever path sees Cmd-Return first inserts the break once:
    /// a matched key command consumes the press, so pressesBegan does not see it.
    override var keyCommands: [UIKeyCommand]? {
        guard onCommandReturn != nil else { return super.keyCommands }
        let c = UIKeyCommand(title: "Page Break", action: #selector(commandReturnKey), input: "\r", modifierFlags: .command)
        c.wantsPriorityOverSystemBehavior = true
        return [c] + (super.keyCommands ?? [])
    }

    @objc private func commandReturnKey() { onCommandReturn?() }

    /// When the pointer last pressed in the text (Mac).
    private var pointerPressed: CFTimeInterval = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if touches.contains(where: { $0.type == .indirectPointer }) { pointerPressed = CACurrentMediaTime() }
        super.touchesBegan(touches, with: event)
    }

    /// Mac: a click, double click or Shift-click in page view scrolled the document away (170 to
    /// 1,600 pt): after placing the selection under the pointer, UIKit scrolls "the selection to visible"
    /// (`scrollSelectionToVisible`, through `scrollRectToVisible`) with a rectangle from TextKit 2's estimated layout,
    /// which in page view lies far from the text on screen. A pointer press puts the selection where the user looks,
    /// so for half a second after one that scroll is skipped. Typing, the arrow keys and drag selection past the edge
    /// after that keep it; the iPad (touch first) keeps it always.
    /// Set while page view zoom resizes the text view (`setPageZoom`): the zoom places the text itself, and UIKit's
    /// scroll to the caret after the resize used the same estimated rectangle (a pinch with the text focused jumped
    /// to 1,819 pt).
    var holdsScrollToVisible = false

    /// Page view: UIKit's scroll to the caret after a keyboard move got the right caret rectangle, on
    /// screen, and still scrolled the document away (Cmd-Right on the first line: offset 0 to 1,557, after a 0.4 s
    /// layout). The editor scrolls such a rectangle itself (true: done); nil or false: UIKit's.
    var scrollsRectItself: ((CGRect, Bool) -> Bool)?

    #if DEBUG
    /// Probe `watchjumps`: log who asks this text view to scroll (rect, offset, caller).
    static var logsScrollRequests = false

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        if Self.logsScrollRequests, animated {
            NSLog("[NibProbe] setContentOffset %.0f -> %.0f\n%@", self.contentOffset.y, contentOffset.y,
                  Thread.callStackSymbols.prefix(16).joined(separator: "\n"))
        }
        super.setContentOffset(contentOffset, animated: animated)
    }
    #endif

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        #if DEBUG
        if Self.logsScrollRequests {
            NSLog("[NibProbe] scrollRectToVisible %@ offset %.0f bounds %@\n%@", NSCoder.string(for: rect), contentOffset.y,
                  NSCoder.string(for: bounds), Thread.callStackSymbols.prefix(16).joined(separator: "\n"))
        }
        #endif
        if holdsScrollToVisible { return }
        if InputStyleMode.isPointerFirst, CACurrentMediaTime() - pointerPressed < 0.5 { return }
        if let own = scrollsRectItself, own(rect, animated) { return }
        super.scrollRectToVisible(rect, animated: animated)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, presses.count == 1, key.keyCode == .keyboardReturnOrEnter,
           key.modifierFlags.intersection([.command, .shift, .alternate, .control]) == .command, let handler = onCommandReturn {
            handler()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, presses.count == 1, key.keyCode == .keyboardReturnOrEnter,
           key.modifierFlags.intersection([.command, .shift, .alternate, .control]) == .command, onCommandReturn != nil { return }
        super.pressesEnded(presses, with: event)
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g.view === self, hitTest(g.location(in: self), with: nil) is TableCellTextView { return false }
        // A header or footer being edited (TextPageBands.swift) takes its own touches: the document's caret and
        // keyboard stay out of it, and Done or Insert in its bar do not place the caret in the body under them.
        if g.view === self, var v = hitTest(g.location(in: self), with: nil) {
            while v !== self {
                if v is BandTextView || v is PageBandBar { return false }
                guard let up = v.superview else { break }
                v = up
            }
        }
        return super.gestureRecognizerShouldBegin(g)
    }
}

/// A table cell: remembers where it was last touched, so editing starts there.
final class TableCellTextView: SpellMarkTextView {
    override func paste(_ sender: Any?) {
        MarkdownPaste.active = true
        defer { MarkdownPaste.active = false }
        super.paste(sender)
    }

    var lastTouch: CGPoint?
    /// The stored alignment the cell shows (nil: left).
    var alignmentShown: TextAlign?
    /// Typing attributes set while the cell was not being edited (the phone's format sheet open), for when it is again.
    var pendingTyping: [NSAttributedString.Key: Any]?
    /// A font or size was picked for the caret in this cell (the format bar or the phone's sheet) since it last began
    /// editing: the document's default font leaves its typing alone, a pick of System included.
    var fontPicked = false
    weak var table: TableBlockView?

    // Command-B, I and U format the cell (the document's text view further up the responder chain would otherwise
    // format its own selection).
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) || action == #selector(toggleUnderline(_:)) {
            return isEditable && table != nil
        }
        return super.canPerformAction(action, withSender: sender)
    }
    override var keyCommands: [UIKeyCommand]? {
        let back = UIKeyCommand(title: "Previous Cell", action: #selector(previousCell), input: "\t", modifierFlags: .shift)
        back.wantsPriorityOverSystemBehavior = true
        return [back] + (super.keyCommands ?? [])
    }
    @objc private func previousCell() { table?.tab(from: self, back: true) }
    override func toggleBoldface(_ sender: Any?) { table?.toggle(\.bold, in: self, name: "Bold") }
    override func toggleItalics(_ sender: Any?) { table?.toggle(\.italic, in: self, name: "Italic") }
    override func toggleUnderline(_ sender: Any?) { table?.toggle(\.underline, in: self, name: "Underline") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit != nil, event?.type == .touches, !isFirstResponder { lastTouch = point }
        return hit
    }
}

/// A column border's drag handle: invisible, a little wider than the line so a finger or the pointer finds it.
final class ColumnHandle: UIView {
    static let width: CGFloat = 14
    var index = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Column border"
        accessibilityTraits = .adjustable
        addInteraction(UIPointerInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The drag starts only when the finger or pointer moves more sideways than up or down: a vertical swipe that
    /// starts on a border scrolls the document.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer else { return super.gestureRecognizerShouldBegin(g) }
        let v = pan.velocity(in: self)
        return abs(v.x) > abs(v.y)
    }
}

extension ColumnHandle: UIPointerInteractionDelegate {
    /// The pointer becomes a thin vertical bar over the border, the closest UIKit has to a resize cursor.
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(shape: .verticalBeam(length: min(bounds.height, 28)), constrainedAxes: .vertical)
    }
}

/// One piece of a table on one sheet: the page-coloured cells inside the rounded border, the header row's fill and the
/// grid lines. Cells sit above it, so moving a piece never takes the caret out of a cell.
final class TablePieceView: UIView {
    private let headerFill = UIView()
    private var lines: [UIView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = TextDocumentViewController.pageColor
        layer.borderColor = UIColor.separator.cgColor
        layer.borderWidth = 1
        // No sharp corners.
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        clipsToBounds = true
        // The header a raised grey; body cells take the page's colour.
        headerFill.backgroundColor = .secondarySystemBackground
        addSubview(headerFill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        layer.borderColor = UIColor.separator.cgColor
    }

    /// `borders`: the x of each line between two columns.
    func update(rowTops: [CGFloat], rowHeights: [CGFloat], header: Bool, borders: [CGFloat]) {
        headerFill.isHidden = !header
        if header, let h = rowHeights.first { headerFill.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h) }
        var frames: [CGRect] = rowTops.dropFirst().map { CGRect(x: 0, y: $0 - 0.5, width: bounds.width, height: 1) }
        frames += borders.map { CGRect(x: $0 - 0.5, y: 0, width: 1, height: bounds.height) }
        while lines.count < frames.count {
            let l = UIView()
            l.backgroundColor = .separator
            addSubview(l)
            lines.append(l)
        }
        while lines.count > frames.count { lines.removeLast().removeFromSuperview() }
        for (l, f) in zip(lines, frames) where l.frame != f { l.frame = f }
    }
}

final class ImageBlockView: UIImageView {
    init(attachment: BlockAttachment) {
        super.init(frame: .zero)
        contentMode = .scaleAspectFit
        clipsToBounds = true
        layer.cornerRadius = 6
        if let root = attachment.assetRoot, let asset = attachment.block.asset {
            // Through the lock layer: a locked document's assets are sealed (FORMAT.md section 8).
            image = (try? PackageFiles.read(root.appending(path: asset))).flatMap(UIImage.init(data:))
        }
        isAccessibilityElement = true
        accessibilityLabel = attachment.block.alt ?? "Image"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

final class TocBlockView: UIStackView {
    init(attachment: BlockAttachment) {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 2
        isLayoutMarginsRelativeArrangement = true
        layoutMargins = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        let headings = attachment.host?.headings ?? []
        if headings.isEmpty {
            let l = UILabel()
            l.text = "Add headings to build a table of contents"
            l.textColor = .secondaryLabel
            addArrangedSubview(l)
        }
        for h in headings {
            let b = UIButton(type: .system)
            var c = UIButton.Configuration.plain()
            c.title = h.text
            c.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: CGFloat(h.level - 1) * 20, bottom: 2, trailing: 0)
            c.baseForegroundColor = .secondaryLabel
            b.configuration = c
            b.contentHorizontalAlignment = .leading
            let id = h.id
            b.addAction(UIAction { [weak attachment] _ in attachment?.host?.jumpToBlock(id) }, for: .primaryActionTriggered)
            addArrangedSubview(b)
        }
        accessibilityIdentifier = "textdoc.toc"
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Columns: three dashed boxes; Nib keeps their text and shows it read-only for now.
/// Columns: side-by-side boxes, each an editable text view. A column's text is stored
/// as paragraph blocks, one per line.
final class ColumnsBlockView: UIStackView, UITextViewDelegate {
    private weak var attachment: BlockAttachment?

    // Column text takes edits only in Editing (as table cells).
    func textViewShouldBeginEditing(_ textView: UITextView) -> Bool { attachment?.host?.canEditBlocks ?? true }
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        attachment?.host?.canEditBlocks ?? true
    }
    static let font = UIFont.systemFont(ofSize: 17)
    /// iPhone (`PhoneLayout`): columns whose text would be narrower than this stack one above the other, each the
    /// block's width (display only; the stored columns do not change).
    static let phoneMinText: CGFloat = 180
    /// Each box's height while the columns are stacked (inactive side by side).
    private var stackedHeights: [NSLayoutConstraint] = []

    init(attachment: BlockAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
        axis = .horizontal
        distribution = .fillEqually
        spacing = 12
        let columns = attachment.block.columns ?? [[], [], []]
        for (i, col) in columns.enumerated() {
            let tv = SpellMarkTextView()
            SpellMarkUndo.configure(tv, .documentCell)
            tv.isScrollEnabled = false
            tv.backgroundColor = .clear
            tv.font = Self.font
            tv.textColor = .label
            tv.text = col.map(\.text).joined(separator: "\n")
            tv.tag = i
            tv.delegate = self
            tv.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
            tv.accessibilityIdentifier = "textdoc.column.\(i)"
            let box = DashedBox()
            let h = box.heightAnchor.constraint(equalToConstant: 60)
            h.priority = .defaultHigh
            stackedHeights.append(h)
            box.addSubview(tv)
            tv.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([tv.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
                                         tv.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
                                         tv.topAnchor.constraint(equalTo: box.topAnchor),
                                         tv.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor)])
            addArrangedSubview(box)
        }
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Side by side, or stacked at a phone width where they do not fit (`stackedHeights(_:width:)`).
    override func layoutSubviews() {
        let heights = Self.stackedHeights(attachment?.block.columns ?? [], width: bounds.width)
        let stacked = heights != nil
        if stacked != (axis == .vertical) {
            axis = stacked ? .vertical : .horizontal
            distribution = stacked ? .fill : .fillEqually
        }
        for (i, c) in stackedHeights.enumerated() {
            if let heights, i < heights.count, c.constant != heights[i] { c.constant = heights[i] }
            if c.isActive != stacked { c.isActive = stacked }
        }
        super.layoutSubviews()
    }

    /// The boxes' heights when the columns stack (an iPhone, text narrower than `phoneMinText` side by side); nil side
    /// by side. A stacked box is as tall as its own text, at least 60 pt.
    static func stackedHeights(_ columns: [[TextBlock]], width: CGFloat) -> [CGFloat]? {
        let n = CGFloat(max(1, columns.count))
        guard PhoneLayout.isOn, columns.count > 1,
              (width - 12 * (n - 1)) / n - 24 < phoneMinText else { return nil }
        return columns.map { col in
            let text = col.map(\.text).joined(separator: "\n") as NSString
            // The box's text: 4 pt box margins, 4 pt text insets and 5 pt line padding each side.
            let h = ceil(text.boundingRect(with: CGSize(width: max(40, width - 26), height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil).height)
            return max(60, h + 24)
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard let att = attachment else { return }
        var columns = att.block.columns ?? [[], [], []]
        guard textView.tag < columns.count else { return }
        let old = columns[textView.tag]
        let lines = (textView.text ?? "").components(separatedBy: "\n")
        columns[textView.tag] = lines.enumerated().map { i, line in
            var b = i < old.count ? old[i] : TextBlock(type: .paragraph)
            b.text = line
            b.runs = []
            return b
        }
        let grew = BlockAttachment.columnsHeight(columns, width: bounds.width) != bounds.height
        att.block.columns = columns
        att.host?.attachmentChanged(att)
        if grew { att.host?.attachmentResized(att) }
    }

    // MARK: Find (TextDocFind.swift)

    private var textViews: [UITextView] {
        arrangedSubviews.compactMap { box in box.subviews.compactMap { $0 as? UITextView }.first }
    }

    /// A found range's rectangles in its column's text view (a column shows its lines joined by newlines).
    func rects(column: Int, item: Int, range: Range<Int>) -> (UIView, [CGRect])? {
        guard let tv = textViews.first(where: { $0.tag == column }), let columns = attachment?.block.columns,
              column < columns.count, item < columns[column].count else { return nil }
        let offset = columns[column][..<item].reduce(0) { $0 + ($1.text as NSString).length + 1 }
        guard let start = tv.position(from: tv.beginningOfDocument, offset: offset + range.lowerBound),
              let end = tv.position(from: start, offset: range.count), let r = tv.textRange(from: start, to: end) else { return nil }
        let rects = tv.selectionRects(for: r).map(\.rect).filter { $0.width > 0 && $0.height > 0 }
        return rects.isEmpty ? nil : (tv, rects)
    }

    /// The columns show the block's lines again after a replace.
    func refreshFromBlock() {
        let columns = attachment?.block.columns ?? []
        for tv in textViews where tv.tag < columns.count {
            let text = columns[tv.tag].map(\.text).joined(separator: "\n")
            if tv.text != text { tv.text = text }
        }
    }

    /// The tallest column's text, at least 90 pt; stacked, the boxes and the 12 pt between them.
    static func height(_ columns: [[TextBlock]], width: CGFloat) -> CGFloat {
        if let stacked = stackedHeights(columns, width: width) {
            return stacked.reduce(0, +) + 12 * CGFloat(stacked.count - 1)
        }
        let n = CGFloat(max(1, columns.count))
        let colWidth = max(40, (width - 12 * (n - 1)) / n - 24)
        let tallest = columns.map { col -> CGFloat in
            let text = col.map(\.text).joined(separator: "\n") as NSString
            return ceil(text.boundingRect(with: CGSize(width: colWidth, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil).height)
        }.max() ?? 0
        return max(90, tallest + 24)
    }
}

final class DashedBox: UIView {
    private let shape = CAShapeLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        shape.strokeColor = UIColor.separator.cgColor
        shape.fillColor = nil
        shape.lineDashPattern = [5, 4]
        layer.addSublayer(shape)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func layoutSubviews() {
        super.layoutSubviews()
        shape.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 6).cgPath
    }
}

// MARK: Markers, quote bars, code backgrounds (TextKit 2 layout fragments)

/// Draws a paragraph's decoration around the text TextKit lays out: list markers in the indent,
/// the quote bar, the code block's background, the title and hint placeholders.
nonisolated final class BlockLayoutFragment: NSTextLayoutFragment, @unchecked Sendable {
    var type: TextBlockType = .paragraph
    var indent = 0
    var checked = false
    var collapsed = false
    var number = 1
    var placeholder: String?
    var placeholderFont: UIFont = .systemFont(ofSize: 17)
    /// Space the page view added above the paragraph (TextKit counts it in the fragment's frame): decorations start
    /// below it.
    var pushedBy: CGFloat = 0
    /// A conflict copy (another device's version of the block above): a tinted band with a bar at its left.
    var conflict = false
    /// Comment highlights and suggestion marks over characters of this paragraph (TextDocComments.swift).
    var reviewMarks: [ReviewMark] = []
    /// The text size pageless text is drawn at (TextDocTextSize.swift): list markers grow with the text.
    var markerScale: CGFloat = 1

    /// The first glyph's x in fragment coordinates (the paragraph's indent as TextKit applied it).
    var textStartX: CGFloat {
        guard let line = textLineFragments.first else { return 0 }
        return line.typographicBounds.minX + line.locationForCharacter(at: 0).x
    }

    override var renderingSurfaceBounds: CGRect {
        // As wide as the column, so markers in the indent and placeholders on empty lines are not clipped.
        let width = max(layoutFragmentFrame.width, textLayoutManager?.textContainer?.size.width ?? 0)
        return super.renderingSurfaceBounds.union(CGRect(x: -TextStyles.listIndent, y: 0, width: width + TextStyles.listIndent,
                                                         height: max(layoutFragmentFrame.height, 24)))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        var frame = CGRect(origin: point, size: layoutFragmentFrame.size)
        if pushedBy > 0 { frame = frame.inset(by: UIEdgeInsets(top: pushedBy, left: 0, bottom: 0, right: 0)) }
        let firstLine = textLineFragments.first
        let lineH = firstLine?.typographicBounds.height ?? 22
        let baselineY = point.y + (firstLine?.typographicBounds.minY ?? 0)
        // Where the first glyph really sits: markers go in the indent just before it.
        let textX = point.x + textStartX
        switch type {
        case .code, .equation:
            context.saveGState()
            UIColor.secondarySystemFill.setFill()
            UIBezierPath(roundedRect: frame.insetBy(dx: 0, dy: 0).inset(by: UIEdgeInsets(top: -4, left: 0, bottom: -4, right: 0)),
                         cornerRadius: 8).fill()
            context.restoreGState()
        case .quote:
            UIColor.label.withAlphaComponent(0.8).setFill()
            UIBezierPath(roundedRect: CGRect(x: textX - 18, y: frame.minY + 2, width: 3, height: frame.height - 4), cornerRadius: 1.5).fill()
        default: break
        }
        if conflict {
            context.saveGState()
            UIColor.systemOrange.withAlphaComponent(0.10).setFill()
            UIBezierPath(roundedRect: frame.inset(by: UIEdgeInsets(top: -2, left: -12, bottom: -2, right: 0)), cornerRadius: 4).fill()
            UIColor.systemOrange.setFill()
            UIBezierPath(roundedRect: CGRect(x: frame.minX - 12, y: frame.minY, width: 3, height: frame.height), cornerRadius: 1.5).fill()
            context.restoreGState()
        }
        if !reviewMarks.isEmpty { drawReviewMarks(at: point, in: context, under: true) }
        super.draw(at: point, in: context)
        if !reviewMarks.isEmpty { drawReviewMarks(at: point, in: context, under: false) }
        if type.isListItem {
            // At a text size, the marker is drawn at its own size times it, about the first glyph's baseline corner
            // (vector drawing, so it stays sharp); the indent it sits in is scaled the same way.
            let k = markerScale > 0 ? markerScale : 1
            context.saveGState()
            defer { context.restoreGState() }
            if k != 1 {
                context.translateBy(x: textX, y: baselineY)
                context.scaleBy(x: k, y: k)
                context.translateBy(x: -textX, y: -baselineY)
            }
            let x = textX - TextStyles.listIndent
            let midY = baselineY + lineH / k / 2
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            switch type {
            case .bullet:
                let r: CGFloat = 3
                UIColor.label.setFill()
                UIBezierPath(ovalIn: CGRect(x: x + 9, y: midY - r, width: 2 * r, height: 2 * r)).fill()
            case .number:
                let s = "\(number)." as NSString
                s.draw(at: CGPoint(x: x + 2, y: baselineY + 2), withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .regular),
                                                                                  .foregroundColor: UIColor.label])
            case .check:
                let box = CGRect(x: x + 3, y: midY - 9, width: 18, height: 18)
                let path = UIBezierPath(roundedRect: box, cornerRadius: 4)
                if checked {
                    UIColor.systemBlue.setFill()
                    path.fill()
                    let tick = UIBezierPath()
                    tick.move(to: CGPoint(x: box.minX + 4, y: box.midY))
                    tick.addLine(to: CGPoint(x: box.minX + 7.5, y: box.maxY - 4.5))
                    tick.addLine(to: CGPoint(x: box.maxX - 4, y: box.minY + 4.5))
                    tick.lineWidth = 2
                    UIColor.white.setStroke()
                    tick.stroke()
                } else {
                    path.lineWidth = 1.5
                    UIColor.secondaryLabel.setStroke()
                    path.stroke()
                }
            case .toggle:
                let t = UIBezierPath()
                if collapsed {
                    t.move(to: CGPoint(x: x + 8, y: midY - 6)); t.addLine(to: CGPoint(x: x + 16, y: midY)); t.addLine(to: CGPoint(x: x + 8, y: midY + 6))
                } else {
                    t.move(to: CGPoint(x: x + 6, y: midY - 4)); t.addLine(to: CGPoint(x: x + 18, y: midY - 4)); t.addLine(to: CGPoint(x: x + 12, y: midY + 4))
                }
                t.close()
                UIColor.label.setFill()
                t.fill()
            default: break
            }
        }
        if let placeholder {
            UIGraphicsPushContext(context)
            let x = point.x + ((textLineFragments.first?.typographicBounds.minX) ?? 0)
            (placeholder as NSString).draw(at: CGPoint(x: x, y: baselineY), withAttributes: [
                .font: placeholderFont, .foregroundColor: UIColor.tertiaryLabel])
            UIGraphicsPopContext()
        }
    }
}

nonisolated extension BlockLayoutFragment {
    /// The marks' rectangles in each line, from the glyph positions TextKit laid out: backgrounds under the text, lines
    /// over it. Drawing only: the layout is the same with and without marks, so the page view's breaks do not move.
    func drawReviewMarks(at point: CGPoint, in context: CGContext, under: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        for line in textLineFragments {
            let lr = line.characterRange
            let b = line.typographicBounds
            let baseline = b.minY + line.glyphOrigin.y
            for mark in reviewMarks {
                let lo = max(mark.range.location, lr.location), hi = min(NSMaxRange(mark.range), NSMaxRange(lr))
                guard hi > lo else { continue }
                let x0 = line.locationForCharacter(at: lo).x, x1 = line.locationForCharacter(at: hi).x
                guard x1 > x0 else { continue }
                let font = (line.attributedString.attribute(.font, at: min(lo, max(0, line.attributedString.length - 1)),
                                                             effectiveRange: nil) as? UIFont) ?? .systemFont(ofSize: 17)
                let top = baseline - font.ascender - 1, bottom = baseline - font.descender + 1
                let rect = CGRect(x: point.x + b.minX + x0, y: point.y + top, width: x1 - x0, height: bottom - top)
                switch (mark.style, under) {
                case (.comment, true):
                    context.setFillColor(UIColor.systemYellow.withAlphaComponent(0.32).cgColor)
                    context.fill(rect)
                    context.setFillColor(UIColor.systemOrange.cgColor)
                    context.fill(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2))
                case (.resolved, true):
                    context.setFillColor(UIColor.systemGray.withAlphaComponent(0.18).cgColor)
                    context.fill(rect)
                case (.insert, true):
                    context.setFillColor(UIColor.systemGreen.withAlphaComponent(0.16).cgColor)
                    context.fill(rect)
                case (.insert, false):
                    context.setFillColor(UIColor.systemGreen.cgColor)
                    context.fill(CGRect(x: rect.minX, y: baseline + 2, width: rect.width, height: 1.5))
                case (.delete, true):
                    context.setFillColor(UIColor.systemRed.withAlphaComponent(0.12).cgColor)
                    context.fill(rect)
                case (.delete, false):
                    context.setFillColor(UIColor.systemRed.cgColor)
                    context.fill(CGRect(x: rect.minX, y: baseline - font.xHeight / 2 - 0.75, width: rect.width, height: 1.5))
                default: break
                }
            }
        }
    }
}

/// Hands a reference across an isolation boundary the caller knows is the main thread.
nonisolated struct UncheckedRef<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
