import CoreGraphics
import CoreText
import Foundation
import NibFormat
@testable import NibTextLayout
import Testing
#if canImport(AppKit)
import AppKit
#endif

/// Paragraph and character formatting in the paginator, and its agreement with TextKit (the editor's engine).
@Suite struct ParagraphFormatLayoutTests {
    private let width = PageSetup.a4.bodyRect.width

    private func layout(_ blocks: [TextBlock]) -> [TextBlockLayout] {
        TextPaginator.layout(TextDocument(blocks: blocks), setup: .a4, style: .pageView).blocks
    }

    private func lines(_ b: TextBlockLayout) -> [LaidLine] {
        guard case .text(let lines, _, _, _) = b.content else { return [] }
        return lines
    }

    private static let long = String(repeating: "lorem ipsum dolor sit amet consectetur ", count: 6)

    // MARK: Defaults

    /// Without a format every type keeps the numbers the editor and paginator used before formatting existed.
    @Test func noFormatKeepsEachTypesOldNumbers() {
        let style = TextLayoutStyle.pageView
        let expected: [(TextBlockType, Int, (Double, Double, Double), (Double, Double), Double, TextAlign)] = [
            (.title, 0, (0, 0, 0), (0, 11), 1, .left),
            (.heading1, 0, (0, 0, 0), (18, 6), 1, .left),
            (.heading2, 0, (0, 0, 0), (12, 4), 1, .left),
            (.heading3, 0, (0, 0, 0), (12, 4), 1, .left),
            (.paragraph, 2, (56, 56, 0), (0, 6), 1.15, .left),
            (.bullet, 1, (56, 56, 0), (0, 6), 1.15, .left),
            (.quote, 0, (18, 18, 0), (0, 6), 1.15, .left),
            (.code, 0, (14, 14, 14), (8, 8), 1, .left),
            (.equation, 0, (14, 14, 14), (8, 8), 1, .center),
        ]
        for (type, indent, insets, spacing, multiple, align) in expected {
            let m = style.paragraphMetrics(type: type, indent: indent)
            #expect(m.firstLineHeadIndent == insets.0 && m.headIndent == insets.1 && m.tailInset == insets.2, "\(type)")
            #expect(m.spacingBefore == spacing.0 && m.spacingAfter == spacing.1, "\(type)")
            #expect(m.lineHeightMultiple == multiple && m.align == align, "\(type)")
        }
    }

    // MARK: Alignment

