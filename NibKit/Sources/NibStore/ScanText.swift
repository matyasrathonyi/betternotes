import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Vision

/// Scanned pages hold searchable text (before, Scan made pages of pixels only). Each scanned sheet is read
/// on the device with Vision, set the way handwriting is (`RecognizeTextRequest`, accurate, language correction on,
/// language detected), and the lines are written into the sheet's PDF page as invisible text over the picture, as a
/// scanner's "searchable PDF" does. Library search and search in the notebook then find it the way they find any
/// imported PDF's text (`PDFTextCache`, `PDFPage.selection`), with the match boxes on the words; an exported PDF keeps
/// it. Nothing new is stored: the text is part of the page's PDF asset. No network.
public enum ScanText {
    /// One recognised line, its box in the image's unit square (origin lower left, as Vision and PDF pages have it),
    /// and its words' boxes when Vision gives them.
    public struct Line: Sendable, Equatable {
        public var text: String
        public var box: CGRect
        public var words: [Word]

        public init(text: String, box: CGRect, words: [Word] = []) {
            self.text = text
            self.box = box
            self.words = words
        }
    }

    /// A word (with the line's leading or trailing marks on the first and last) and what the line has between it and
    /// the next word (spaces, a hyphen, a comma; empty in scripts written without spaces).
    public struct Word: Sendable, Equatable {
        public var text: String
        public var box: CGRect
        public var gap: String

        public init(text: String, box: CGRect, gap: String = " ") {
            self.text = text
            self.box = box
            self.gap = gap
        }
    }

    /// The lines Vision reads on one prepared sheet, top to bottom; empty when it reads nothing or fails.
    public static func recognize(_ image: ImageImport.Prepared) async -> [Line] {
        guard let source = CGImageSourceCreateWithData(image.jpeg as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let observations: [RecognizedTextObservation]
        do {
            observations = try await request.perform(on: cg)
        } catch {
            // A failed read leaves the page without text, as before scans were read; logged so a field report tells
            // a failure from a sheet with no text.
            NSLog("[Nib] scan text: Vision failed: \(error)")
            return []
        }
        let lines: [Line] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var found: [(range: Range<String.Index>, box: CGRect)] = []
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in
                guard let box = candidate.boundingBox(for: range)?.boundingBox.cgRect else { return }
                found.append((range, box))
            }
            return Line(text: text, box: observation.boundingBox.cgRect, words: words(of: text, found))
        }
        // Vision's own order: it reads columns one after the other (a sort by height interleaved two-column pages).
        return lines
    }

    /// The line cut at its word boxes: every character of `text` lands in a word or a gap, so the page's text is the
    /// line as read (punctuation and hyphens included). Words joined by something other than a space ("self-employed",
    /// "p.4", words of a script written without spaces) stay one piece across their boxes: drawn apart, PDFKit read
    /// a hyphen in a narrow gap as a line end ("Well-\nknown") and reordered the pieces.
    static func words(of text: String, _ found: [(range: Range<String.Index>, box: CGRect)]) -> [Word] {
        var out: [Word] = []
        for word in cut(text, found) {
            if let last = out.last, !last.gap.contains(where: \.isWhitespace) {
                out[out.count - 1] = Word(text: last.text + last.gap + word.text, box: last.box.union(word.box), gap: word.gap)
            } else {
                out.append(word)
            }
        }
        return out
    }

    private static func cut(_ text: String, _ found: [(range: Range<String.Index>, box: CGRect)]) -> [Word] {
        guard !found.isEmpty else { return [] }
        var out: [Word] = []
        for (k, f) in found.enumerated() {
            let start = k == 0 ? text.startIndex : f.range.lowerBound
            let end = k + 1 < found.count ? f.range.upperBound : text.endIndex
            let gapEnd = k + 1 < found.count ? found[k + 1].range.lowerBound : end
            out.append(Word(text: String(text[start..<end]).trimmingCharacters(in: .whitespaces), box: f.box,
                            gap: String(text[end..<max(end, gapEnd)])))
        }
        return out
    }

    /// Every sheet read, two at a time (Vision's accurate read is heavy; a phone holds a few sheets at once), in order.
    public static func recognize(_ images: [ImageImport.Prepared]) async -> [[Line]] {
        var out = [[Line]](repeating: [], count: images.count)
        await withTaskGroup(of: (Int, [Line]).self) { group in
            var next = 0
            func add() {
                guard next < images.count else { return }
                let k = next, image = images[k]
                next += 1
                group.addTask { (k, await recognize(image)) }
            }
            add(); add()
            for await (k, lines) in group {
                out[k] = lines
                add()
            }
        }
        return out
    }

    /// Draws `lines` as invisible text on the current PDF page of `context`, whose page is `page` (points). Each word
    /// is set at its own box (stretched to its width), with a space in the gap to the next word, so a selection of a
    /// word lies on the word in the picture whatever the printed font; a line without word boxes is set across its
    /// box as one piece.
    static func draw(_ lines: [Line], in context: CGContext, page: CGRect) {
        guard !lines.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setTextDrawingMode(.invisible)
        func rect(_ unit: CGRect) -> CGRect {
            CGRect(x: page.minX + unit.minX * page.width, y: page.minY + unit.minY * page.height,
                   width: unit.width * page.width, height: unit.height * page.height)
        }
        for line in lines {
            let lineBox = rect(line.box)
            guard lineBox.width > 0.5, lineBox.height > 0.5 else { continue }
            let words = line.words
            // The line is set whole when a word has no usable box (its text would be lost) and when a word sits left
            // of the one before it (a right-to-left line: word by word, PDFKit returned its words reversed and on two
            // lines).
            let degenerate = words.contains { $0.box.width <= 0 || $0.box.height <= 0 }
            let rightToLeft = zip(words, words.dropFirst()).contains { $1.box.midX < $0.box.midX }
            guard !words.isEmpty, !degenerate, !rightToLeft else {
                set(line.text, in: lineBox, height: lineBox.height, context: context)
                continue
            }
            // One font size for the line (its box's height), so the words read as one line.
            for (k, word) in words.enumerated() {
                let box = rect(word.box)
                let placed = CGRect(x: box.minX, y: lineBox.minY, width: box.width, height: lineBox.height)
                set(word.text, in: placed, height: lineBox.height, context: context)
                guard k + 1 < words.count else { continue }
                let next = rect(words[k + 1].box)
                guard !word.gap.isEmpty else { continue }
                let gap = CGRect(x: box.maxX, y: lineBox.minY, width: max(0.5, next.minX - box.maxX), height: lineBox.height)
                set(word.gap, in: gap, height: lineBox.height, context: context)
            }
        }
    }

    /// `text` in one Helvetica size for `height`, stretched to `box`'s width, its baseline so the glyph boxes fill `box`.
    private static func set(_ text: String, in box: CGRect, height: CGFloat, context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, height * 0.8, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let ctLine = CTLineCreateWithAttributedString(attributed)
        let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
        guard width > 0 else { return }
        context.saveGState()
        context.translateBy(x: box.minX, y: box.minY + CTFontGetDescent(font))
        context.scaleBy(x: box.width / width, y: 1)
        context.textPosition = .zero
        CTLineDraw(ctLine, context)
        context.restoreGState()
    }
}
