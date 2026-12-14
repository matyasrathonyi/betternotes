import CoreGraphics
import Foundation
import ImageIO
import NibFormat
@testable import NibTextExchange
import Testing
import UniformTypeIdentifiers

/// DOCX export: the package is a valid ZIP of well-formed parts, each mapped feature appears in the XML,
/// and macOS's own converter (textutil) reads the text back.
@Suite struct DocxExportTests {
    static func png(width: Int = 4, height: Int = 3) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    static func sampleDocx() -> Data {
        DocxExport.docx(from: ExchangeSample.document()) { b in
            b.asset == nil ? nil : DocxExport.Image(data: png(), fileExtension: "png", pixelSize: b.pixelSize)
        }
    }

    static func write(_ data: Data, name: String = "out.docx") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nib-docx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    static func parts(_ data: Data) throws -> [String: Data] {
        let url = try write(data)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let zip = try ZipArchive(url: url)
        var out: [String: Data] = [:]
        for e in zip.entries { out[e.path] = try zip.data(of: e, limit: 64 << 20) }
        return out
    }

    final class WellFormed: NSObject, XMLParserDelegate {
        var error: Error?
        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { error = parseError }
    }

    @Test func zipRoundTripsThroughTheReader() throws {
        var zip = ZipWriter()
        let big = Data(String(repeating: "compressible text ", count: 2000).utf8)
        zip.add("a/b.xml", big)
        zip.add("raw.bin", Data([1, 2, 3, 255]), method: .store)
        zip.add("empty.txt", Data())
        let p = try Self.parts(zip.finish())
        #expect(p["a/b.xml"] == big)
        #expect(p["raw.bin"] == Data([1, 2, 3, 255]))
        #expect(p["empty.txt"] == Data())
    }