    @Test func alignmentPlacesEachLine() throws {
        let text = "A short line"
        let blocks = layout([TextAlign.left, .center, .right].map {
            TextBlock(type: .paragraph, text: text, paragraphFormat: TextParagraphFormat(align: $0))
        })
        let l = try #require(lines(blocks[0]).first), c = try #require(lines(blocks[1]).first), r = try #require(lines(blocks[2]).first)
        let used = CTLineGetTypographicBounds(l.line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(l.line)
        #expect(l.x == 0)
        #expect(abs(c.x - (width - used) / 2) < 0.01)
        #expect(abs(r.x - (width - used)) < 0.01)
    }

    @Test func justifiedFillsEveryLineButTheLast() {
        let b = layout([TextBlock(type: .paragraph, text: Self.long, paragraphFormat: TextParagraphFormat(align: .justified))])[0]
        let ls = lines(b)
        #expect(ls.count > 2)
        for (i, l) in ls.enumerated() {
            let w = CTLineGetTypographicBounds(l.line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(l.line)
            if i < ls.count - 1 { #expect(abs(w - width) < 1, "line \(i) is \(w) of \(width)") } else { #expect(w < width - 20) }
        }
        // Justifying moves glyphs only: the same breaks as left-aligned text.
        let left = layout([TextBlock(type: .paragraph, text: Self.long)])[0]
        #expect(left.lineRanges == b.lineRanges)
    }

    @Test func aCentredListItemKeepsItsMarkerBeforeTheText() throws {
        let b = layout([TextBlock(type: .bullet, text: "Item", paragraphFormat: TextParagraphFormat(align: .center))])[0]
        let first = try #require(lines(b).first)
        #expect(first.x > 100, "the text is centred")
        #expect(b.markerText == "\u{2022}")
    }

    // MARK: Spacing and indents

    @Test func lineSpacingScalesLineHeights() {
        let blocks = layout([1.0, 2.0].map { TextBlock(type: .paragraph, text: Self.long, paragraphFormat: TextParagraphFormat(lineSpacing: $0)) })
        let single = blocks[0].unitHeights[0], double = blocks[1].unitHeights[0]
        #expect(abs(double - 2 * single) < 0.001)
        #expect(blocks[0].lineRanges == blocks[1].lineRanges)
    }

    @Test func spaceBeforeAndAfterReplaceTheTypes() {
        let blocks = layout([TextBlock(type: .heading1, text: "H", paragraphFormat: TextParagraphFormat(spaceBefore: 0, spaceAfter: 30)),
                             TextBlock(type: .paragraph, text: "P", paragraphFormat: TextParagraphFormat(spaceBefore: 24))])
        #expect(blocks[0].spacingBefore == 0 && blocks[0].spacingAfter == 30)
        #expect(blocks[1].spacingBefore == 24 && blocks[1].spacingAfter == 6)
    }

    @Test func firstLineAndHangingIndents() {
        let blocks = layout([TextBlock(type: .paragraph, text: Self.long, indent: 1, paragraphFormat: TextParagraphFormat(firstLineIndent: 36)),
                             TextBlock(type: .paragraph, text: Self.long, paragraphFormat: TextParagraphFormat(hangingIndent: 36))])
        let first = lines(blocks[0]), hanging = lines(blocks[1])
        #expect(first[0].x == 28 + 36 && first[1].x == 28)
        #expect(hanging[0].x == 0 && hanging[1].x == 36)
    }

    // MARK: Fonts

    @Test func everyOfferedFamilyIsInstalledAndResolves() {
        for family in TextFonts.families {
            let f = TextFonts.font(family: family, size: 17, bold: false, italic: false)
            #expect(CTFontCopyFamilyName(f) as String == family, "\(family) resolved to \(CTFontCopyFamilyName(f))")
            #expect(CTFontGetSize(f) == 17)
        }
        let bold = TextFonts.font(family: "Georgia", size: 17, bold: true, italic: false)
        #expect(CTFontGetSymbolicTraits(bold).contains(.traitBold))
        let italic = TextFonts.font(family: "Georgia", size: 17, bold: false, italic: true)
        #expect(CTFontGetSymbolicTraits(italic).contains(.traitItalic))
    }

    @Test func runFamiliesAndSizesReachTheLines() {
        let b = layout([TextBlock(type: .paragraph, text: "Big Georgia",
                                  runs: [TextRun(start: 0, length: 11, size: 34, font: "Georgia")])])[0]
        let plain = layout([TextBlock(type: .paragraph, text: "Big Georgia")])[0]
        #expect(b.unitHeights[0] > plain.unitHeights[0] * 1.7)
        let runs = CTLineGetGlyphRuns(lines(b)[0].line) as! [CTRun]
        let font = (CTRunGetAttributes(runs[0]) as NSDictionary)[kCTFontAttributeName] as! CTFont
        #expect(CTFontCopyFamilyName(font) as String == "Georgia")
    }

    // MARK: The formatting sample against TextKit

    #if canImport(AppKit)
    /// TextKit 2 (AppKit's), with each block's paragraph style built from `paragraphMetrics` and its runs' fonts as the
    /// editor builds them, breaks every text block of the formatting sample where the paginator does, and places each
    /// line's first glyph at the same x.
    @MainActor @Test func theFormattingSampleBreaksAndAlignsAsTextKitDoes() {
        let doc = TextSamples.formatting()
        let layout = TextPaginator.layout(doc, setup: .a4, style: .pageView)
        var compared = 0, breakMismatch: [String] = [], xMismatch: [String] = []
        for (i, block) in doc.blocks.enumerated() where !block.text.isEmpty {
            guard let font = EditorAgreementTests.editorFont(block.type == .bullet || block.type == .number || block.type == .quote ? .paragraph : block.type)
            else { continue }
            compared += 1
            let kit = Self.textKitLines(block, font: font, width: width)
            let ours = layout.blocks[i]
            if kit.map(\.start) != ours.lineRanges.map(\.lowerBound) {
                breakMismatch.append("\(i) \(block.type) kit \(kit.map(\.start)) paginator \(ours.lineRanges.map(\.lowerBound))")
                continue
            }
            for (j, l) in lines(ours).enumerated() where abs(kit[j].x - l.x) > 0.5 {
                xMismatch.append("\(i).\(j) \(block.paragraphFormat.align?.rawValue ?? "-") kit \(kit[j].x) paginator \(l.x)")
            }
        }
        print("FORMAT-AGREEMENT compared \(compared) breakMismatch \(breakMismatch.count) xMismatch \(xMismatch.count) \(breakMismatch.prefix(3)) \(xMismatch.prefix(4))")
        #expect(compared > 25)
        #expect(breakMismatch.isEmpty)
        #expect(xMismatch.isEmpty)
    }

    /// Each line's first character offset and the x of its first glyph, laid out by TextKit 2 with the editor's styles.
    @MainActor static func textKitLines(_ block: TextBlock, font: NSFont, width: Double) -> [(start: Int, x: Double)] {
        let m = TextLayoutStyle.pageView.paragraphMetrics(type: block.type, indent: block.indent, format: block.paragraphFormat)
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = m.firstLineHeadIndent
        p.headIndent = m.headIndent
        p.tailIndent = -m.tailInset
        p.lineHeightMultiple = m.lineHeightMultiple
        p.alignment = switch m.align { case .center: .center; case .right: .right; case .justified: .justified; default: .left }
        p.lineBreakStrategy = []
        let s = NSMutableAttributedString(string: block.text, attributes: [.font: font, .paragraphStyle: p])
        let blockBold = font.fontDescriptor.symbolicTraits.contains(.bold)
        for run in block.runs {
            let r = NSRange(location: run.start, length: run.length)
            let size = run.size ?? font.pointSize
            let f: NSFont
            if let family = run.font {
                f = TextFonts.font(family: family, size: size, bold: blockBold || run.bold == true, italic: run.italic == true) as NSFont
            } else {
                var traits = font.fontDescriptor.symbolicTraits
                if run.bold == true { traits.insert(.bold) }
                if run.italic == true { traits.insert(.italic) }
                f = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: size) ?? font
            }
            s.addAttribute(.font, value: f, range: r)
        }
        let storage = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        storage.addTextLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: 0))
        container.lineFragmentPadding = 0
        manager.textContainer = container
        storage.attributedString = s
        var out: [(Int, Double)] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { frag in
            for line in frag.textLineFragments where line.characterRange.length > 0 {
                // Line fragments are placed inside their layout fragment, whose frame starts at the leftmost line.
                out.append((line.characterRange.location,
                            frag.layoutFragmentFrame.minX + line.typographicBounds.minX + line.locationForCharacter(at: 0).x))
            }
            return true
        }
        return out
    }
    #endif
}
