import AppKit
import Testing
import NibTextLayout

@Suite struct TextDisplayScaleTests {
    private func sample() -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacingBefore = 12
        p.paragraphSpacing = 6
        p.headIndent = 24
        p.firstLineHeadIndent = 8
        p.minimumLineHeight = 20
        p.lineHeightMultiple = 1.2
        p.tabStops = [NSTextTab(textAlignment: .left, location: 36)]
        let s = NSMutableAttributedString(string: "Heading body", attributes: [
            .font: NSFont.systemFont(ofSize: 17), .paragraphStyle: p, .foregroundColor: NSColor.red,
        ])
        s.addAttributes([.font: NSFont.boldSystemFont(ofSize: 24), .kern: 1.5], range: NSRange(location: 0, length: 7))
        s.addAttribute(.baselineOffset, value: 4, range: NSRange(location: 8, length: 4))
        return s
    }

    @Test func scaleOneIsTheSameText() {
        let s = sample()
        #expect(TextDisplayScale.scaled(s, by: 1) === s)
        #expect(TextDisplayScale.scaled(s, by: 1.0002) === s)
        #expect(TextDisplayScale.scaled(s, by: .nan) === s)
        #expect(TextDisplayScale.scaled(s, by: 0) === s)
    }

    @Test func sizesScaleAndNothingElseChanges() {
        let s = sample()
        let k: CGFloat = 1.44
        let out = TextDisplayScale.scaled(s, by: k)
        #expect(out.string == s.string)
        #expect(out.length == s.length)
        let head = out.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        let body = out.attribute(.font, at: 9, effectiveRange: nil) as! NSFont
        #expect(abs(head.pointSize - 24 * k) < 0.001)
        #expect(abs(body.pointSize - 17 * k) < 0.001)
        // The face stays: bold stays bold.
        #expect(head.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(abs((out.attribute(.kern, at: 0, effectiveRange: nil) as! NSNumber).doubleValue - 1.5 * k) < 1e-9)
        #expect(abs((out.attribute(.baselineOffset, at: 9, effectiveRange: nil) as! NSNumber).doubleValue - 4 * k) < 1e-9)
        #expect(out.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor == .red)
        let p = out.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
        #expect(abs(p.paragraphSpacingBefore - 12 * k) < 1e-9)
        #expect(abs(p.paragraphSpacing - 6 * k) < 1e-9)
        #expect(abs(p.headIndent - 24 * k) < 1e-9)
        #expect(abs(p.firstLineHeadIndent - 8 * k) < 1e-9)
        #expect(abs(p.minimumLineHeight - 20 * k) < 1e-9)
        #expect(p.lineHeightMultiple == 1.2)
        #expect(abs(p.tabStops[0].location - 36 * k) < 1e-9)
    }

    @Test func theSourceIsNeverChanged() {
        let s = sample()
        _ = TextDisplayScale.scaled(s, by: 2)
        #expect((s.attribute(.font, at: 0, effectiveRange: nil) as! NSFont).pointSize == 24)
        #expect((s.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle).headIndent == 24)
    }

    /// An iPhone fault: at the largest system text size a Document's title ("Formatting sample", bold
    /// 37 pt, about 3.1 times) broke inside its words on the 354 pt column. The fitted scale lets the widest word fit
    /// the line; at the default size, and for words that already fit, the scale is unchanged.
    @Test func titleShrinksUntilItsWidestWordFits() {
        let title = NSAttributedString(string: "Formatting sample", attributes: [.font: NSFont.boldSystemFont(ofSize: 37)])
        let column: CGFloat = 354, ax5: CGFloat = 53.0 / 17.0
        let widest = TextDisplayScale.widestWord(title)
        #expect(widest > 0)
        // The fault: at the plain scale "Formatting" is wider than the line, so TextKit has to break inside it.
        #expect(widest * ax5 > column)
        let fit = TextDisplayScale.fitting(title, scale: ax5, lineWidth: column)
        #expect(fit < ax5)
        #expect(fit > 1)
        #expect(widest * fit <= column)
        let scaled = TextDisplayScale.scaled(title, by: fit)
        #expect(TextDisplayScale.widestWord(scaled) <= column)
        // Short words keep the whole scale; the default size and a smaller scale are left alone.
        let short = NSAttributedString(string: "Hi all", attributes: [.font: NSFont.boldSystemFont(ofSize: 37)])
        #expect(TextDisplayScale.fitting(short, scale: ax5, lineWidth: column) == ax5)
        #expect(TextDisplayScale.fitting(title, scale: 1, lineWidth: column) == 1)
        #expect(TextDisplayScale.fitting(title, scale: 0.9, lineWidth: column) == 0.9)
        // A word wider than the line even at the document's own size: no smaller than 1, it breaks as it does there.
        let long = NSAttributedString(string: "Pneumonoultramicroscopicsilicovolcanoconiosis",
                                      attributes: [.font: NSFont.boldSystemFont(ofSize: 37)])
        #expect(TextDisplayScale.fitting(long, scale: ax5, lineWidth: column) == 1)
        // No words, no width: the scale as it is.
        #expect(TextDisplayScale.fitting(NSAttributedString(string: "  "), scale: ax5, lineWidth: column) == ax5)
        #expect(TextDisplayScale.fitting(title, scale: ax5, lineWidth: 0) == ax5)
    }
}