    @Test func partsArePresentAndWellFormed() throws {
        let p = try Self.parts(Self.sampleDocx())
        for name in ["[Content_Types].xml", "_rels/.rels", "word/document.xml", "word/_rels/document.xml.rels",
                     "word/styles.xml", "word/numbering.xml", "word/settings.xml", "docProps/core.xml",
                     "word/media/image1.png"] {
            #expect(p[name] != nil, "\(name)")
        }
        for (name, data) in p where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            let parser = XMLParser(data: data)
            let check = WellFormed()
            parser.delegate = check
            #expect(parser.parse(), "\(name): \(String(describing: check.error))")
        }
        #expect(p["word/media/image1.png"] == Self.png())
    }

    @Test func featuresAppearInTheXML() throws {
        let p = try Self.parts(Self.sampleDocx())
        let doc = String(decoding: p["word/document.xml"]!, as: UTF8.self)
        let rels = String(decoding: p["word/_rels/document.xml.rels"]!, as: UTF8.self)
        let numbering = String(decoding: p["word/numbering.xml"]!, as: UTF8.self)
        for needle in [
            "<w:pStyle w:val=\"Title\"/>", "<w:pStyle w:val=\"Heading1\"/>", "<w:pStyle w:val=\"Heading2\"/>",
            "<w:pStyle w:val=\"Heading3\"/>", "<w:pStyle w:val=\"Quote\"/>", "<w:pStyle w:val=\"NibCode\"/>",
            "<w:pStyle w:val=\"NibEquation\"/>", "<w:pStyle w:val=\"NibDivider\"/>",
            "<w:b/>", "<w:i/>", "<w:u w:val=\"single\"/>", "<w:strike/>",
            "<w:rStyle w:val=\"NibCodeChar\"/>", "<w:rStyle w:val=\"NibEquationChar\"/>",
            "w:ascii=\"Georgia\"", "<w:sz w:val=\"40\"/>", "<w:color w:val=\"CC2200\"/>", "w:fill=\"FFEE00\"",
            "<w:jc w:val=\"center\"/>", "<w:jc w:val=\"both\"/>", "w:line=\"360\"", "w:before=\"120\"", "w:after=\"240\"",
            "w:firstLine=\"720\"", "<w:br/>", "<w:hyperlink r:id=", "<w:tbl>", "<w:gridCol", "<a:blip r:embed=",
            "descr=\"A small image\"", "<w:pgSz w:w=\"11906\" w:h=\"16838\"/>",
        ] {
            #expect(doc.contains(needle), "\(needle)")
        }
        #expect(rels.contains("Target=\"https://example.com/page\" TargetMode=\"External\""))
        // Lists: nested bullets at level 1, numbered items at level 2 with their own restarting list, boxes.
        #expect(doc.contains("<w:ilvl w:val=\"1\"/><w:numId w:val=\"1\"/>"))
        #expect(doc.contains("<w:ilvl w:val=\"2\"/><w:numId w:val=\"6\"/>"))
        #expect(doc.contains("<w:numId w:val=\"3\"/>") && doc.contains("<w:numId w:val=\"4\"/>"))
        #expect(numbering.contains("<w:num w:numId=\"7\"><w:abstractNumId w:val=\"7\"/>"))
        #expect(numbering.contains("<w:abstractNum w:abstractNumId=\"7\">"))
    }

    @Test func numberedListsRestartAfterOtherBlocks() throws {
        let doc = TextDocument(blocks: [
            TextBlock(type: .title, text: "T"),
            TextBlock(type: .number, text: "a"), TextBlock(type: .number, text: "b"),
            TextBlock(type: .paragraph, text: "break"),
            TextBlock(type: .number, text: "c"),
            TextBlock(type: .number, text: "d"), TextBlock(type: .paragraph, text: "inside", indent: 1),
            TextBlock(type: .number, text: "e"),
        ])
        let xml = String(decoding: try Self.parts(DocxExport.docx(from: doc))["word/document.xml"]!, as: UTF8.self)
        let ids = xml.components(separatedBy: "<w:numId w:val=\"").dropFirst().map { $0.prefix(while: { $0 != "\"" }) }
        #expect(ids == ["6", "6", "7", "7", "7"])
    }

    @Test func textutilReadsTheText() throws {
        #if os(macOS)
        let url = try Self.write(Self.sampleDocx(), name: "sample.docx")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/textutil") else { return }
        let txt = try Self.textutil(url, to: "txt")
        // textutil keeps text, bold, italic, fonts and tables; it drops links, images and their alt text (also in
        // files it writes itself), so those are checked in the XML above and by the reader.
        for block in ExchangeSample.document().blocks where block.type != .image {
            for line in block.plainText.split(whereSeparator: { $0 == "\n" || $0 == "\t" }) where !line.isEmpty {
                #expect(txt.contains(line), "\(line)")
            }
        }
        let html = try Self.textutil(url, to: "html")
        #expect(html.contains("Georgia"))
        #expect(html.contains("<b>bold</b>") || html.contains("font-weight: bold"))
        #expect(html.contains("<i>italic</i>") || html.contains("font-style: italic"))
        #expect(html.contains("<table"))
        if let dir = ProcessInfo.processInfo.environment["NIB_EXCHANGE_SAMPLES"] {
            try? FileManager.default.removeItem(atPath: dir + "/sample.docx")
            try FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: dir + "/sample.docx"))
            try txt.write(toFile: dir + "/sample.docx.textutil.txt", atomically: true, encoding: .utf8)
            try html.write(toFile: dir + "/sample.docx.textutil.html", atomically: true, encoding: .utf8)
        }
        #endif
    }

    #if os(macOS)
    static func textutil(_ url: URL, to format: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        let out = url.deletingLastPathComponent().appendingPathComponent("conv.\(format)")
        p.arguments = ["-convert", format, "-output", out.path, url.path]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    }
    #endif

    @Test func emptyAndOddDocumentsStillWrite() throws {
        for doc in [TextDocument(blocks: []), TextDocument.empty(),
                    TextDocument(blocks: [TextBlock(type: .table, rows: []), TextBlock(type: .columns, columns: []),
                                          TextBlock(type: .image), TextBlock(type: .toc),
                                          TextBlock(type: .paragraph, text: "ctl \u{1}\u{8} <&> \"q\""),
                                          TextBlock(type: .paragraph, text: "bad run", runs: [TextRun(start: 5, length: 99, bold: true),
                                                                                              TextRun(start: -3, length: 2, italic: true)])])] {
            let p = try Self.parts(DocxExport.docx(from: doc))
            let parser = XMLParser(data: p["word/document.xml"]!)
            #expect(parser.parse())
        }
    }

    @Test func columnsBecomeABorderlessTable() throws {
        let doc = TextDocument(blocks: [TextBlock(type: .columns, columns: [
            [TextBlock(type: .paragraph, text: "left"), TextBlock(type: .bullet, text: "item")],
            [TextBlock(type: .paragraph, text: "right")],
        ])])
        let xml = String(decoding: try Self.parts(DocxExport.docx(from: doc))["word/document.xml"]!, as: UTF8.self)
        #expect(xml.contains("<w:tblStyle w:val=\"NibColumns\"/>"))
        #expect(xml.contains("left") && xml.contains("right") && xml.contains("<w:numId w:val=\"1\"/>"))
    }
}
