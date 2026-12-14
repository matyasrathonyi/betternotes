import UIKit
import NibMarkdown
import SwiftMath

/// Math typeset in Live Preview: `$...$` and closed `$$` blocks away from the caret are drawn as their formula in the
/// place of their hidden source. The one file that uses SwiftMath (vendored, `Vendor/SwiftMath`,
/// see its VENDORED.md): to swap or remove the typesetter, change `MarkdownMath.render` only.
nonisolated enum MarkdownMath {
    struct Formula {
        let image: UIImage
        /// Below the baseline, for an inline formula sitting on the text's baseline.
        let descent: CGFloat
    }

    private final class Entry {
        let formula: Formula?
        init(_ f: Formula?) { formula = f }
    }

    nonisolated(unsafe) private static let cache = NSCache<NSString, Entry>()

    /// The formula drawn in black (the mark tints it to the text colour when drawn); nil when SwiftMath cannot parse it.
    @MainActor static func render(_ latex: String, display: Bool, size: CGFloat) -> Formula? {
        let key = "\(display ? "D" : "T")\(size)|\(latex)" as NSString
        if let hit = cache.object(forKey: key) { return hit.formula }
        var m = MathImage(latex: latex, fontSize: size, textColor: .black, labelMode: display ? .display : .text,
                          textAlignment: .left)
        let (error, image, info) = m.asImage()
        let formula: Formula? = if error == nil, let image, let info, image.size.width > 0 {
            Formula(image: image, descent: info.descent)
        } else {
            nil
        }
        cache.setObject(Entry(formula), forKey: key)
        return formula
    }

    /// A display formula for export: a PNG at three pixels per point, in black, at least 40 points tall (the export's
    /// layout gives a picture no less; the formula sits centred in that height), and its size in points.
    struct Picture: Sendable {
        let png: Data
        let points: CGSize
    }

    @MainActor static func picture(_ latex: String, size: CGFloat) -> Picture? {
        let scale: CGFloat = 3
        var m = MathImage(latex: latex, fontSize: size * scale, textColor: .black, labelMode: .display, textAlignment: .left)
        let (error, image, _) = m.asImage()
        guard error == nil, let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let pixels = CGSize(width: ceil(image.size.width), height: max(ceil(image.size.height), 40 * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let png = UIGraphicsImageRenderer(size: pixels, format: format).pngData { _ in
            image.draw(in: CGRect(x: 0, y: ((pixels.height - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height))
        }
        return Picture(png: png, points: CGSize(width: pixels.width / scale, height: pixels.height / scale))
    }

    /// The TeX inside a math token's source: without its `$` or `$$` delimiters and the space around.
    static func latex(_ source: String, display: Bool) -> String {
        var s = Substring(source)
        let d = display ? 2 : 1
        if s.hasPrefix(String(repeating: "$", count: d)) { s = s.dropFirst(d) }
        while let l = s.last, l == "\n" || l == "\r" || l == " " || l == "\t" { s = s.dropLast() }
        if s.hasSuffix(String(repeating: "$", count: d)) { s = s.dropLast(d) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension MarkdownNoteViewController {
    /// Live Preview math away from the caret: the formula over the token's first unit (its width as a kern, its height
    /// as the line's), as pictures are (`MarkdownImageMark`). A block's formula is centred. Attributes only.
    func layOutMath(_ s: NSMutableAttributedString, blocks: some Sequence<Int>, selection: NSRange?) {
        guard mode == .livePreview else { return }
        let text = s.string as NSString
        for i in blocks where i < document.blocks.count {
            let block = document.blocks[i]
            for t in block.tokens where t.kind == .math && !t.syntax.isEmpty {
                guard !MarkdownStyler.isRevealed(t, blockStart: block.range.location, selection: selection) else { continue }
                let r = NSRange(location: block.range.location + t.range.location, length: t.range.length)
                guard r.length > 1, r.location + r.length <= s.length else { continue }
                // In a wide table's wrapped row the cell shows its source text (the row's characters are hidden).
                if s.attribute(.mdTableWrap, at: r.location, effectiveRange: nil) != nil { continue }
                let display = block.kind == .mathBlock
                let latex = MarkdownMath.latex(text.substring(with: r), display: display)
                let size = (styles.body * (display ? 1.15 : 1.0)).rounded()
                let mark: MarkdownImageMark
                if let f = MarkdownMath.render(latex, display: display, size: size) {
                    mark = MarkdownImageMark(kind: .image, size: f.image.size, image: f.image, title: "", detail: "")
                    mark.tinted = true
                    mark.descent = display ? nil : f.descent
                } else {
                    // Not TeX SwiftMath reads: a placeholder that says so; the caret on it shows the source.
                    mark = MarkdownImageMark(kind: .missing, size: CGSize(width: 150, height: 32), image: nil,
                                             title: "Math error", detail: "")
                }
                let head = NSRange(location: r.location, length: 1)
                s.addAttribute(.kern, value: mark.size.width, range: head)
                s.addAttribute(.mdImage, value: mark, range: head)
                let line = text.paragraphRange(for: head)
                let height = mark.size.height + (display || mark.descent == nil ? 2 * MarkdownImageMark.pad : 2)
                s.enumerateAttribute(.paragraphStyle, in: line) { value, pr, _ in
                    let p = ((value as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
                    if p.minimumLineHeight < height { p.minimumLineHeight = height }
                    if display { p.alignment = .center }
                    s.addAttribute(.paragraphStyle, value: p, range: pr)
                }
            }
        }
    }
}
