import Foundation
import Testing
@testable import NibMarkdown

/// Images in Live Preview are drawn in place of their syntax while the caret is elsewhere (scenario
/// `reveal.image.md`) and shown as written when it touches them (`wiki.embed.name-close`).
@Suite struct MarkdownImageTests {
    private func styles(_ d: MarkdownDocument, caret: Int?, mode: MDMode = .livePreview) -> [MDStyle] {
        let runs = MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length),
                                       selection: caret.map { NSRange(location: $0, length: 0) }, mode: mode)
        var out = [MDStyle](repeating: MDStyle(), count: d.length)
        for r in runs { for k in r.range.location..<r.range.end { out[k] = r.style } }
        return out
    }

    @Test func parsesEmbedsAndMarkdownImages() {
        #expect(MDImageRef.parse("![[pic.png]]") == MDImageRef(source: .file("pic.png"), embed: true, alt: ""))
        #expect(MDImageRef.parse("![[a/b c.JPG|300]]") == MDImageRef(source: .file("a/b c.JPG"), embed: true, alt: "", width: 300))
        #expect(MDImageRef.parse("![[pic.png|120x80]]")?.height == 80)
        #expect(MDImageRef.parse("![[pic.png|a caption]]")?.alt == "a caption")
        #expect(MDImageRef.parse("![[pic.png#x]]")?.source == .file("pic.png"))
        #expect(MDImageRef.parse("![alt](img/pic%20one.png)") == MDImageRef(source: .file("img/pic one.png"), embed: false, alt: "alt"))
        #expect(MDImageRef.parse("![alt|200](<img/a b.png> \"title\")") == MDImageRef(source: .file("img/a b.png"), embed: false, alt: "alt", width: 200))
        #expect(MDImageRef.parse("![x](pic.png \"t\")")?.source == .file("pic.png"))
        #expect(MDImageRef.parse("![x](https://example.com/a)") == MDImageRef(source: .web("https://example.com/a"), embed: false, alt: "x"))
    }

    @Test func notImages() {
        #expect(MDImageRef.parse("![[Note]]") == nil)
        #expect(MDImageRef.parse("![[Note.md]]") == nil)
        #expect(MDImageRef.parse("![[doc.pdf]]") == nil)
        #expect(MDImageRef.parse("![[logo.svg]]") == nil)
        #expect(MDImageRef.parse("![x](note.md)") == nil)
        #expect(MDImageRef.parse("![x](data:image/png;base64,AAAA)") == nil)
        #expect(MDImageRef.parse("![x]()") == nil)
    }

    @Test func displaySizeKeepsTheAspectAndTheColumn() {
        let r = MDImageRef(source: .file("a.png"), embed: true, alt: "")
        #expect(r.displaySize(natural: (400, 200), column: 700) == (400, 200))
        #expect(r.displaySize(natural: (1400, 700), column: 700) == (700, 350))
        var w = r
        w.width = 100
        #expect(w.displaySize(natural: (400, 200), column: 700) == (100, 50))
        w.height = 30
        #expect(w.displaySize(natural: (400, 200), column: 700) == (100, 30))
    }

    @Test func awayTheWholeImageIsHiddenAndItsFirstUnitDrawsIt() {
        // The recorded fixture: `x ![alt](pic.png) y`, away hides 2..<17.
        let d = MarkdownDocument("x ![alt](pic.png) y\n\nAway line")
        let away = styles(d, caret: d.length)
        for k in 2..<17 { #expect(away[k].syntax == .hidden, "unit \(k)") }
        #expect(away[2].image)
        #expect(!away[3].image)
        #expect(away[1].syntax == .none && away[17].syntax == .none)
        // Caret inside, or at its end: shown as written, no picture.
        for caret in [6, 17, 2] {
            let s = styles(d, caret: caret)
            #expect((2..<17).allSatisfy { s[$0].syntax == .shown && !s[$0].image }, "caret \(caret)")
        }
        // Source mode: always as written.
        #expect(!styles(d, caret: nil, mode: .source).contains { $0.image })
    }

    @Test func embedImageNoteEmbedAndFileEmbed() {
        let d = MarkdownDocument("![[pic.png]]\n![[Note]]\n![[doc.pdf]]\n\nend")
        let s = styles(d, caret: d.length)
        #expect(s[0].image && s[0].syntax == .hidden)
        #expect((1..<12).allSatisfy { s[$0].syntax == .hidden && !s[$0].image })
        // The note embed is drawn too (its text, by the editor), the syntax hidden.
        #expect(s[13].image && (13..<22).allSatisfy { s[$0].syntax == .hidden })
        // A PDF is drawn too (its first page, by the editor), the syntax hidden.
        #expect(s[23].image && (23..<35).allSatisfy { s[$0].syntax == .hidden })
    }

    @Test func fileEmbeds() {
        #expect(MDEmbedRef.isFileEmbed("![[doc.pdf]]"))
        #expect(MDEmbedRef.isFileEmbed("![[Folder/Report.docx|300]]"))
        #expect(MDEmbedRef.isFileEmbed("![[data.zip]]"))
        #expect(!MDEmbedRef.isFileEmbed("![[pic.png]]"))
        #expect(!MDEmbedRef.isFileEmbed("![[Note]]"))
        #expect(!MDEmbedRef.isFileEmbed("![[v1.2 notes]]"))
        #expect(!MDEmbedRef.isFileEmbed("[[doc.pdf]]"))
        #expect(MDEmbedRef.parse("![[Report.docx]]") == nil)
    }

    @Test func noteEmbedRefs() {
        #expect(MDEmbedRef.parse("![[Note]]") == MDEmbedRef(target: "Note", subpath: nil))
        #expect(MDEmbedRef.parse("![[Folder/Note#Details|alias]]") == MDEmbedRef(target: "Folder/Note", subpath: "Details"))
        #expect(MDEmbedRef.parse("![[Note#^block1]]") == MDEmbedRef(target: "Note", subpath: "^block1"))
        #expect(MDEmbedRef.parse("![[#Here]]") == MDEmbedRef(target: "", subpath: "Here"))
        #expect(MDEmbedRef.parse("![[v1.2 notes]]") == MDEmbedRef(target: "v1.2 notes", subpath: nil))
        #expect(MDEmbedRef.parse("![[Note.md]]") == MDEmbedRef(target: "Note.md", subpath: nil))
        #expect(MDEmbedRef.parse("![[pic.png]]") == nil)
        #expect(MDEmbedRef.parse("![[doc.pdf]]") == nil)
        #expect(MDEmbedRef.parse("![[]]") == nil)
    }

    @Test func adjacentImagesEachHaveTheirOwnHead() {
        let d = MarkdownDocument("![[a.png]]![[b.png]]\n\nend")
        let s = styles(d, caret: d.length)
        #expect(s[0].image && s[10].image)
        #expect(s.filter(\.image).count == 2)
    }
}
