import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import NibFormat
import Testing
@testable import NibStore

/// An image file made in the test, with EXIF and GPS metadata attached.
func makeImage(width: Int, height: Int, type: UTType = .jpeg, alpha: Bool = false, orientation: Int = 1) -> Data {
    let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: alpha ? 0.5 : 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(CGColor(red: 1, green: 0.3, blue: 0.1, alpha: 1))
    ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 8))
    let image = ctx.makeImage()!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil)!
    let props: [CFString: Any] = [
        kCGImagePropertyOrientation: orientation,
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 47.5, kCGImagePropertyGPSLongitude: 19.0],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret place"],
    ]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@Suite struct ImageImportTests {
    @Test func photoIsDownscaledAndPlacedOnAPageOfItsShape() throws {
        let prepared = try ImageImport.prepare(makeImage(width: 4032, height: 3024))
        #expect(max(prepared.pixelWidth, prepared.pixelHeight) == ImageImport.maxPixelSize)
        #expect(prepared.pageSize == CGSize(width: 792, height: 594))
    }

    @Test func orientationIsApplied() throws {
        // EXIF orientation 6: stored landscape, shown portrait.
        let prepared = try ImageImport.prepare(makeImage(width: 400, height: 300, orientation: 6))
        #expect(prepared.pixelWidth == 300)
        #expect(prepared.pixelHeight == 400)
        #expect(prepared.pageSize.height > prepared.pageSize.width)
    }

    @Test func metadataIsDropped() throws {
        let prepared = try ImageImport.prepare(makeImage(width: 800, height: 600))
        let source = try #require(CGImageSourceCreateWithData(prepared.jpeg as CFData, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
    }

    @Test func transparentPNGIsAccepted() throws {
        let prepared = try ImageImport.prepare(makeImage(width: 300, height: 500, type: .png, alpha: true))
        #expect(prepared.pageSize == CGSize(width: 475, height: 792))
    }

    @Test func notAnImageThrows() {
        #expect(throws: ImageImport.Failure.unreadable("notes.txt")) {
            try ImageImport.prepare(Data("hello".utf8), name: "notes.txt")
        }
    }

    @Test func severalImagesMakeOnePDFPageEach() throws {
        let pdf = try ImageImport.pdf(fromImageData: [
            (makeImage(width: 1200, height: 1600), "a.jpg"),
            (makeImage(width: 1600, height: 900), "b.jpg"),
            (makeImage(width: 300, height: 300, type: .png), "c.png"),
        ])
        let pages = try PDFInspector.pages(of: pdf)
        #expect(pages.map(\.size) == [Size(w: 594, h: 792), Size(w: 792, h: 446), Size(w: 792, h: 792)])
        // JPEG streams stay compressed: three images well under a megabyte.
        #expect(pdf.count < 1_000_000)
    }

    @Test func imagesBecomeANotebook() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pdf = try ImageImport.pdf(fromImageData: [(makeImage(width: 900, height: 1200), "scan.jpg")])
        let package = try await NotebookPackage.create(fromPDF: pdf, in: lib.root.documents, title: "scan", root: lib.root)
        let pages = await package.manifest.pages
        #expect(pages.count == 1)
        #expect(pages[0].size == Size(w: 594, h: 792))
        try await package.close()
    }

    /// Scan Document (iPhone capture): the document camera's sheets, as the app encodes them (JPEG
    /// files `Scan 1`, `Scan 2`, ...), become one notebook with a page per sheet, in order, each page's background
    /// that sheet of the imported PDF. Letter, A4 and a landscape receipt-like sheet keep their shapes.
    @Test func scannedSheetsBecomeANotebookWithAPagePerSheet() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let sheets = [(1275, 1650), (1240, 1754), (1600, 700)].enumerated().map { k, wh in
            (data: makeImage(width: wh.0, height: wh.1), name: "Scan \(k + 1)")
        }
        let pdf = try ImageImport.pdf(fromImageData: sheets)
        let package = try await NotebookPackage.create(fromPDF: pdf, in: lib.root.documents, title: "Scanned Document",
                                                       root: lib.root)
        let pages = await package.manifest.pages
        #expect(pages.count == 3)
        #expect(pages.map(\.size) == [Size(w: 612, h: 792), Size(w: 560, h: 792), Size(w: 792, h: 347)])
        #expect(pages.map(\.paper.kind) == [.pdf, .pdf, .pdf])
        #expect(pages.map(\.paper.pageIndex) == [0, 1, 2])
        #expect(Set(pages.compactMap(\.paper.asset)).count == 1, "the sheets share one imported PDF")
        try await package.close()
    }
}

@Suite struct PackageImportTests {
    @Test func importKeepsTheIdWhenTheLibraryDoesNotHaveIt() async throws {
        let lib = try TempLibrary()
        let outside = try TempLibrary()
        defer { lib.cleanup(); outside.cleanup() }
        let package = try await NotebookPackage.create(in: outside.root.documents, title: "Shared Notes", root: outside.root)
        let source = await package.url
        let id = await package.manifest.id
        try await package.close()

        let dest = lib.root.documents.appending(path: "Shared Notes.nibnote", directoryHint: .isDirectory)
        let title = try await NotebookCopy.importPackage(source, to: dest, existingIDs: [], root: lib.root)
        #expect(title == "Shared Notes")
        #expect(try lib.manifestOnDisk(dest).id == id)
        // The source is untouched and staging is gone.
        #expect(FileManager.default.fileExists(atPath: source.path))
        let staging = lib.root.support.appending(path: "Staging")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).isEmpty)
    }

    @Test func importGetsANewIdWhenTheIdIsTaken() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let package = try await NotebookPackage.create(in: lib.root.documents, title: "Biology", root: lib.root)
        let source = await package.url
        let id = await package.manifest.id
        try await package.close()

        let dest = lib.root.documents.appending(path: "Biology 2.nibnote", directoryHint: .isDirectory)
        try await NotebookCopy.importPackage(source, to: dest, existingIDs: [id], root: lib.root)
        let copied = try lib.manifestOnDisk(dest)
        #expect(copied.id != id)
        #expect(copied.title == "Biology")
    }

    @Test func damagedPackageLeavesNothingBehind() async throws {
        let lib = try TempLibrary()
        let outside = try TempLibrary()
        defer { lib.cleanup(); outside.cleanup() }
        let bad = outside.root.documents.appending(path: "Broken.nibnote", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: bad.appending(path: NibFormat.manifestFileName))

        let dest = lib.root.documents.appending(path: "Broken.nibnote", directoryHint: .isDirectory)
        await #expect(throws: (any Error).self) {
            try await NotebookCopy.importPackage(bad, to: dest, existingIDs: [], root: lib.root)
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }

    @Test func trashRecordIsDropped() async throws {
        let lib = try TempLibrary()
        let outside = try TempLibrary()
        defer { lib.cleanup(); outside.cleanup() }
        let package = try await NotebookPackage.create(in: outside.root.documents, title: "Old", root: outside.root)
        let source = await package.url
        try await package.close()
        try outside.foreignWrite(Data("{}".utf8), source, TrashRecord.fileName)

        let dest = lib.root.documents.appending(path: "Old.nibnote", directoryHint: .isDirectory)
        try await NotebookCopy.importPackage(source, to: dest, existingIDs: [], root: lib.root)
        #expect(!lib.exists(dest, TrashRecord.fileName))
    }
}
