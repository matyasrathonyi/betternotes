import Foundation
import PDFKit
import Testing
import NibFormat
import NibMarkdown
import NibTextLayout
@testable import NibTextExchange

/// Export of a Markdown note as Word and PDF: the source rewritten as it reads (`MarkdownNoteExport.presentation`),
/// then the rich text writers.
@Suite struct MarkdownNoteExportTests {
    private func md(_ s: String, embed: (MDEmbedRef) -> String? = { _ in nil }) -> String {
        MarkdownNoteExport.presentation(s, embed: embed).markdown
    }

    private func texts(_ doc: TextDocument) -> [String] { doc.blocks.map(\.text) }

    @Test func frontmatterAndCommentsAreLeftOut() {
        let out = md("---\ntags: [a]\n---\n# Title\n\nText %%hidden%% here.\n\n%%\nblock comment\n%%\n\nAfter.\n")
        #expect(!out.contains("tags"))
        #expect(!out.contains("hidden") && !out.contains("block comment"))
        #expect(out.contains("Text  here."))
        #expect(out.contains("# Title") && out.contains("After."))
    }

    @Test func calloutsBecomeQuotesWithABoldTitle() {
        #expect(md("> [!warning] Mind the gap\n> Body.\n") == "> **Mind the gap**\n>\n> Body.\n")
        #expect(md("> [!tip]-\n> Folded.\n") == "> **Tip**\n>\n> Folded.\n")
        #expect(md("> [!info] Alone\n") == "> **Alone**\n")
        let doc = MarkdownNoteExport.document(.init(markdown: md("> [!note] Title\n> Body.\n"), images: [])) { _ in nil }
        let quotes = doc.blocks.filter { $0.type == .quote }.map(\.text)
        #expect(quotes == ["Title", "Body."], "\(quotes)")
    }

    @Test func footnotesAreNumberedAndListedAtTheEnd() {
        let out = md("A claim[^src] and another[^b], again[^src]. Inline^[said here].\n\n[^b]: Second.\n[^src]: First.\n")
        #expect(out.hasPrefix("A claim\u{00B9} and another\u{00B2}, again\u{00B9}. Inline\u{00B3}."))
        #expect(out.hasSuffix("\n---\n\n1. First.\n2. Second.\n3. said here\n"))
        #expect(!out.contains("[^"))
    }

    @Test func inlineHTMLBecomesMarkdown() {
        let out = md("<b>b</b> <i>i</i> <s>s</s> <mark>m</mark> <code>c</code> <u>u</u> x<sup>2</sup> H<sub>2</sub>O <sup>th</sup>\n")
        #expect(out == "**b** *i* ~~s~~ ==m== `c` <u>u</u> x\u{00B2} H\u{2082}O th\n")
        let doc = MarkdownNoteExport.document(.init(markdown: out, images: [])) { _ in nil }
        #expect(texts(doc).first == "b i s m c u x\u{00B2} H\u{2082}O th")
    }

    @Test func wikilinksShowTheirTextAndBlockIDsGo() {
        #expect(md("See [[Note]], [[Other|that one]] and [[Deep/Page#Part]] ^abc1\n") == "See Note, that one and Page > Part \n")
    }

    @Test func imagesPointToTheCallersFilesAndWebImagesAreLinks() {
        let p = MarkdownNoteExport.presentation("![[pic.png|200]]\n\n![alt](img/a.jpg)\n\n![web](https://example.com/x.png)\n")
        #expect(p.images.map(\.ref.source) == [.file("pic.png"), .file("img/a.jpg")])
        #expect(p.markdown.contains("![](nib-image:0)") && p.markdown.contains("![alt](nib-image:1)"))
        #expect(p.markdown.contains("[web](<https://example.com/x.png>)"))
        let doc = MarkdownNoteExport.document(p) { i in .init(asset: "a\(i)", pixelSize: Size(w: 800, h: 400)) }
        let pictures = doc.blocks.filter { $0.type == .image }
        #expect(pictures.map(\.asset) == ["a0", "a1"])
        // `|200` scales the first one as Live Preview shows it.
        #expect(pictures.first?.pixelSize == Size(w: 200, h: 100))
    }

