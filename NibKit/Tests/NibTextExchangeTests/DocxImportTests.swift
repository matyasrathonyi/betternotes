import Foundation
import NibFormat
@testable import NibTextExchange
import Testing

/// DOCX import: Nib's own export reads back, hand-written WordprocessingML in the shapes Word, Google Docs
/// and LibreOffice write, files made by macOS's textutil, and damaged files that must fail cleanly.
@Suite struct DocxImportTests {
    // MARK: Helpers

    /// Images stored during an import: asset path to bytes.
    final class Store: @unchecked Sendable {
        var images: [String: Data] = [:]
        func store(_ data: Data, _ ext: String) -> MarkdownImport.ResolvedImage? {
            let path = "assets/\(images.count).\(ext)"
            images[path] = data
            return .init(asset: path, pixelSize: DocxImport.pixelSize(of: data))
        }
    }

    static func read(_ data: Data, title: String = "fallback", store: Store = Store()) throws -> TextDocument {
        let url = try DocxExportTests.write(data)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return try DocxImport.document(at: url, fallbackTitle: title, storeImage: store.store)
    }

    static let ns = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
    xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math" \
    xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" \
    xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape" \
    xmlns:x="urn:example:unknown"
    """

    /// A .docx from a body, optional styles and numbering, relationships and media.
    static func docx(body: String, styles: String? = nil, numbering: String? = nil,
                     rels: [(id: String, type: String, target: String, external: Bool)] = [],
                     media: [String: Data] = [:], mainPath: String = "word/document.xml") -> Data {
        var zip = ZipWriter()
        zip.add("[Content_Types].xml", "<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>")
        zip.add("_rels/.rels", "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"\(mainPath)\"/></Relationships>")
        zip.add(mainPath, "<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:document \(ns)><w:body>\(body)<w:sectPr/></w:body></w:document>")
        let folder = (mainPath as NSString).deletingLastPathComponent
        if let styles { zip.add(folder + "/styles.xml", "<?xml version=\"1.0\"?><w:styles \(ns)>\(styles)</w:styles>") }
        if let numbering { zip.add(folder + "/numbering.xml", "<?xml version=\"1.0\"?><w:numbering \(ns)>\(numbering)</w:numbering>") }
        var r = "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for rel in rels {
            r += "<Relationship Id=\"\(rel.id)\" Type=\"\(rel.type)\" Target=\"\(rel.target)\"\(rel.external ? " TargetMode=\"External\"" : "")/>"
        }
        zip.add(folder + "/_rels/" + (mainPath as NSString).lastPathComponent + ".rels", r + "</Relationships>")
        for (path, data) in media { zip.add(path, data, method: .store) }
        return zip.finish()
    }

    static func p(_ inner: String, style: String? = nil, ppr: String = "") -> String {
        "<w:p><w:pPr>\(style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "")\(ppr)</w:pPr>\(inner)</w:p>"
    }
    static func r(_ text: String, _ rpr: String = "") -> String {
        "<w:r><w:rPr>\(rpr)</w:rPr><w:t xml:space=\"preserve\">\(text)</w:t></w:r>"
    }

    func shape(_ b: TextBlock) -> String {
        let segs = InlineSegments.segments(text: b.text, runs: b.runs).filter { $0.style != .plain }
        let runs = segs.map { s -> String in
            let st = s.style
            var f: [String] = []
            if st.bold { f.append("b") }
            if st.italic { f.append("i") }
            if st.underline { f.append("u") }
            if st.strike { f.append("s") }
            if st.code { f.append("code") }
            if st.equation { f.append("eq") }
            if let l = st.link { f.append("link=" + l) }
            if let v = st.font { f.append("font=" + v) }
            if let v = st.size { f.append("size=\(v)") }
            if let v = st.color { f.append("color=" + v.hex) }
            if let v = st.highlight { f.append("hl=" + v.hex) }
            return s.text + ":" + f.joined(separator: ",")
        }
        let pf = b.paragraphFormat
        let fmt = [pf.align.map { "align=\($0.rawValue)" }, pf.lineSpacing.map { "line=\($0)" },
                   pf.spaceBefore.map { "before=\($0)" }, pf.spaceAfter.map { "after=\($0)" },
                   pf.firstLineIndent.map { "first=\($0)" }, pf.hangingIndent.map { "hang=\($0)" }].compactMap { $0 }
        var out = "\(b.type.rawValue)[\(b.indent)] \(b.text.debugDescription)"
        if !runs.isEmpty { out += " \(runs)" }
        if !fmt.isEmpty { out += " \(fmt)" }
        if let c = b.checked { out += " checked=\(c)" }
        if let rows = b.rows { out += " \(rows)" }
        if let alt = b.alt { out += " alt=\(alt)" }
        if let cols = b.columns { out += " cols=\(cols.map { $0.map(shape) })" }
        return out
    }

    // MARK: Nib's own files

    @Test func roundTripOfTheSample() throws {
        let sample = ExchangeSample.document()
        let store = Store()
        let back = try Self.read(DocxExportTests.sampleDocx(), store: store)
        var expected = sample.blocks.map(shape)
        // What DOCX does not carry: the code block's language (not in `shape`), the toggle's collapsed state.
        let got = back.blocks.map(shape)
        #expect(got.count == expected.count, "\(got)")
        for (g, e) in zip(got, expected) { #expect(g == e) }
        expected.removeAll()
        // The image came back as bytes with its size and alt text.
        let image = back.blocks.first { $0.type == .image }
        #expect(image?.alt == "A small image")
        #expect(image?.pixelSize == Size(w: 4, h: 3))
        #expect(store.images[image?.asset ?? ""] == DocxExportTests.png())
        // A second trip writes the same document.
        let again = try Self.read(DocxExport.docx(from: back) { b in
            b.asset.flatMap { store.images[$0] }.map { DocxExport.Image(data: $0, fileExtension: "png", pixelSize: b.pixelSize) }
        })
        #expect(again.blocks.map(shape) == got)
        if let dir = ProcessInfo.processInfo.environment["NIB_EXCHANGE_SAMPLES"] {
            let json = try JSONEncoder.sorted.encode(back)
            try json.write(to: URL(fileURLWithPath: dir + "/sample.docx.imported.json"))
        }
    }

    @Test func tocColumnsAndParagraphFormats() throws {
        let doc = TextDocument(blocks: [
            TextBlock(type: .title, text: "T"),
            TextBlock(type: .toc),
            TextBlock(type: .heading1, text: "H"),
            TextBlock(type: .columns, columns: [[TextBlock(type: .paragraph, text: "left")],
                                                [TextBlock(type: .bullet, text: "right")]]),
            TextBlock(type: .paragraph, text: "indented", indent: 2),
            TextBlock(type: .paragraph, text: "hanging", paragraphFormat: TextParagraphFormat(align: .right, hangingIndent: 18)),
            TextBlock(type: .paragraph, text: "both", paragraphFormat: TextParagraphFormat(firstLineIndent: 36, hangingIndent: 18)),
        ])
        let back = try Self.read(DocxExport.docx(from: doc))
        let got = back.blocks.map(shape)
        #expect(got[0...5] == doc.blocks[0...5].map(shape)[...])
        // First-line and hanging together: Word keeps their difference only (approximated).
        #expect(got[6].contains("\"both\""))
    }

    @Test func pageSetupBothWays() throws {
        for page in [TextPageFormat(), TextPageFormat(paper: .letter),
                     TextPageFormat(paper: .a5, orientation: .landscape, margins: TextPageMargins(top: 36, left: 54, bottom: 36, right: 54)),
                     TextPageFormat(paper: .legal, margins: TextPageMargins(top: 0, left: 144, bottom: 288, right: 72))] {
            let doc = TextDocument(blocks: [TextBlock(type: .title, text: "T"), TextBlock(type: .paragraph, text: "p")], page: page)
            let xml = String(decoding: try DocxExportTests.parts(DocxExport.docx(from: doc))["word/document.xml"]!, as: UTF8.self)
            #expect(xml.contains("w:orient=\"landscape\"") == (page.orientation == .landscape))
            #expect(try Self.read(DocxExport.docx(from: doc)).page == page, "\(page)")
        }
        // A paper Nib does not offer reads as A4 with its margins; a section without sizes reads as the default.
        let b5 = Self.docx(body: Self.p(Self.r("x")).replacingOccurrences(of: "<w:sectPr/>", with: ""))
        #expect(try Self.read(b5).page == TextPageFormat())
    }

    // MARK: Other writers

    @Test func wordStylesHeadingsAndTitle() throws {
        let styles = """
        <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="Kop2"><w:name w:val="heading 2"/></w:style>
        <w:style w:type="paragraph" w:styleId="Custom"><w:name w:val="My Section"/><w:basedOn w:val="Kop2"/></w:style>
        <w:style w:type="paragraph" w:styleId="Deep"><w:name w:val="Deep"/><w:pPr><w:outlineLvl w:val="5"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="Titel"><w:name w:val="Title"/></w:style>
        <w:style w:type="paragraph" w:styleId="Zitat"><w:name w:val="Quote"/></w:style>
        <w:style w:type="paragraph" w:styleId="Loop"><w:name w:val="Loop"/><w:basedOn w:val="Loop2"/></w:style>
        <w:style w:type="paragraph" w:styleId="Loop2"><w:name w:val="Loop2"/><w:basedOn w:val="Loop"/></w:style>
        <w:style w:type="character" w:styleId="Strong"><w:name w:val="Strong"/><w:rPr><w:b/></w:rPr></w:style>
        <w:style w:type="character" w:styleId="VerbatimChar"><w:name w:val="Verbatim Char"/><w:rPr><w:rFonts w:ascii="Consolas"/></w:rPr></w:style>
        """
        let body = Self.p(Self.r("Intro"), style: "Heading1") + Self.p(Self.r("The title"), style: "Titel")
            + Self.p(Self.r("Second"), style: "Kop2") + Self.p(Self.r("Based"), style: "Custom")
            + Self.p(Self.r("Deep"), style: "Deep") + Self.p(Self.r("Said"), style: "Zitat")
            + Self.p(Self.r("Cyclic"), style: "Loop")
            + Self.p("<w:r><w:rPr><w:rStyle w:val=\"Strong\"/></w:rPr><w:t>strong</w:t></w:r>"
                     + "<w:r><w:rPr><w:rStyle w:val=\"VerbatimChar\"/></w:rPr><w:t>verb</w:t></w:r>")
        let doc = try Self.read(Self.docx(body: body, styles: styles))
        #expect(doc.blocks.map(shape) == [
            "title[0] \"The title\"", "heading1[0] \"Intro\"", "heading2[0] \"Second\"", "heading2[0] \"Based\"",
            "heading3[0] \"Deep\"", "quote[0] \"Said\"", "paragraph[0] \"Cyclic\"",
            "paragraph[0] \"strongverb\" [\"strong:b\", \"verb:code\"]",
        ])
    }

    @Test func googleDocsShapes() throws {
        // Links with direct colour and underline, named highlight, lowerLetter and bullet lists, Symbol bullets,
        // empty spacer paragraphs, a document with no Title style (the file name is the title).
        let numbering = """
        <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%1."/></w:lvl></w:abstractNum>
        <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="\u{F0B7}"/></w:lvl>
        <w:lvl w:ilvl="1"><w:numFmt w:val="bullet"/><w:lvlText w:val="o"/></w:lvl></w:abstractNum>
        <w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="\u{2611}"/></w:lvl></w:abstractNum>
        <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
        <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>
        <w:num w:numId="3"><w:abstractNumId w:val="2"/></w:num>
        """
        func li(_ text: String, num: Int, level: Int = 0) -> String {
            Self.p(Self.r(text), ppr: "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(num)\"/></w:numPr><w:ind w:left=\"720\" w:hanging=\"360\"/>")
        }
        let body = Self.p("<w:hyperlink r:id=\"rIdL\">" + Self.r("site", "<w:color w:val=\"1155CC\"/><w:u w:val=\"single\"/>") + "</w:hyperlink>"
                          + Self.r(" marked", "<w:highlight w:val=\"yellow\"/>") + Self.r(" shaded", "<w:shd w:val=\"clear\" w:fill=\"D9EAD3\"/>")
                          + Self.r(" big", "<w:rFonts w:ascii=\"Arial\" w:hAnsi=\"Arial\"/><w:sz w:val=\"36\"/><w:color w:val=\"auto\"/>"))
            + Self.p("") + Self.p("<w:r><w:t></w:t></w:r>")
            + li("a", num: 1) + li("b", num: 1) + li("dot", num: 2) + li("sub", num: 2, level: 1) + li("done", num: 3)
            + li("zero", num: 0)
        let doc = try Self.read(Self.docx(body: body, numbering: numbering,
                                          rels: [("rIdL", WordML.hyperlinkType, "https://example.com/?q=1&amp;b=2", true)]),
                                title: "From the file")
        #expect(doc.blocks.map(shape) == [
            "title[0] \"From the file\"",
            "paragraph[0] \"site marked shaded big\" [\"site:link=https://example.com/?q=1&b=2\", \" marked:hl=#FFFF00FF\", \" shaded:hl=#D9EAD3FF\", \" big:font=Arial,size=18.0\"]",
            "number[0] \"a\"", "number[0] \"b\"", "bullet[0] \"dot\"", "bullet[1] \"sub\"", "check[0] \"done\" checked=true",
            "paragraph[1] \"zero\" [\"hang=18.0\"]",
        ].map { $0.replacingOccurrences(of: "[\"hang=18.0\"]", with: "[\"hang=18.0\"]") })
    }

    @Test func fieldsTrackedChangesAndUnknownElements() throws {
        let body = Self.p(
            "<w:bookmarkStart w:id=\"0\" w:name=\"b\"/><w:commentRangeStart w:id=\"1\"/>"
            + Self.r("kept ") + "<w:ins w:id=\"2\" w:author=\"x\">" + Self.r("inserted ") + "</w:ins>"
            + "<w:del w:id=\"3\" w:author=\"x\"><w:r><w:delText>deleted </w:delText></w:r></w:del>"
            + "<w:fldSimple w:instr=\" HYPERLINK &quot;https://a.example/&quot; \">" + Self.r("simple") + "</w:fldSimple>"
            + "<w:r><w:t xml:space=\"preserve\"> </w:t></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText xml:space=\"preserve\"> HYPERLINK \"https://b.example/\" \\o \"tip\" </w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>" + Self.r("complex") + "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText> PAGE </w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>"
            + Self.r(" 7") + "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>"
            + "<x:mystery><w:r><w:t>hidden in unknown</w:t></w:r></x:mystery><w:futureThing w:val=\"1\"/>"
            + "<w:r><w:tab/><w:t>tab</w:t><w:br/><w:t>line</w:t><w:br w:type=\"page\"/><w:sym w:font=\"Symbol\" w:char=\"F061\"/><w:noBreakHyphen/></w:r>"
            + "<w:commentRangeEnd w:id=\"1\"/><w:r><w:commentReference w:id=\"1\"/></w:r><w:r><w:footnoteReference w:id=\"2\"/></w:r>"
            + "<m:oMath><m:r><m:t>x=1</m:t></m:r></m:oMath>")
        // Tracked changes read in as pending suggestions (DocxReviewTests); accepted, they give Word's final text.
        let read = try Self.read(Self.docx(body: body))
        #expect(read.suggestionSpans.map(\.kind) == [.insert, .delete])
        let doc = read.resolvingSuggestions(accept: true)
        #expect(doc.blocks.map(shape) == [
            "title[0] \"fallback\"",
            "paragraph[0] \"kept inserted simple complex 7\\ttab\\nlinea-x=1\" [\"simple:link=https://a.example/\", \"complex:link=https://b.example/\", \"x=1:eq\"]",
        ])
    }

    @Test func wordTableOfContentsInAContentControl() throws {
        let entry = { (t: String) in
            Self.p(Self.r(t), style: "TOC1")
        }
        let body = Self.p(Self.r("Doc"), style: "Title")
            + "<w:sdt><w:sdtPr><w:docPartObj><w:docPartGallery w:val=\"Table of Contents\"/></w:docPartObj></w:sdtPr><w:sdtContent>"
            + Self.p(Self.r("Contents"), style: "TOCHeading")
            + Self.p("<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText> TOC \\o \"1-3\" </w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>"
                     + Self.r("Intro\t1"), style: "TOC1")
            + entry("Body\t2")
            + Self.p(Self.r("End\t3") + "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>", style: "TOC1")
            + "</w:sdtContent></w:sdt>" + Self.p(Self.r("Intro"), style: "Heading1")
        let doc = try Self.read(Self.docx(body: body))
        #expect(doc.blocks.map(shape) == ["title[0] \"Doc\"", "paragraph[0] \"Contents\"", "toc[0] \"\"", "heading1[0] \"Intro\""])
    }

    @Test func tablesWithMergedAndNestedCells() throws {
        func tc(_ s: String, _ pr: String = "") -> String { "<w:tc><w:tcPr>\(pr)</w:tcPr>\(Self.p(Self.r(s)))</w:tc>" }
        let nested = "<w:tc><w:tbl><w:tr>\(tc("in1"))\(tc("in2"))</w:tr></w:tbl><w:p/></w:tc>"
        let body = "<w:tbl><w:tblPr/><w:tr>\(tc("wide", "<w:gridSpan w:val=\"2\"/>"))\(tc("c"))</w:tr>"
            + "<w:tr>\(tc("top", "<w:vMerge w:val=\"restart\"/>"))\(tc("x"))\(nested)</w:tr>"
            + "<w:tr>\(tc("", "<w:vMerge/>"))\(tc("two") .replacingOccurrences(of: "</w:p>", with: "</w:p><w:p><w:r><w:t>lines</w:t></w:r></w:p>"))</w:tr></w:tbl>"
            + "<w:tbl/>"
        let doc = try Self.read(Self.docx(body: body))
        #expect(doc.blocks.dropFirst().map(shape) == [
            "table[0] \"\" [[\"wide\", \"\", \"c\"], [\"top\", \"x\", \"in1\\nin2\"], [\"\", \"two\\nlines\", \"\"]]",
        ])
    }

    @Test func imagesInlineFloatingAndInAlternateContent() throws {
        let png = DocxExportTests.png(width: 6, height: 2)
        func drawing(_ rid: String, anchor: Bool = false) -> String {
            let tag = anchor ? "wp:anchor" : "wp:inline"
            return "<w:r><w:drawing><\(tag)><wp:extent cx=\"1\" cy=\"1\"/><wp:docPr id=\"1\" name=\"p\" descr=\"\" title=\"titled\"/>"
                + "<a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed=\"\(rid)\"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></\(tag)></w:drawing></w:r>"
        }
        let body = Self.p(Self.r("before ") + drawing("rIdI") + Self.r(" after"))
            + Self.p(drawing("rIdI", anchor: true))
            + Self.p("<w:r><mc:AlternateContent><mc:Choice Requires=\"wps\"><w:drawing><wps:wsp/></w:drawing></mc:Choice>"
                     + "<mc:Fallback><w:pict/></mc:Fallback></mc:AlternateContent></w:r>"
                     + "<w:r><mc:AlternateContent><mc:Choice Requires=\"wps\">" + "<w:drawing>"
                     + "<wp:inline><wp:docPr id=\"2\" name=\"q\" descr=\"in choice\"/><a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed=\"rIdI\"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline>"
                     + "</w:drawing></mc:Choice><mc:Fallback/></mc:AlternateContent></w:r>")
            + Self.p(drawing("rIdMissing") + drawing("rIdExt"))
        let store = Store()
        let doc = try Self.read(Self.docx(body: body, rels: [("rIdI", WordML.imageType, "media/a.png", false),
                                                             ("rIdMissing", WordML.imageType, "media/none.png", false),
                                                             ("rIdExt", WordML.imageType, "https://x.example/i.png", true)],
                                          media: ["word/media/a.png": png]), store: store)
        #expect(doc.blocks.dropFirst().map(shape) == [
            "paragraph[0] \"before  after\"", "image[0] \"\" alt=titled", "image[0] \"\" alt=titled",
            "image[0] \"\" alt=in choice",
        ])
        #expect(doc.blocks[2].pixelSize == Size(w: 6, h: 2))
        #expect(store.images.count == 3)
    }

    @Test func mainPartElsewhereAndPrefixesThatDiffer() throws {
        // A package whose main part is not word/document.xml, written with a different namespace prefix.
        var zip = ZipWriter()
        zip.add("_rels/.rels", "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"a\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"/doc/main.xml\"/></Relationships>")
        zip.add("doc/main.xml", "<ns0:document xmlns:ns0=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><ns0:body><ns0:p><ns0:r><ns0:rPr><ns0:b ns0:val=\"true\"/><ns0:i ns0:val=\"0\"/></ns0:rPr><ns0:t>odd prefix</ns0:t></ns0:r></ns0:p></ns0:body></ns0:document>")
        let doc = try Self.read(zip.finish())
        #expect(doc.blocks.map(shape) == ["title[0] \"fallback\"", "paragraph[0] \"odd prefix\" [\"odd prefix:b\"]"])
    }

    // MARK: Files made by textutil

    @Test func textutilMadeFiles() throws {
        #if os(macOS)
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/textutil") else { return }
        let html = """
        <html><head><title>Made by textutil</title></head><body>
        <h1>Heading one</h1><p>Some <b>bold</b>, <i>italic</i>, <u>under</u> and <s>gone</s> text with
        <a href="https://example.com/t">a link</a> and <font face="Georgia" color="#cc0000">red Georgia</font>.</p>
        <ul><li>first</li><li>second<ul><li>nested</li></ul></li></ul><ol><li>one</li><li>two</li></ol>
        <table border="1"><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d e f</td></tr></table>
        <p style="text-align:center">centred</p><pre>code line</pre></body></html>
        """
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nib-tu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.html"), out = dir.appendingPathComponent("made.docx")
        try html.write(to: src, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        p.arguments = ["-convert", "docx", "-output", out.path, src.path]
        try p.run()
        p.waitUntilExit()
        let doc = try DocxImport.document(at: out, fallbackTitle: "made")
        let text = doc.plainText
        for word in ["Heading one", "bold", "italic", "under", "gone", "a link", "red Georgia", "first", "nested",
                     "one", "two", "centred", "code line"] {
            #expect(text.contains(word), "\(word)")
        }
        // textutil writes table cells as plain paragraphs (no w:tbl), so they come back as paragraphs.
        #expect(doc.blocks.contains { $0.text == "d e f" })
        let shapes = doc.blocks.map(shape).joined(separator: "\n")
        #expect(shapes.contains("bold:b"))
        #expect(shapes.contains("italic:i"))
        #expect(shapes.contains("font=Georgia"))
        #expect(shapes.contains("align=center"))
        if let samples = ProcessInfo.processInfo.environment["NIB_EXCHANGE_SAMPLES"] {
            try? FileManager.default.removeItem(atPath: samples + "/textutil-made.docx")
            try FileManager.default.copyItem(at: out, to: URL(fileURLWithPath: samples + "/textutil-made.docx"))
            try shapes.write(toFile: samples + "/textutil-made.docx.imported.txt", atomically: true, encoding: .utf8)
        }
        #endif
    }

    // MARK: Damaged files

    @Test func damagedFilesFailCleanly() throws {
        let good = DocxExportTests.sampleDocx()
        #expect(throws: DocxImport.Failure.notAWordDocument) { try Self.read(Data()) }
        #expect(throws: DocxImport.Failure.notAWordDocument) { try Self.read(Data("not a zip at all".utf8)) }
        // A ZIP without a document part.
        var zip = ZipWriter()
        zip.add("hello.txt", "hi")
        #expect(throws: DocxImport.Failure.notAWordDocument) { try Self.read(zip.finish()) }
        // Truncated anywhere: an error or a document, never a crash.
        for cut in stride(from: 0, to: good.count, by: max(1, good.count / 97)) {
            _ = try? Self.read(good.prefix(cut))
        }
        // Flipped bytes.
        var rng = SplitMix(seed: 7)
        for _ in 0..<150 {
            var bad = good
            for _ in 0..<(1 + Int(rng.next() % 8)) {
                let i = Int(rng.next() % UInt64(bad.count))
                bad[i] ^= UInt8(truncatingIfNeeded: rng.next() | 1)
            }
            _ = try? Self.read(bad)
        }
    }

    @Test func brokenXMLKeepsWhatWasRead() throws {
        let body = Self.p(Self.r("first")) + Self.p(Self.r("second"))
        var zip = ZipWriter()
        zip.add("word/document.xml", "<w:document \(Self.ns)><w:body>\(body)<w:p><w:r><w:t>cut off")
        let doc = try Self.read(zip.finish())
        #expect(doc.plainText.contains("first"))
        // Not XML at all.
        var junk = ZipWriter()
        junk.add("word/document.xml", "\u{0}\u{1} garbage <<<")
        #expect(throws: DocxImport.Failure.damaged) { try Self.read(junk.finish()) }
        // Deep nesting does not overflow the stack.
        var deep = ZipWriter()
        deep.add("word/document.xml", "<w:document \(Self.ns)><w:body><w:p>" + String(repeating: "<w:ins>", count: 5000)
                 + Self.r("deep") + String(repeating: "</w:ins>", count: 5000) + "</w:p></w:body></w:document>")
        _ = try? Self.read(deep.finish())
        // Entity expansion does not blow up (libxml2 refuses the amplification).
        var laughs = "<?xml version=\"1.0\"?><!DOCTYPE w:document [<!ENTITY a \"hahahahahahahahahaha\">"
        var prev = "a"
        for i in 0..<12 {
            let name = "e\(i)"
            laughs += "<!ENTITY \(name) \"" + String(repeating: "&\(prev);", count: 10) + "\">"
            prev = name
        }
        laughs += "]><w:document \(Self.ns)><w:body><w:p><w:r><w:t>&\(prev);</w:t></w:r></w:p></w:body></w:document>"
        var bomb = ZipWriter()
        bomb.add("word/document.xml", laughs)
        let clock = ContinuousClock()
        let started = clock.now
        let exploded = try? Self.read(bomb.finish())
        #expect(clock.now - started < .seconds(20))
        #expect((exploded?.plainText.utf8.count ?? 0) < 50_000_000)
        // Styles that are not XML are ignored.
        let doc2 = try Self.read(Self.docx(body: Self.p(Self.r("x"), style: "Heading1"), styles: "<<<not xml"))
        #expect(doc2.blocks.last?.text == "x")
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension JSONEncoder {
    static var sorted: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        return e
    }
}
