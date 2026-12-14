import Foundation
import NibFormat
@testable import NibTextExchange
import Testing

/// Comments and suggested edits through Word files (DocxReview.swift): Nib to .docx to Nib keeps the text, the
/// anchors, replies, resolved state and pending insertions and deletions; a hand-written Word file reads in; Markdown
/// drops them.
@Suite struct DocxReviewTests {
    /// "Cells tiny are small." / "Membranes hold them." with a comment over "small." to "Membranes", a reply, a
    /// resolved comment on "hold", "tiny " suggested inserted and "small" suggested deleted.
    static func sample() -> TextDocument {
        var c1 = TextRun(start: 15, length: 6)
        c1.commentIDs = ["C1"]
        var del = TextRun(start: 15, length: 5)
        del.suggestDelete = "D"
        var ins = TextRun(start: 6, length: 5)
        ins.suggestInsert = "I"
        var c2 = TextRun(start: 0, length: 9)
        c2.commentIDs = ["C1"]
        var c3 = TextRun(start: 10, length: 4)
        c3.commentIDs = ["C2"]
        var thread = TextComment(text: "Check size", created: Date(timeIntervalSince1970: 1_800_000_000), quote: "small.\nMembranes")
        thread.replies["R"] = TextCommentReply(text: "Done\nfor now", created: Date(timeIntervalSince1970: 1_800_000_100))
        return TextDocument(
            blocks: [TextBlock(id: "T", type: .title, text: "Review"),
                     TextBlock(id: "A", type: .paragraph, text: "Cells tiny are small.", runs: [ins, del, c1]),
                     TextBlock(id: "B", type: .paragraph, text: "Membranes hold them.", runs: [c2, c3])],
            comments: ["C1": thread, "C2": TextComment(text: "Verb?", resolved: true, quote: "hold")],
            suggestions: ["I": TextSuggestion(created: Date(timeIntervalSince1970: 1_800_000_200)), "D": TextSuggestion()])
    }

    static func roundTrip(_ doc: TextDocument) throws -> TextDocument {
        try DocxImportTests.read(DocxExport.docx(from: doc), title: "Review")
    }

    @Test func partsAreWellFormedAndListed() throws {
        let parts = try DocxExportTests.parts(DocxExport.docx(from: Self.sample()))
        for name in ["word/document.xml", "word/comments.xml", "word/commentsExtended.xml", "[Content_Types].xml",
                     "word/_rels/document.xml.rels"] {
            let data = try #require(parts[name], "missing \(name)")
            let parser = XMLParser(data: data)
            let check = DocxExportTests.WellFormed()
            parser.delegate = check
            #expect(parser.parse() && check.error == nil, "\(name) is not well formed")
        }
        let body = String(decoding: parts["word/document.xml"]!, as: UTF8.self)
        #expect(body.components(separatedBy: "<w:commentRangeStart").count - 1 == 3)   // thread, its reply, the second
        #expect(body.components(separatedBy: "<w:commentRangeEnd").count - 1 == 3)
        #expect(body.contains("<w:ins ") && body.contains("<w:del ") && body.contains("<w:delText"))
        let ex = String(decoding: parts["word/commentsExtended.xml"]!, as: UTF8.self)
        #expect(ex.contains("w15:paraIdParent") && ex.contains("w15:done=\"1\""))
    }

    @Test func aDocumentWithoutThemWritesNoCommentParts() throws {
        let parts = try DocxExportTests.parts(DocxExport.docx(from: TextDocument(blocks: [TextBlock(type: .paragraph, text: "x")])))
        #expect(parts["word/comments.xml"] == nil)
    }

    @Test func roundTripKeepsTextAnchorsThreadsAndSuggestions() throws {
        let src = Self.sample()
        let back = try Self.roundTrip(src)
        #expect(back.blocks.map(\.text) == src.blocks.map(\.text))
        #expect(back.comments.count == 2)
        let thread = try #require(back.comments.values.first { $0.text == "Check size" })
        let threadID = try #require(back.comments.first { $0.value.text == "Check size" }?.key)
        #expect(back.anchoredText(threadID) == "small.\nMembranes")
        #expect(thread.replies.values.map(\.text) == ["Done\nfor now"])
        #expect(thread.created == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(!thread.resolved)
        let resolved = try #require(back.comments.first { $0.value.text == "Verb?" })
        #expect(resolved.value.resolved)
        #expect(back.anchoredText(resolved.key) == "hold")
        let spans = back.suggestionSpans
        #expect(spans.map(\.kind) == [.insert, .delete])
        #expect(spans.map { (back.blocks[$0.block].text as NSString).substring(with: NSRange($0.range)) } == ["tiny ", "small"])
        #expect(back.suggestions.count == 2)
        #expect(back.withoutSuggestions.blocks[1].text == src.withoutSuggestions.blocks[1].text)
        #expect(back.resolvingSuggestions(accept: true).blocks[1].text == "Cells tiny are .")
    }

