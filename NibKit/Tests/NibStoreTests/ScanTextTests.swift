import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import NibStore

/// Scanned pages hold searchable text (`ScanText`): the PDF made from scanned sheets carries the read text
/// as an invisible layer, which PDFKit returns as the page's text (what library and notebook search index) and
/// selects on the word in the picture (what search highlights).
@Suite struct ScanTextTests {
    /// A sheet as a phone scan gives it: white paper, dark printed lines. Each line's box in the unit square.
    static func sheet(_ lines: [String], font fontName: String = "Helvetica", width: Int = 1275,
                      height: Int = 1650) throws -> (jpeg: Data, boxes: [CGRect]) {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        let font = CTFontCreateWithName(fontName as CFString, 56, nil)
        var boxes: [CGRect] = []
        for (k, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]))
            let x = 140.0, baseline = Double(height) - 260 - Double(k) * 140
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, ctx)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            boxes.append(CGRect(x: x / Double(width), y: (baseline - CTFontGetDescent(font)) / Double(height),
                                width: w / Double(width), height: (CTFontGetAscent(font) + CTFontGetDescent(font)) / Double(height)))
        }
        let image = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return (out as Data, boxes)
    }

    static func text(_ doc: PDFDocument, _ k: Int) -> String {
        let s: String? = doc.page(at: k)?.string
        return (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The layer alone (no Vision): the page's text is the lines, and a word's selection lies inside its line's box.
    @Test func theTextLayerIsThePagesTextAndSitsOnTheLines() throws {
        let (jpeg, boxes) = try Self.sheet(["Kestrel receipt 4711", "Photosynthesis needs light"])
        let prepared = try ImageImport.prepare(jpeg)
        let lines = [ScanText.Line(text: "Kestrel receipt 4711", box: boxes[0]),
                     ScanText.Line(text: "Photosynthesis needs light", box: boxes[1])]
        let data = try ImageImport.pdf(from: [prepared], text: [lines])
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        let text = try #require(page.string)
        #expect(text.contains("Kestrel receipt 4711"))
        #expect(text.contains("Photosynthesis needs light"))
        let bounds = page.bounds(for: .mediaBox)
        for (k, word) in ["receipt", "needs"].enumerated() {
            let range = (text as NSString).range(of: word)
            let selection = try #require(page.selection(for: range))
            let found = selection.bounds(for: page)
            let line = boxes[k]
            let expected = CGRect(x: line.minX * bounds.width, y: line.minY * bounds.height,
                                  width: line.width * bounds.width, height: line.height * bounds.height)
            // Inside its line (a point of slack), and not the whole line.
            #expect(expected.insetBy(dx: -2, dy: -2).contains(found), "\(word): \(found) not in \(expected)")
            #expect(found.width < expected.width * 0.6)
        }
    }

    /// End to end on Vision: a scanned sheet's words are the PDF page's text. Without the read (and before this change)
    /// the page has no text.
    @Test func scannedSheetsAreFoundByTheirWords() async throws {
        let first = try Self.sheet(["Kestrel receipt 4711", "Photosynthesis needs light"])
        let second = try Self.sheet(["Mitochondria chapter two"])
        let items = [(data: first.jpeg, name: "Scan 1"), (data: second.jpeg, name: "Scan 2")]
        let data = try await ImageImport.scannedPDF(fromImageData: items)
        let doc = try #require(PDFDocument(data: data))
        #expect(doc.pageCount == 2)
        let one = Self.text(doc, 0), two = Self.text(doc, 1)
        #expect(one.contains("Kestrel"))
        #expect(one.contains("Photosynthesis"))
        #expect(two.contains("Mitochondria"))
        #expect(!one.contains("Mitochondria"))

        let plain = try #require(PDFDocument(data: try ImageImport.pdf(fromImageData: items)))
        let plainText = Self.text(plain, 0)
        #expect(plainText.isEmpty)
        let off = try #require(PDFDocument(data: try await ImageImport.scannedPDF(fromImageData: items, readsText: false)))
        let offText = Self.text(off, 0)
        #expect(offText.isEmpty)
    }

    /// A word in the middle of a line set in a font unlike Helvetica (Courier here) is
    /// selected on the word, because each word is placed at its own box.
    @Test func aWordIsHighlightedOnItselfInAMonospacedLine() async throws {
        let line = "Total amount paid Kestrel receipt"
        let (jpeg, boxes) = try Self.sheet([line], font: "Courier")
        let data = try await ImageImport.scannedPDF(fromImageData: [(data: jpeg, name: "Scan 1")])
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        let text: String = page.string ?? ""
        let range = (text as NSString).range(of: "Kestrel")
        #expect(range.location != NSNotFound, "\(text)")
        let found = try #require(page.selection(for: range)).bounds(for: page)
        // Where Kestrel is printed: Courier's advance for the characters before it, on the page.
        let font = CTFontCreateWithName("Courier" as CFString, 56, nil)
        let ct = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font]))
        let at = (line as NSString).range(of: "Kestrel")
        let x0 = CTLineGetOffsetForStringIndex(ct, at.location, nil), x1 = CTLineGetOffsetForStringIndex(ct, NSMaxRange(at), nil)
        let scale = page.bounds(for: .mediaBox).width / 1275
        let printed = (140 + x0) * scale...(140 + x1) * scale
        #expect(printed.contains(found.midX), "Kestrel selected at \(found.minX)...\(found.maxX), printed at \(printed)")
        #expect(abs(found.width - (printed.upperBound - printed.lowerBound)) < 0.35 * (printed.upperBound - printed.lowerBound))
        #expect(boxes.count == 1)
    }

    /// Every character of a line lands in a word or a gap, punctuation and hyphens included; no spaces are added
    /// between words of a script written without them.
    @Test func wordsKeepTheLinesMarks() {
        let text = "\u{201C}Well-known, see p. 4.\u{201D}"
        var found: [(range: Range<String.Index>, box: CGRect)] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, r, _, _ in
            found.append((r, CGRect(x: 0, y: 0, width: 0.1, height: 0.1)))
        }
        let words = ScanText.words(of: text, found)
        #expect(words.map { $0.text + $0.gap }.joined() == text)
        #expect(words.contains { $0.text.contains("Well-known") }, "a hyphenated word is one piece")
        // Japanese: words with nothing between them get no gap.
        let ja = "\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{6587}\u{7AE0}"
        var jaFound: [(range: Range<String.Index>, box: CGRect)] = []
        ja.enumerateSubstrings(in: ja.startIndex..<ja.endIndex, options: .byWords) { _, r, _, _ in
            jaFound.append((r, CGRect(x: 0, y: 0, width: 0.1, height: 0.1)))
        }
        let jaWords = ScanText.words(of: ja, jaFound)
        #expect(jaWords.map { $0.text + $0.gap }.joined() == ja)
        #expect(jaWords.allSatisfy { !$0.gap.contains(" ") })
    }

    /// Re-check of this change: hyphenated words drawn in pieces came back from PDFKit as "Well-\nknown" or reordered
    /// ("freeself-employed tax-"); they are one piece now, read by Vision on a Courier sheet.
    @Test func hyphenatedWordsStayWholeInThePageText() async throws {
        let (jpeg, _) = try Self.sheet(["self-employed tax-free", "Well-known, see page four."], font: "Courier")
        let data = try await ImageImport.scannedPDF(fromImageData: [(data: jpeg, name: "Scan 1")])
        let text = Self.text(try #require(PDFDocument(data: data)), 0)
        #expect(text.contains("self-employed tax-free"), "\(text)")
        #expect(text.contains("Well-known"), "\(text)")
    }

    /// A right-to-left line (each word left of the one before) is set whole: word by word, PDFKit returned the words
    /// reversed and on two lines. Checked on the layer alone with Arabic text and boxes as Vision gives them.
    @Test func aRightToLeftLineKeepsItsWordsTogether() throws {
        let (jpeg, _) = try Self.sheet([""])
        let prepared = try ImageImport.prepare(jpeg)
        let text = "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627} \u{0628}\u{0627}\u{0644}\u{0639}\u{0627}\u{0644}\u{0645}"
        let first = CGRect(x: 0.55, y: 0.8, width: 0.25, height: 0.04), second = CGRect(x: 0.2, y: 0.8, width: 0.3, height: 0.04)
        let line = ScanText.Line(text: text, box: first.union(second), words: [
            ScanText.Word(text: "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}", box: first),
            ScanText.Word(text: "\u{0628}\u{0627}\u{0644}\u{0639}\u{0627}\u{0644}\u{0645}", box: second, gap: ""),
        ])
        let data = try ImageImport.pdf(from: [prepared], text: [[line]])
        let page = Self.text(try #require(PDFDocument(data: data)), 0)
        #expect(!page.contains("\n"), "\(page)")
        #expect(page.contains("\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}"), "\(page)")
    }

    /// The picture is the same with and without the layer (the text draws nothing).
    @Test func theLayerDrawsNothing() throws {
        let (jpeg, boxes) = try Self.sheet(["Kestrel receipt 4711"])
        let prepared = try ImageImport.prepare(jpeg)
        let with = try ImageImport.pdf(from: [prepared], text: [[ScanText.Line(text: "Kestrel receipt 4711", box: boxes[0])]])
        let without = try ImageImport.pdf(from: [prepared])
        func pixels(_ data: Data) throws -> [UInt8] {
            let page = try #require(PDFDocument(data: data)?.page(at: 0))
            let size = page.bounds(for: .mediaBox).size
            let w = Int(size.width), h = Int(size.height)
            var buffer = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = try #require(CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            page.draw(with: .mediaBox, to: ctx)
            return buffer
        }
        #expect(try pixels(with) == pixels(without))
    }
}
