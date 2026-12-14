import Foundation
import NibFormat
@testable import NibTextExchange
import Testing

/// Markdown export and import: every mapped feature in both directions and a round trip.
@Suite struct MarkdownTests {
    func doc(_ blocks: [TextBlock]) -> TextDocument { TextDocument(blocks: [TextBlock(type: .title, text: "T")] + blocks) }
    func md(_ blocks: [TextBlock]) -> String { MarkdownExport.markdown(from: doc(blocks)) }
    func read(_ markdown: String) -> [TextBlock] { Array(MarkdownImport.document(from: markdown).blocks.dropFirst()) }

    /// Blocks reduced to what Markdown carries, for comparing.
    struct Shape: Equatable, CustomStringConvertible {
        var type: String, text: String, indent: Int, checked: Bool?, runs: [String], rows: [[String]]?, extra: String
        var description: String { "\(type)[\(indent)] \(text.debugDescription) \(runs) \(checked.map { "\($0)" } ?? "") \(rows ?? []) \(extra)" }
    }

    func shape(_ b: TextBlock) -> Shape {
        let segs = InlineSegments.segments(text: b.text, runs: b.runs)
        var runs: [String] = []
        for s in segs where s.style.markdownOnly != .plain {
            let st = s.style
            var f: [String] = []
            if st.bold { f.append("b") }
            if st.italic { f.append("i") }
            if st.underline { f.append("u") }
            if st.strike { f.append("s") }
            if st.code { f.append("code") }
            if st.equation { f.append("eq") }
            if let l = st.link { f.append("link=" + l) }
            runs.append(s.text + ":" + f.joined(separator: ","))
        }
        let extra = [b.language, b.asset, b.alt].compactMap { $0 }.joined(separator: " ")
        return Shape(type: b.type.rawValue, text: b.text, indent: b.indent, checked: b.checked, runs: runs, rows: b.rows,
                     extra: extra)
    }

    @Test func headingsAndTitle() {
        let out = MarkdownExport.markdown(from: TextDocument(blocks: [
            TextBlock(type: .title, text: "Doc"), TextBlock(type: .heading1, text: "One"),
            TextBlock(type: .heading2, text: "Two #2"), TextBlock(type: .heading3, text: "Three ##"),
        ]))
        // A `#` is escaped only where it would close the heading.
        #expect(out == "# Doc\n\n# One\n\n## Two #2\n\n### Three \\##\n")
        let back = MarkdownImport.document(from: out).blocks
        #expect(back.map(\.type) == [.title, .heading1, .heading2, .heading3])
        #expect(back[2].text == "Two #2")
        #expect(back[3].text == "Three ##")
        // Without a leading heading, the file name is the title; deeper headings are heading 3.
        let other = MarkdownImport.document(from: "Text\n\n#### Deep\n\n###### Deeper", fallbackTitle: "notes")
        #expect(other.blocks.map(\.type) == [.title, .paragraph, .heading3, .heading3])
        #expect(other.title == "notes")
    }