    @Test func noteEmbedsAreResolvedOneLevelDeep() {
        let source = "Before.\n\n![[Other#Part]]\n\nInline ![[Other]] embed.\n"
        var asked: [MDEmbedRef] = []
        let out = md(source) { ref in
            asked.append(ref)
            return "## Part\n\nEmbedded with [[Link]] and ![[Third]].\n"
        }
        #expect(asked.map(\.target) == ["Other"] && asked.map(\.subpath) == ["Part"])
        #expect(out.contains("## Part\n\nEmbedded with Link and Third."))
        #expect(out.contains("Inline Other embed."))
        #expect(md("![[Missing]]\n") == "Missing\n")
    }

    @Test func tablesTasksAndMathReachTheDocument() {
        let source = "# T\n\n| a | b |\n|---|---|\n| 1 | [[x]] |\n\n- [ ] open\n- [x] done\n\nInline $x^2$.\n\n$$\n\\frac{1}{2}\n$$\n"
        var doc = MarkdownNoteExport.document(MarkdownNoteExport.presentation(source)) { _ in nil }
        #expect(doc.blocks.first?.type == .title)
        #expect(doc.blocks.contains { $0.type == .table && $0.rows == [["a", "b"], ["1", "x"]] })
        #expect(doc.blocks.filter { $0.type == .check }.map(\.checked) == [false, true])
        #expect(doc.blocks.contains { $0.type == .equation && $0.text.contains("frac") })
        MarkdownNoteExport.typesetEquations(&doc) { tex in .init(asset: "math-\(tex.count)", pixelSize: Size(w: 60, h: 40)) }
        let picture = doc.blocks.first { $0.type == .image }
        #expect(picture?.alt == "\\frac{1}{2}" && picture?.paragraphFormat.align == .center)
        #expect(!doc.blocks.contains { $0.type == .equation })
    }

    /// Word and PDF from one note with every construct: the Word file read back has the note's text as it reads, and
    /// the PDF's text has the callout title, the footnote and the table.
    @Test func wordAndPDFCarryTheNoteAsItReads() throws {
        let source = """
        ---
        tags: [x]
        ---
        # Export sample

        A claim[^1] with <b>bold</b> and <mark>marked</mark> text.

        > [!note] Keep this
        > Inside the callout.

        | Name | Value |
        |---|---|
        | one | 1 |

        [^1]: The source.
        """
        let doc = MarkdownNoteExport.document(MarkdownNoteExport.presentation(source)) { _ in nil }
        let docx = DocxExport.docx(from: doc) { _ in nil }
        let dir = FileManager.default.temporaryDirectory.appending(path: "mdexport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.docx")
        try docx.write(to: file)
        let back = try DocxImport.document(at: file, fallbackTitle: "") { _, _ in nil }
        let all = back.blocks.map { $0.text + ($0.rows?.flatMap { $0 }.joined(separator: " ") ?? "") }.joined(separator: "\n")
        #expect(back.blocks.first?.text == "Export sample")
        #expect(all.contains("A claim\u{00B9} with bold and marked text."))
        #expect(all.contains("Keep this") && all.contains("Inside the callout."))
        #expect(all.contains("one") && all.contains("The source."))
        #expect(!all.contains("tags") && !all.contains("[!note]") && !all.contains("[^1]"))

        let pdf = TextExportPages.pdf(doc, title: "Export sample")
        let text = try #require(PDFDocument(data: pdf)?.string)
        #expect(text.contains("Keep this") && text.contains("The source.") && text.contains("Value"))
        #expect(!text.contains("[!note]"))
    }

    /// A 2,000-line note rewrites and becomes a document in well under a second of this thread's CPU time.
    @Test func longNoteIsQuick() {
        var lines: [String] = ["# Long"]
        for i in 0..<2000 {
            switch i % 8 {
            case 0: lines.append("## Section \(i)")
            case 1: lines.append("Text with **bold**, a [[link|alias]] and a note[^n\(i)].")
            case 2: lines.append("- item \(i) <mark>marked</mark>")
            case 3: lines.append("> [!tip] Tip \(i)")
            case 4: lines.append("| a | b |\n|---|---|\n| \(i) | x |")
            case 5: lines.append("[^n\(i - 4)]: Note \(i).")
            case 6: lines.append("Math $x_\(i)$ inline.")
            default: lines.append("")
            }
        }
        let source = lines.joined(separator: "\n")
        func threadCPU() -> Double {
            var t = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
            return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
        }
        let start = threadCPU()
        let doc = MarkdownNoteExport.document(MarkdownNoteExport.presentation(source)) { _ in nil }
        let seconds = threadCPU() - start
        #expect(doc.blocks.count > 1000)
        #expect(seconds < 3, "took \(seconds) s of CPU")
    }
}
