import Foundation
import NibFormat
import Testing
@testable import NibTextExchange

/// An edited note switched back to a text document: the kept document's formatting returns on unchanged paragraphs.
@Suite struct KeptFormattingTests {
    private func kept() -> TextDocument {
        var title = TextBlock(type: .title, text: "Plan")
        title.paragraphFormat.align = .center
        var body = TextBlock(type: .paragraph, text: "Red words here")
        var red = TextRun(start: 0, length: 3)
        red.rgba = RGBA(hex: "#FF0000")
        red.commentIDs = ["c1"]
        body.runs = [red]
        var sub = TextBlock(type: .subtitle, text: "A subtitle")
        sub.paragraphFormat.lineSpacing = 2
        var changed = TextBlock(type: .paragraph, text: "Will change")
        changed.paragraphFormat.align = .right
        var other = TextRun(start: 0, length: 4)
        other.commentIDs = ["c2"]
        changed.runs = [other]
        var doc = TextDocument(blocks: [title, sub, body, changed])
        doc.page = TextPageFormat(paper: .letter, orientation: .landscape, margins: TextPageMargins(all: 36))
        doc.markdownTyping = false
        doc.defaultFont = "Georgia"
        doc.comments = ["c1": TextComment(text: "on red", author: "A"), "c2": TextComment(text: "on changed", author: "A")]
        return doc
    }

    @Test func unchangedParagraphsTakeTheirFormattingBack() {
        let doc = kept()
        // What the note reads as after an edit of the last paragraph (Markdown export, edited, imported).
        var md = MarkdownExport.markdown(from: doc) { _ in nil }
        md = md.replacingOccurrences(of: "Will change", with: "Has changed")
        let converted = MarkdownImport.document(from: md, fallbackTitle: "Plan")
        let r = KeptFormatting.reapply(kept: doc, onto: converted)
        #expect(r.document.page == doc.page)
        #expect(r.document.markdownTyping == false)
        #expect(r.document.defaultFont == "Georgia")
        #expect(r.document.blocks[0].type == .title)
        #expect(r.document.blocks[0].paragraphFormat.align == .center)
        let body = r.document.blocks.first { $0.text == "Red words here" }
        #expect(body?.runs == doc.blocks[2].runs)
        #expect(r.document.blocks.contains { $0.type == .subtitle && $0.paragraphFormat.lineSpacing == 2 })
        #expect(r.document.blocks.first { $0.text == "Has changed" }?.paragraphFormat.align == nil)
        #expect(Set(r.document.comments.keys) == ["c1"])
        #expect(r.commentsDropped == 1)
        #expect(r.paragraphsNotRestored == 1)
        #expect(r.summary == "1 edited paragraph lost its formatting and 1 comment was removed.")
    }

    @Test func nothingChangedNothingLost() {
        let doc = kept()
        let md = MarkdownExport.markdown(from: doc) { _ in nil }
        let r = KeptFormatting.reapply(kept: doc, onto: MarkdownImport.document(from: md, fallbackTitle: "Plan"))
        #expect(r.summary == nil)
        #expect(r.document.blocks.map(\.text) == doc.blocks.map(\.text))
        #expect(Set(r.document.comments.keys) == ["c1", "c2"])
    }

    @Test func aParagraphMovedToAHeadingIsNotTakenAsTheOldParagraph() {
        let doc = kept()
        let converted = MarkdownImport.document(from: "# Plan\n\n## Red words here\n", fallbackTitle: "Plan")
        let r = KeptFormatting.reapply(kept: doc, onto: converted)
        #expect(r.document.blocks.first { $0.text == "Red words here" }?.type == .heading2)
        #expect(r.document.blocks.first { $0.text == "Red words here" }?.runs.isEmpty == true)
    }

    @Test func idsStayUnique() {
        var doc = kept()
        doc.blocks.append(TextBlock(id: doc.blocks[2].id, type: .paragraph, text: "dup id"))
        let converted = MarkdownImport.document(from: "# Plan\n\nRed words here\n\nRed words here\n", fallbackTitle: "Plan")
        let r = KeptFormatting.reapply(kept: doc, onto: converted)
        let ids = r.document.blocks.map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}

@Suite struct MarkdownLossesTests {
    @Test func aPlainDocumentLosesNothing() {
        let doc = TextDocument(blocks: [TextBlock(type: .title, text: "T"), TextBlock(type: .heading2, text: "H"),
                                        TextBlock(type: .bullet, text: "b")])
        #expect(doc.markdownLosses.isEmpty)
    }

    @Test func everyKindOfLossIsNamed() {
        var run = TextRun(start: 0, length: 1)
        run.font = "Georgia"
        run.rgba = RGBA(hex: "#FF0000")
        var p = TextBlock(type: .paragraph, text: "x", runs: [run])
        p.paragraphFormat.align = .center
        var doc = TextDocument(blocks: [TextBlock(type: .title, text: "T"), p, TextBlock(type: .subtitle, text: "s"),
                                        TextBlock(type: .pageBreak)])
        doc.page = TextPageFormat(paper: .letter, orientation: .portrait, margins: TextPageMargins(all: 72))
        doc.comments = ["c": TextComment(text: "hi")]
        #expect(doc.markdownLosses == ["Fonts and text sizes", "Text colours and highlights", "Alignment, line spacing and indents",
                                       "Subtitles (become plain text)", "Page breaks",
                                       "Page setup (paper, margins, headers and footers)", "1 comment"])
    }
}