    @Test func inlineMarks() {
        let text = "a bold it under strike code link x2 z"
        func r(_ word: String, _ run: TextRun) -> TextRun {
            var run = run
            let lo = text.range(of: word)!.lowerBound
            run.start = text.utf16.distance(from: text.startIndex, to: lo)
            run.length = word.utf16.count
            return run
        }
        let block = TextBlock(type: .paragraph, text: text, runs: [
            r("bold", TextRun(start: 0, length: 0, bold: true)),
            r("it", TextRun(start: 0, length: 0, italic: true)),
            r("under", TextRun(start: 0, length: 0, underline: true)),
            r("strike", TextRun(start: 0, length: 0, strike: true)),
            r("code", TextRun(start: 0, length: 0, extra: ["code": .bool(true)])),
            r("link", TextRun(start: 0, length: 0, link: TextLink(kind: .url, url: "https://a.b/c d"))),
            r("x2", TextRun(start: 0, length: 0, extra: ["equation": .bool(true)])),
        ])
        let out = md([block])
        #expect(out.contains("a **bold** *it* <u>under</u> ~~strike~~ `code` [link](<https://a.b/c d>) $x2$ z"))
        let back = read(out)
        #expect(back.count == 1)
        #expect(shape(back[0]).runs == shape(block).runs.map { $0.replacingOccurrences(of: "c d", with: "c%20d") }
                || shape(back[0]).runs == shape(block).runs)
    }

    @Test func emphasisAroundSpacesAndPunctuation() {
        // Bold over trailing space: the space moves outside the markers.
        let a = TextBlock(type: .paragraph, text: "x bold y", runs: [TextRun(start: 2, length: 5, bold: true)])
        #expect(md([a]).contains("x **bold** y"))
        // Bold ending in punctuation before a letter cannot close with `**`: HTML tags instead.
        let b = TextBlock(type: .paragraph, text: "a\"q\"b", runs: [TextRun(start: 1, length: 3, bold: true)])
        let out = md([b])
        #expect(out.contains("<strong>"))
        #expect(shape(read(out)[0]).runs == ["\"q\":b"])
        // Bold and italic together.
        let c = TextBlock(type: .paragraph, text: "both", runs: [TextRun(start: 0, length: 4, bold: true, italic: true)])
        #expect(shape(read(md([c]))[0]).runs == ["both:b,i"])
    }

    @Test func escapesKeepTextLiteral() {
        let texts = ["Special characters: * _ ` [ ] < > # ~ $ & | \\ end.", "1. Not a list", "# not heading",
                     "- not bullet", "> not quote", "snake_case_name and _under_", "&amp; stays", "+ plus", "a\nb",
                     "trailing backslash \\", "`$`x`$`"]
        for t in texts {
            let back = read(md([TextBlock(type: .paragraph, text: t)]))
            #expect(back.count == 1, "\(t)")
            #expect(back.first?.text == t, "\(t) -> \(md([TextBlock(type: .paragraph, text: t)]))")
            #expect(back.first?.runs.isEmpty == true, "\(t)")
        }
    }

    @Test func listsNestAndNumber() {
        let blocks = [
            TextBlock(type: .bullet, text: "a"),
            TextBlock(type: .bullet, text: "b", indent: 1),
            TextBlock(type: .number, text: "c", indent: 2),
            TextBlock(type: .number, text: "d", indent: 2),
            TextBlock(type: .bullet, text: "e"),
            TextBlock(type: .number, text: "f"),
            TextBlock(type: .number, text: "g"),
            TextBlock(type: .check, text: "h", checked: false),
            TextBlock(type: .check, text: "i", checked: true),
            TextBlock(type: .check, text: "j", indent: 1, checked: false),
            TextBlock(type: .number, text: "k", indent: 2),
        ]
        let out = md(blocks)
        #expect(out == """
        # T

        - a
          - b
            1. c
            2. d
        - e
        1. f
        2. g
        - [ ] h
        - [x] i
          - [ ] j
            1. k

        """)
        #expect(read(out).map(shape) == blocks.map(shape))
    }

    @Test func listContinuationParagraph() {
        let blocks = [
            TextBlock(type: .number, text: "first"),
            TextBlock(type: .paragraph, text: "more of first", indent: 1),
            TextBlock(type: .number, text: "second"),
        ]
        #expect(read(md(blocks)).map(shape) == blocks.map(shape))
    }

    /// Shift-Return in the editor stores a line separator inside the paragraph: it is written as a hard break.
    @Test func lineSeparatorIsAHardBreak() {
        let out = md([TextBlock(type: .paragraph, text: "one\u{2028}two"), TextBlock(type: .bullet, text: "item\u{2028}more")])
        #expect(out.contains("one\\\ntwo"))
        #expect(out.contains("- item\\\n  more"))
        #expect(!out.contains("\u{2028}"))
    }

    @Test func otherBlocks() {
        let blocks = [
            TextBlock(type: .quote, text: "quoted\nline two"),
            TextBlock(type: .code, text: "let a = \"```\"\n\nb", language: "swift"),
            TextBlock(type: .equation, text: "a^2 + b^2"),
            TextBlock(type: .divider),
            TextBlock(type: .table, rows: [["H1", "H2"], ["x | y", "two\nlines"], ["*a*", ""]]),
            TextBlock(type: .paragraph, text: "after"),
        ]
        let out = md(blocks)
        #expect(out.contains("> quoted\\\n> line two"))
        #expect(out.contains("````swift"))
        #expect(out.contains("$$\na^2 + b^2\n$$"))
        #expect(out.contains("| x \\| y | two<br>lines |"))
        #expect(read(out).map(shape) == blocks.map(shape))
    }

    @Test func imagesResolveOrFallBack() {
        let block = TextBlock(type: .image, asset: "assets/ab.png", pixelSize: Size(w: 2, h: 1), alt: "pic [1]")
        let out = md([block])
        #expect(out.contains("![pic \\[1\\]](assets/ab.png)"))
        let resolved = MarkdownImport.document(from: out) { ref in
            ref == "assets/ab.png" ? .init(asset: "assets/ff.png", pixelSize: Size(w: 2, h: 1)) : nil
        }
        #expect(resolved.blocks[1].type == .image)
        #expect(resolved.blocks[1].asset == "assets/ff.png")
        #expect(resolved.blocks[1].alt == "pic [1]")
        // Unresolved: the alt text, linked to the image.
        let missing = read(out)
        #expect(missing.first.map(shape)?.runs == ["pic [1]:link=assets/ab.png"])
        // Inline image splits the paragraph.
        let split = MarkdownImport.document(from: "before ![i](x.png) after") { _ in .init(asset: "assets/x.png", pixelSize: nil) }
        #expect(split.blocks.dropFirst().map(\.type) == [.paragraph, .image, .paragraph])
        // A custom reference, and images left out when there is none.
        #expect(MarkdownExport.markdown(from: doc([block])) { _ in "images/1.png" }.contains("](images/1.png)"))
        #expect(!MarkdownExport.markdown(from: doc([block])) { _ in nil }.contains("!["))
    }

    @Test func droppedFormattingDoesNotFail() {
        let block = TextBlock(type: .paragraph, text: "styled", runs: [
            TextRun(start: 0, length: 6, rgba: RGBA(hex: "#FF0000")!, size: 30, font: "Georgia",
                    highlight: RGBA(hex: "#FFFF00")!, link: TextLink(kind: .page, pageId: nil)),
        ], indent: 2, paragraphFormat: TextParagraphFormat(align: .center, lineSpacing: 2, spaceBefore: 10))
        let out = md([block, TextBlock(type: .toc), TextBlock(type: .other("future"), text: "kept text")])
        // Highlight is Obsidian's `==` (any colour); the rest is dropped.
        #expect(out == "# T\n\n==styled==\n\nkept text\n")
    }

    @Test func columnsAndTogglesApproximate() {
        let cols = TextBlock(type: .columns, columns: [[TextBlock(type: .paragraph, text: "left")],
                                                        [TextBlock(type: .paragraph, text: "right")]])
        let out = md([cols, TextBlock(type: .toggle, text: "tog", collapsed: true)])
        #expect(out == "# T\n\nleft\n\nright\n\n- tog\n")
    }

    @Test func foreignMarkdown() {
        let src = """
        Intro with __bold__ and _it_ and <b>html bold</b> and <span>dropped tag</span>.
        Soft wrapped.

        * star item
        + plus item
          continuation

        1) paren
        3. three

        <div>block html</div>

        Setext
        ======

        ***
        ~~~
        tilde fence
        ~~~

            indented code

        - [X] upper check
        """
        let blocks = read(src)
        #expect(blocks[0].text == "Intro with bold and it and html bold and dropped tag. Soft wrapped.")
        #expect(shape(blocks[0]).runs == ["bold:b", "it:i", "html bold:b"])
        #expect(blocks.map(\.type).contains(.code))
        #expect(blocks.contains { $0.type == .divider })
        #expect(blocks.contains { $0.type == .heading1 && $0.text == "Setext" })
        #expect(blocks.contains { $0.type == .check && $0.checked == true && $0.text == "upper check" })
        #expect(blocks.contains { $0.type == .code && $0.text == "indented code" })
        #expect(blocks.contains { $0.type == .code && $0.text == "tilde fence" })
        #expect(blocks.contains { $0.text == "block html" })
    }

    @Test func emptyAndGarbageInput() {
        #expect(MarkdownImport.document(from: "").blocks.map(\.type) == [.title, .paragraph])
        let noise = String(decoding: (0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 7) }, as: UTF8.self)
        _ = MarkdownImport.document(from: noise)
        _ = MarkdownImport.document(from: String(repeating: "> - [ ] **`", count: 500))
        #expect(MarkdownExport.markdown(from: TextDocument(blocks: [])) == "")
    }

    @Test func roundTripSample() {
        let sample = ExchangeSample.document()
        let out = MarkdownExport.markdown(from: sample)
        let back = MarkdownImport.document(from: out) { ref in .init(asset: ref, pixelSize: Size(w: 4, h: 3)) }
        // What Markdown carries: same blocks in the same order, same text and marks. Toggles come back as bullets.
        let expected = sample.blocks.map { b -> Shape in
            var s = shape(b)
            if b.type == .toggle { s.type = "bullet" }
            return s
        }
        let got = back.blocks.map(shape)
        #expect(got.count == expected.count)
        for (g, e) in zip(got, expected) { #expect(g == e) }
        // Second trip is stable.
        #expect(MarkdownExport.markdown(from: back) == out)
        if let dir = ProcessInfo.processInfo.environment["NIB_EXCHANGE_SAMPLES"] {
            try? out.write(toFile: dir + "/sample.md", atomically: true, encoding: .utf8)
        }
    }
}
