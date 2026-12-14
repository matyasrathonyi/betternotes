import Foundation
import CoreGraphics
import PDFKit
import NibFormat
import Testing
@testable import NibStore

/// Small PDFs made in the test: one page per entry, media box `size`, optional crop box.
func makePDF(_ pages: [(size: CGSize, crop: CGRect?)]) -> Data {
    let data = NSMutableData()
    guard let consumer = CGDataConsumer(data: data as CFMutableData),
          let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else { return Data() }
    func boxData(_ r: CGRect) -> CFData {
        var r = r
        return Data(bytes: &r, count: MemoryLayout<CGRect>.size) as CFData
    }
    for (i, p) in pages.enumerated() {
        var info: [CFString: Any] = [kCGPDFContextMediaBox: boxData(CGRect(origin: .zero, size: p.size))]
        if let crop = p.crop { info[kCGPDFContextCropBox] = boxData(crop) }
        ctx.beginPDFPage(info as CFDictionary)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 10, y: 10, width: 20 + CGFloat(i), height: 20))
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return data as Data
}

/// The same PDF with page `index` rotated by `degrees` (PDFKit sets the page's /Rotate).
func rotatePage(_ data: Data, index: Int, degrees: Int) -> Data {
    guard let doc = PDFDocument(data: data), let page = doc.page(at: index) else { return data }
    page.rotation = degrees
    return doc.dataRepresentation() ?? data
}

@Suite struct PDFImportTests {
    @Test func pageSizesFollowCropBoxAndRotation() throws {
        let pdf = rotatePage(makePDF([
            (CGSize(width: 612, height: 792), nil),
            (CGSize(width: 595, height: 842), CGRect(x: 50, y: 60, width: 300, height: 400)),
            (CGSize(width: 400, height: 200), nil),
        ]), index: 2, degrees: 90)
        let pages = try PDFInspector.pages(of: pdf)
        #expect(pages.map(\.index) == [0, 1, 2])
        #expect(pages[0].size == Size(w: 612, h: 792))
        #expect(pages[1].size == Size(w: 300, h: 400))
        #expect(pages[2].size == Size(w: 200, h: 400))
    }

    @Test func notAPDFThrows() {
        #expect(throws: StoreError.invalidPDF("x")) { _ = try PDFInspector.pages(of: Data("hello".utf8), name: "x") }
        #expect(throws: StoreError.invalidPDF("x")) { _ = try PDFInspector.pages(of: Data(), name: "x") }
    }

    @Test func createFromPDFMakesOnePagePerPDFPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pdf = makePDF([(CGSize(width: 595.28, height: 841.89), nil),
                           (CGSize(width: 842, height: 595), nil),
                           (CGSize(width: 612, height: 792), CGRect(x: 0, y: 0, width: 500, height: 700))])
        let pkg = try await NotebookPackage.create(fromPDF: pdf, in: lib.root.documents, title: "Lecture 3",
                                                   root: lib.root)
        let url = await pkg.url
        #expect(url.lastPathComponent == "Lecture 3.nibnote")
        let m = try lib.manifestOnDisk(url)
        #expect(m.title == "Lecture 3")
        #expect(m.pages.count == 3)
        let asset = NotebookPackage.assetPath(for: pdf, ext: "pdf")
        #expect(asset.hasPrefix("assets/") && asset.hasSuffix(".pdf") && asset.count == "assets/".count + 64 + 4)
        for (i, page) in m.pages.enumerated() {
            #expect(page.paper.kind == .pdf)
            #expect(page.paper.asset == asset)
            #expect(page.paper.pageIndex == i)
            #expect(page.paper.box == "crop")
            #expect(page.inked == false)
        }
        #expect(m.pages.map(\.size) == [Size(w: 595.28, h: 841.89), Size(w: 842, h: 595), Size(w: 500, h: 700)])
        #expect(m.defaults.pageSize == Size(w: 595.28, h: 841.89))
        #expect(m.defaults.paper.kind == .blank)
        #expect(try lib.read(url, asset) == pdf)
        #expect(await pkg.hasUnsavedChanges == false)
        try await pkg.close()

        // Reopens with the same pages, all blank and writable.
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages == m.pages)
        #expect(try await reopened.loadPage(m.pages[1].id) == .blank)
    }

    @Test func insertAfterPageAndDedupeAsset() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Mixed", root: lib.root)
        let url = await pkg.url
        let first = await pkg.manifest.pages[0].id
        let second = try await pkg.addPage()
        let pdf = makePDF([(CGSize(width: 300, height: 300), nil), (CGSize(width: 310, height: 300), nil)])

        let a = try await pkg.insertPDF(pdf, after: first)
        #expect(await pkg.manifest.pages.map(\.id) == [first] + a + [second])
        let b = try await pkg.insertPDF(pdf, after: first)
        #expect(await pkg.manifest.pages.map(\.id) == [first] + b + a + [second])
        let c = try await pkg.insertPDF(pdf)
        #expect(await pkg.manifest.pages.map(\.id) == [first] + b + a + [second] + c)
        try await pkg.flush()

        let assets = try FileManager.default.contentsOfDirectory(atPath: url.appending(path: "assets").path)
        #expect(assets == [String(NotebookPackage.assetPath(for: pdf, ext: "pdf").dropFirst("assets/".count))])
        let m = try lib.manifestOnDisk(url)
        #expect(m.pages.count == 8)
        #expect(m.pages[1].paper.pageIndex == 0 && m.pages[2].paper.pageIndex == 1)
        #expect(m.pages[2].size == Size(w: 310, h: 300))
        #expect(m.pages[0].paper.kind != .pdf)
    }

    @Test func importIntoClosedNotebookIsRefused() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Closed", root: lib.root)
        try await pkg.close()
        await #expect(throws: StoreError.closed) {
            _ = try await pkg.insertPDF(makePDF([(CGSize(width: 100, height: 100), nil)]))
        }
    }

    @Test func badPDFCreatesNothing() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        await #expect(throws: StoreError.invalidPDF("Broken")) {
            _ = try await NotebookPackage.create(fromPDF: Data("%PDF-1.4 nope".utf8), in: lib.root.documents,
                                                 title: "Broken", root: lib.root)
        }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path)) ?? []).isEmpty)
    }
}
