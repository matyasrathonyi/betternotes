import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import NibFormat
import Testing

/// A temp folder holding notebook packages written directly as files (the way another device or
/// an older build would leave them), plus a separate search cache folder.
struct SearchFixture {
    let base: URL
    var library: URL { base.appending(path: "Documents", directoryHint: .isDirectory) }
    var cache: URL { base.appending(path: "Support/Nib/SearchIndex", directoryHint: .isDirectory) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "nib-search-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: base) }

    /// A page for `makeNotebook`: paper and the text boxes on it.
    struct PageSpec {
        var id = PageID()
        var paper: Paper = .template(.lined)
        var size: Size = .letter
        var textBoxes: [String] = []
    }

    /// Writes `<title>.nibnote` with a manifest, objects files for pages with text boxes, and the
    /// given PDF as an asset. Returns the package URL and the manifest.
    @discardableResult
    func makeNotebook(title: String, id: String = UUID().uuidString, pages: [PageSpec],
                      outline: [OutlineEntry] = [], pdf: Data? = nil) throws -> (url: URL, manifest: Manifest) {
        let url = library.appending(path: "\(title).nibnote", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: url.appending(path: "ink"), withIntermediateDirectories: true)
        var assetPath: String?
        if let pdf {
            let path = "assets/\(SHA256.hash(data: pdf).map { String(format: "%02x", $0) }.joined()).pdf"
            try fm.createDirectory(at: url.appending(path: "assets"), withIntermediateDirectories: true)
            try pdf.write(to: url.appending(path: path))
            assetPath = path
        }
        var manifestPages: [Page] = []
        for spec in pages {
            var paper = spec.paper
            if paper.kind == .pdf, let assetPath { paper.asset = assetPath }
            var page = Page(id: spec.id, size: spec.size, paper: paper)
            if !spec.textBoxes.isEmpty {
                try writeObjects(spec.textBoxes, page: spec.id, in: url)
                page.objects = Page.objectsPath(for: spec.id)
            }
            manifestPages.append(page)
        }
        let manifest = Manifest(id: id, title: title, pages: manifestPages, outline: outline)
        try NibJSON.encode(manifest).write(to: url.appending(path: NibFormat.manifestFileName), options: .atomic)
        return (url, manifest)
    }

    /// Writes `objects/<page>.json` with one text box per string, as the text box editor will.
    func writeObjects(_ texts: [String], page: PageID, in package: URL) throws {
        var items: [PageItem] = [.ink(InkItem(id: "ink-default", z: "a0", src: Page.inkPath(for: page)))]
        var z = "a0"
        for text in texts {
            z = try FractionalIndex.keyBetween(z, nil)
            items.append(.text(TextObject(header: ObjectHeader(z: z, frame: Rect(x: 72, y: 72, w: 300, h: 60)), text: text)))
        }
        let objects = PageObjects(pageId: page, layers: [Layer(id: PageObjects.defaultLayerID, items: items)])
        let file = package.appending(path: Page.objectsPath(for: page))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try NibJSON.encode(objects).write(to: file, options: .atomic)
    }

    /// A PDF with one page per string, each drawn as real text with Core Text (so it has a text layer).
    static func makePDF(_ pages: [String]) throws -> Data {
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for text in pages {
            ctx.beginPDFPage(nil)
            var y: CGFloat = 740
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let attributed = NSAttributedString(string: String(line),
                                                    attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                let ctLine = CTLineCreateWithAttributedString(attributed)
                ctx.textPosition = CGPoint(x: 72, y: y)
                CTLineDraw(ctLine, ctx)
                y -= 20
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