    @Test func wordFileWithCommentsAndChangesReadsIn() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let body = DocxImportTests.p("<w:r><w:t xml:space=\"preserve\">The </w:t></w:r><w:commentRangeStart w:id=\"5\"/>"
            + "<w:del w:id=\"1\" w:author=\"Ann\" w:date=\"2026-01-02T03:04:05Z\"><w:r><w:delText>old</w:delText></w:r></w:del>"
            + "<w:ins w:id=\"2\" w:author=\"Ann\" w:date=\"2026-01-02T03:04:05Z\"><w:r><w:t>new</w:t></w:r></w:ins>"
            + "<w:commentRangeEnd w:id=\"5\"/><w:r><w:commentReference w:id=\"5\"/></w:r><w:r><w:t xml:space=\"preserve\"> text.</w:t></w:r>")
        var data = DocxImportTests.docx(body: body, rels: [("rIdC", WordReview.commentsType, "comments.xml", false)])
        // Add the comments part to the package.
        let url = try DocxExportTests.write(data)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var parts = try DocxExportTests.parts(data)
        parts["word/comments.xml"] = Data(("<?xml version=\"1.0\"?><w:comments xmlns:w=\"\(w)\"><w:comment w:id=\"5\" w:author=\"Ann\""
            + " w:date=\"2026-01-02T03:04:05Z\"><w:p><w:r><w:t>Why?</w:t></w:r></w:p></w:comment></w:comments>").utf8)
        var zip = ZipWriter()
        for (k, v) in parts.sorted(by: { $0.key < $1.key }) { zip.add(k, v) }
        data = zip.finish()
        let doc = try DocxImportTests.read(data)
        let para = try #require(doc.blocks.first { $0.text.contains("text.") })
        #expect(para.text == "The oldnew text.")
        let comment = try #require(doc.comments.values.first)
        #expect(comment.text == "Why?" && comment.author == "Ann")
        #expect(doc.anchoredText(doc.comments.keys.first!) == "oldnew")
        #expect(doc.suggestionSpans.map(\.kind) == [.delete, .insert])
        #expect(doc.withoutSuggestions.blocks.first { $0.id == para.id }?.text == "The old text.")
    }

    @Test func markdownDropsThemAndShowsTheOriginal() {
        let md = MarkdownExport.markdown(from: Self.sample())
        #expect(md.contains("Cells are small."))
        #expect(!md.contains("tiny"))
    }

    @Test func aTrackedChangeInATableCellReadsAsWordsAcceptedView() throws {
        let cell = "<w:tc><w:p><w:del w:id=\"1\" w:author=\"Ann\"><w:r><w:delText>old</w:delText></w:r></w:del>"
            + "<w:ins w:id=\"2\" w:author=\"Ann\"><w:r><w:t>new</w:t></w:r></w:ins></w:p></w:tc>"
        let body = "<w:tbl><w:tr>\(cell)<w:tc><w:p><w:r><w:t>b</w:t></w:r></w:p></w:tc></w:tr></w:tbl>"
            + DocxImportTests.p("<w:r><w:t>after</w:t></w:r>")
        let doc = try DocxImportTests.read(DocxImportTests.docx(body: body))
        let table = try #require(doc.blocks.first { $0.type == .table })
        #expect(table.rows?.first?.first == "new")
        #expect(!doc.hasSuggestions)
    }

    @Test func aPendingMoveReadsAsADeletionAndAnInsertion() throws {
        let body = DocxImportTests.p("<w:moveFrom w:id=\"1\" w:author=\"Ann\"><w:r><w:delText>gone </w:delText></w:r></w:moveFrom>"
            + "<w:r><w:t>stay</w:t></w:r><w:moveTo w:id=\"2\" w:author=\"Ann\"><w:r><w:t> here</w:t></w:r></w:moveTo>")
        let doc = try DocxImportTests.read(DocxImportTests.docx(body: body))
        let para = try #require(doc.blocks.first { $0.text.contains("stay") })
        #expect(para.text == "gone stay here")
        #expect(doc.suggestionSpans.map(\.kind) == [.delete, .insert])
    }

    @Test func aCommentWithoutARangeEndEndsAtItsReference() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let body = DocxImportTests.p("<w:commentRangeStart w:id=\"5\"/><w:r><w:t>marked</w:t></w:r>"
            + "<w:r><w:commentReference w:id=\"5\"/></w:r><w:r><w:t xml:space=\"preserve\"> plain</w:t></w:r>")
            + DocxImportTests.p("<w:r><w:t>next</w:t></w:r>")
        var parts = try DocxExportTests.parts(DocxImportTests.docx(body: body, rels: [("rIdC", WordReview.commentsType, "comments.xml", false)]))
        parts["word/comments.xml"] = Data(("<?xml version=\"1.0\"?><w:comments xmlns:w=\"\(w)\"><w:comment w:id=\"5\" w:author=\"Ann\">"
            + "<w:p><w:r><w:t>Hm</w:t></w:r></w:p></w:comment></w:comments>").utf8)
        var zip = ZipWriter()
        for (k, v) in parts.sorted(by: { $0.key < $1.key }) { zip.add(k, v) }
        let doc = try DocxImportTests.read(zip.finish())
        #expect(doc.anchoredText(try #require(doc.comments.keys.first)) == "marked")
    }

    @Test func codeBlocksKeepTheirMarksAndAnOpenCommentClosesAfterATable() throws {
        var ins = TextRun(start: 4, length: 3)
        ins.suggestInsert = "I"
        var c = TextRun(start: 0, length: 3)
        c.commentIDs = ["C"]
        let doc = TextDocument(blocks: [TextBlock(id: "K", type: .code, text: "let new", runs: [ins, c]),
                                        TextBlock(type: .table, rows: [["a", "b"]])],
                               comments: ["C": TextComment(text: "Name?")], suggestions: ["I": TextSuggestion()])
        let body = String(decoding: try #require(DocxExportTests.parts(DocxExport.docx(from: doc))["word/document.xml"]), as: UTF8.self)
        #expect(body.contains("<w:ins "))
        #expect(body.components(separatedBy: "<w:commentRangeEnd").count - 1 == 1)
        #expect(body.components(separatedBy: "<w:commentReference").count - 1 == 1)
        #expect(!body.contains("w:date=\"1970"))
    }
}
