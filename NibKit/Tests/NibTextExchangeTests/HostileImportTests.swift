import Darwin
import CoreGraphics
import Foundation
import ImageIO
import NibFormat
@testable import NibTextExchange
import Testing

/// Malicious and broken files handed to the Markdown and Word importers. Every input is generated here; nothing is downloaded.
@Suite struct HostileImportTests {
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    static func png() -> Data {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    static func tempFolder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "hostile-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // MARK: Markdown

    /// An image with an empty address and no alt text (`![]()`, a common template placeholder).
    @Test(arguments: ["![]()", "![](<>)", "text ![]() text", "- ![]()", "| a |\n|---|\n| ![]() |"])
    func markdownEmptyImageDoesNotCrash(_ source: String) {
        let doc = MarkdownImport.document(from: source, fallbackTitle: "t")
        #expect(doc.blocks.first?.type == .title)
    }

    /// A tiny Markdown table whose header is wide and whose body is long: every row is padded to the header's width.
    @Test func markdownTablePaddingIsBounded() {
        let n = 1500
        var md = "|" + String(repeating: " a |", count: n) + "\n|" + String(repeating: "---|", count: n) + "\n"
        md += String(repeating: "x\n", count: n)
        let clock = ContinuousClock()
        let start = clock.now
        let doc = MarkdownImport.document(from: md, fallbackTitle: "t")
        let cells = doc.blocks.filter { $0.type == .table }.reduce(0) { $0 + ($1.rows ?? []).reduce(0) { $0 + $1.count } }
        print("markdown table: input \(md.utf8.count) bytes -> \(cells) cells in \(clock.now - start)")
        #expect(cells <= TextImportLimits.maxTableCells)
    }

    // MARK: Word

    /// One wide row, then many one-cell rows: the same padding, in a .docx.
    @Test func wordTablePaddingIsBounded() throws {
        let n = 1500
        let wide = "<w:tr>" + String(repeating: "<w:tc><w:p/></w:tc>", count: n) + "</w:tr>"
        let narrow = String(repeating: "<w:tr><w:tc><w:p/></w:tc></w:tr>", count: n)
        let data = DocxImportTests.docx(body: "<w:tbl>\(wide)\(narrow)</w:tbl>")
        let clock = ContinuousClock()
        let start = clock.now
        let doc = try DocxImportTests.read(data)
        let cells = doc.blocks.filter { $0.type == .table }.reduce(0) { $0 + ($1.rows ?? []).reduce(0) { $0 + $1.count } }
        print("word table: input \(data.count) bytes -> \(cells) cells in \(clock.now - start)")
        #expect(cells <= TextImportLimits.maxTableCells)
    }

    /// Millions of empty elements compress to almost nothing; each becomes a tree node in memory (on the old code a
    /// 10 KB .docx of a million `<w:p/>` held 210 MB; the 64 MB part cap allowed about ten million).
    @Test func wordWideXMLIsRefused() throws {
        let tiny = XNode.parse(Data("<a><b/><b/><b/></a>".utf8), maxElements: 3)
        #expect(tiny.root == nil)
        let data = DocxImportTests.docx(body: String(repeating: "<w:p/>", count: TextImportLimits.maxXMLElements + 1))
        #expect(data.count < 200_000)
        #expect(throws: DocxImport.Failure.tooLarge) { try DocxImportTests.read(data) }
    }

    /// External entities and relationships that point outside the package or to the network are never read.
    @Test func wordNeverReadsOutsideThePackage() throws {
        let folder = try Self.tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let secret = folder.appending(path: "secret.txt")
        try Data("SECRET-MARKER".utf8).write(to: secret)
        let png = Self.png()
        try png.write(to: folder.appending(path: "outside.png"))
        // XXE: an external entity naming a file.
        var zip = ZipWriter()
        zip.add("word/document.xml", "<?xml version=\"1.0\"?><!DOCTYPE w:document [<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]>"
                + "<w:document \(DocxImportTests.ns)><w:body><w:p><w:r><w:t>a&x;b</w:t></w:r></w:p></w:body></w:document>")
        let xxe = try? DocxImportTests.read(zip.finish())
        #expect(!(xxe?.plainText.contains("SECRET-MARKER") ?? false))
        // Image relationships that climb out, are absolute, or are external.
        func drawing(_ rid: String) -> String {
            "<w:p><w:r><w:drawing><wp:inline><a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed=\"\(rid)\"/>"
                + "</pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>"
        }
        let image = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
        let store = DocxImportTests.Store()
        let docx = DocxImportTests.docx(body: drawing("rA") + drawing("rB") + drawing("rC"), rels: [
            ("rA", image, String(repeating: "../", count: 40) + folder.path.dropFirst() + "/outside.png", false),
            ("rB", image, folder.appending(path: "outside.png").path, false),
            ("rC", image, folder.appending(path: "outside.png").absoluteString, true),
        ])
        _ = try DocxImportTests.read(docx, store: store)
        #expect(store.images.isEmpty)
    }

    /// A long chain of replies in commentsExtended (following each reply to its thread's first comment), and many
    /// threads each anchored in its own paragraph (each thread's quote).
    @Test(arguments: [false, true]) func wordCommentsAreNotQuadratic(anchored: Bool) throws {
        let n = 20_000
        var comments = "<?xml version=\"1.0\"?><w:comments \(DocxImportTests.ns) xmlns:w14=\"http://schemas.microsoft.com/office/word/2010/wordml\">"
        var ext = "<?xml version=\"1.0\"?><w15:commentsEx xmlns:w15=\"http://schemas.microsoft.com/office/word/2012/wordml\">"
        for i in 0..<n {
            comments += "<w:comment w:id=\"\(i)\"><w:p w14:paraId=\"P\(i)\"><w:r><w:t>c</w:t></w:r></w:p></w:comment>"
            ext += "<w15:commentEx w15:paraId=\"P\(i)\"" + (i > 0 && !anchored ? " w15:paraIdParent=\"P\(i - 1)\"" : "") + "/>"
        }
        let body = anchored
            ? (0..<n).map { "<w:p><w:commentRangeStart w:id=\"\($0)\"/><w:r><w:t>x\($0)</w:t></w:r><w:commentRangeEnd w:id=\"\($0)\"/></w:p>" }.joined()
            : "<w:p><w:r><w:t>x</w:t></w:r></w:p>"
        comments += "</w:comments>"
        ext += "</w15:commentsEx>"
        var zip = ZipWriter()
        zip.add("[Content_Types].xml", "<Types/>")
        zip.add("word/document.xml", "<w:document \(DocxImportTests.ns)><w:body>\(body)</w:body></w:document>")
        zip.add("word/_rels/document.xml.rels", "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + "<Relationship Id=\"c1\" Type=\"\(WordReview.commentsType)\" Target=\"comments.xml\"/>"
                + "<Relationship Id=\"c2\" Type=\"\(WordReview.commentsExtendedType)\" Target=\"commentsExtended.xml\"/></Relationships>")
        zip.add("word/comments.xml", comments)
        zip.add("word/commentsExtended.xml", ext)
        let clock = ContinuousClock()
        let start = clock.now
        let doc = try DocxImportTests.read(zip.finish())
        let took = clock.now - start
        print("comments (anchored \(anchored)) \(n): \(doc.comments.count) threads in \(took)")
        #expect(!doc.comments.isEmpty)
        #expect(took < .seconds(10))
    }

    // MARK: Markdown files on disk

    /// A Markdown file's images: only real image files in its folder or below; nothing that climbs out, nothing absolute,
    /// no web address, no symbolic link that leads outside.
    @Test func markdownImagesStayInTheirFolder() throws {
        let outer = try Self.tempFolder()
        defer { try? FileManager.default.removeItem(at: outer) }
        let folder = outer.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "img"), withIntermediateDirectories: true)
        let png = Self.png()
        try png.write(to: outer.appending(path: "outside.png"))
        try png.write(to: folder.appending(path: "img/inside.png"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.png"), withDestinationURL: outer.appending(path: "outside.png"))
        let md = """
        ![in](img/inside.png)
        ![up](../outside.png)
        ![enc](%2e%2e/outside.png)
        ![abs](\(outer.appending(path: "outside.png").path))
        ![file](\(outer.appending(path: "outside.png").absoluteString))
        ![link](link.png)
        """
        let file = folder.appending(path: "n.md")
        try Data(md.utf8).write(to: file)
        var stored: [Data] = []
        let doc = try MarkdownImport.document(at: file, fallbackTitle: "n") { data, _ in
            stored.append(data)
            return .init(asset: "assets/\(stored.count).png", pixelSize: nil)
        }
        #expect(stored.count == 1)
        #expect(doc.blocks.filter { $0.type == .image }.count == 1)
    }

    /// A Markdown file above the limit is refused before it is read into memory.
    @Test func markdownTooLargeIsRefused() throws {
        let folder = try Self.tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "big.md")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let h = try FileHandle(forWritingTo: file)
        try h.truncate(atOffset: UInt64(TextImportLimits.maxMarkdownBytes) + 1)
        try h.close()
        #expect(throws: MarkdownImport.Failure.tooLarge) { try MarkdownImport.document(at: file, fallbackTitle: "big") { _, _ in nil } }
        // Empty and invalid UTF-8 files read.
        let empty = folder.appending(path: "empty.md")
        try Data().write(to: empty)
        #expect(try MarkdownImport.document(at: empty, fallbackTitle: "e") { _, _ in nil }.blocks.first?.text == "e")
        let junk = folder.appending(path: "junk.md")
        try Data([0xFF, 0xFE, 0xC3, 0x28, 0x41, 0x0A]).write(to: junk)
        _ = try MarkdownImport.document(at: junk, fallbackTitle: "j") { _, _ in nil }
    }

    /// Memory and time for a big but ordinary Markdown file (sets `maxMarkdownBytes`).
    @Test func markdownCostPerMegabyte() {
        var md = ""
        var i = 0
        while md.utf8.count < 4 << 20 {
            md += "## Section \(i)\n\nSome *emphasis* and **bold** text with a [link](https://example.com/\(i)) and `code`.\n\n- item one\n- item two\n\n"
            i += 1
        }
        let before = Self.footprint()
        let clock = ContinuousClock()
        let start = clock.now
        let doc = MarkdownImport.document(from: md, fallbackTitle: "t")
        let after = Self.footprint()
        print("markdown 4 MB: \(doc.blocks.count) blocks, footprint +\((after &- before) >> 20) MB in \(clock.now - start)")
    }
}
