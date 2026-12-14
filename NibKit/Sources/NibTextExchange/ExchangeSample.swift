import Foundation
import NibFormat

/// A generated document that uses every block type and run attribute, for the exchange tests and the sample files
/// beside the round trip matrix. No real content.
public enum ExchangeSample {
    public static func document(imageAsset: String = "assets/0f1e2d3c.png") -> TextDocument {
        func runs(_ text: String, _ marks: [(String, TextRun)]) -> [TextRun] {
            marks.compactMap { word, template in
                guard let r = text.range(of: word) else { return nil }
                var run = template
                run.start = text.utf16.distance(from: text.utf16.startIndex, to: r.lowerBound.samePosition(in: text.utf16)!)
                run.length = word.utf16.count
                return run
            }
        }
        let p1 = "Plain, bold, italic, underline, struck, code() and a link with an equation x^2 here."
        let p2 = "Georgia at 20 points in red with a yellow highlight."
        return TextDocument(blocks: [
            TextBlock(type: .title, text: "Sample document"),
            TextBlock(type: .heading1, text: "First heading"),
            TextBlock(type: .paragraph, text: p1, runs: runs(p1, [
                ("bold", TextRun(start: 0, length: 0, bold: true)),
                ("italic", TextRun(start: 0, length: 0, italic: true)),
                ("underline", TextRun(start: 0, length: 0, underline: true)),
                ("struck", TextRun(start: 0, length: 0, strike: true)),
                ("code()", TextRun(start: 0, length: 0, extra: ["code": .bool(true)])),
                ("a link", TextRun(start: 0, length: 0, link: TextLink(kind: .url, url: "https://example.com/page"))),
                ("x^2", TextRun(start: 0, length: 0, extra: ["equation": .bool(true)])),
            ])),
            TextBlock(type: .paragraph, text: p2, runs: runs(p2, [
                ("Georgia at 20 points", TextRun(start: 0, length: 0, size: 20, font: "Georgia")),
                ("in red", TextRun(start: 0, length: 0, rgba: RGBA(hex: "#CC2200")!)),
                ("yellow highlight", TextRun(start: 0, length: 0, highlight: RGBA(hex: "#FFEE00")!)),
            ]), paragraphFormat: TextParagraphFormat(align: .center, lineSpacing: 1.5, spaceBefore: 6, spaceAfter: 12)),
            TextBlock(type: .paragraph, text: "A justified paragraph with a first-line indent.\nAnd a line break.",
                      paragraphFormat: TextParagraphFormat(align: .justified, firstLineIndent: 36)),
            TextBlock(type: .heading2, text: "Lists"),
            TextBlock(type: .bullet, text: "Bullet one"),
            TextBlock(type: .bullet, text: "Nested bullet", indent: 1),
            TextBlock(type: .number, text: "Nested number", indent: 2),
            TextBlock(type: .number, text: "Second nested number", indent: 2),
            TextBlock(type: .bullet, text: "Bullet two"),
            TextBlock(type: .number, text: "Number one"),
            TextBlock(type: .number, text: "Number two"),
            TextBlock(type: .check, text: "Open task", checked: false),
            TextBlock(type: .check, text: "Done task", checked: true),
            TextBlock(type: .check, text: "Nested task", indent: 1, checked: false),
            TextBlock(type: .toggle, text: "A toggle", collapsed: true),
            TextBlock(type: .heading3, text: "Other blocks"),
            TextBlock(type: .quote, text: "A quoted line."),
            TextBlock(type: .code, text: "let x = 1\nprint(x)", language: "swift"),
            TextBlock(type: .equation, text: "E = mc^2"),
            TextBlock(type: .divider),
            TextBlock(type: .table, rows: [["Name", "Value"], ["Alpha", "1"], ["Beta | pipe", "two\nlines"]]),
            TextBlock(type: .image, asset: imageAsset, pixelSize: Size(w: 4, h: 3), alt: "A small image"),
            TextBlock(type: .paragraph, text: "Special characters: * _ ` [ ] < > # ~ $ & | \\ end."),
            TextBlock(type: .paragraph, text: "1. Not a list"),
        ])
    }
}
