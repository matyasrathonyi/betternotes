import CoreGraphics
import Foundation
import ImageIO
import NibFormat
@testable import NibQuickLook
import Testing

/// Quick Look (system search part 3): Finder's and Files' thumbnail and preview of a package, drawn from its
/// manifest and the first page's library thumbnail only; a locked package gives nothing.
@Suite struct QuickLookRenderTests {
    static let pageID = "5E0A1C2B-0000-4000-8000-00000000B001"

    /// A package in a new folder with one page of `w` x `h` points.
    static func package(w: Double = 612, h: Double = 792) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ql-\(UUID().uuidString)", directoryHint: .isDirectory)
        let package = folder.appending(path: "Test.\(NibFormat.packageExtension)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let manifest = """
        { "format": "nib.notebook", "formatVersion": 3, "minReaderFormatVersion": 3,
          "id": "5E0A1C2B-0000-4000-8000-00000000A001", "title": "Test",
          "createdAt": "2026-12-10T10:00:00Z", "modifiedAt": "2026-12-10T10:00:00Z", "createdBy": { "app": "Nib" },
          "pages": [ { "id": "\(pageID)", "size": { "w": \(w), "h": \(h) }, "paper": { "kind": "blank" },
                       "ink": "ink/\(pageID).nibink", "inked": false } ] }
        """
        try Data(manifest.utf8).write(to: package.appending(path: NibFormat.manifestFileName))
        return package
    }

    /// Writes a solid red `w` x `h` PNG as the first page's library thumbnail.
    static func writeThumbnail(in package: URL, w: Int, h: Int) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let image = try #require(context.makeImage())
        let file = package.appending(path: Page.thumbnailPath(for: PageID(pageID)))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(QuickLookRender.png(image)).write(to: file)
    }

    static func cleanUp(_ package: URL) {
        try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
    }

    @Test func noThumbnailDrawsThePaperInThePageShape() throws {
        let package = try Self.package()
        defer { Self.cleanUp(package) }
        guard case .paper(let paper, let size)? = QuickLookRender.source(for: package) else {
            Issue.record("expected the paper, got \(String(describing: QuickLookRender.source(for: package)))")
            return
        }
        #expect(paper.kind == .blank)
        #expect(size == Size(w: 612, h: 792))
        let image = try #require(QuickLookRender.image(for: package, maxPixels: 400))
        #expect(image.height == 400)
        #expect(abs(Double(image.width) - 400 * 612 / 792) <= 1)
    }

    @Test func landscapePaperIsWidestSide() throws {
        let package = try Self.package(w: 1024, h: 768)
        defer { Self.cleanUp(package) }
        let image = try #require(QuickLookRender.image(for: package, maxPixels: 512))
        #expect(image.width == 512)
        #expect(image.height == 384)
    }

    @Test func libraryThumbnailIsUsedAndScaledDown() throws {
        let package = try Self.package()
        defer { Self.cleanUp(package) }
        try Self.writeThumbnail(in: package, w: 300, h: 400)
        #expect(QuickLookRender.source(for: package)
            == .thumbnail(package.appending(path: Page.thumbnailPath(for: PageID(Self.pageID)))))
        let image = try #require(QuickLookRender.image(for: package, maxPixels: 200))
        #expect(max(image.width, image.height) == 200)
        #expect(image.width == 150)
    }

    @Test func lockedPackageGivesNothing() throws {
        let package = try Self.package()
        defer { Self.cleanUp(package) }
        try Self.writeThumbnail(in: package, w: 30, h: 40)
        try Data("{}".utf8).write(to: package.appending(path: LockInfo.fileName))
        #expect(QuickLookRender.source(for: package) == nil)
        #expect(QuickLookRender.image(for: package, maxPixels: 200) == nil)
    }

    @Test func unreadableManifestGivesNothing() throws {
        let package = try Self.package()
        defer { Self.cleanUp(package) }
        try Data("not json".utf8).write(to: package.appending(path: NibFormat.manifestFileName))
        #expect(QuickLookRender.source(for: package) == nil)
        try FileManager.default.removeItem(at: package.appending(path: NibFormat.manifestFileName))
        #expect(QuickLookRender.source(for: package) == nil)
        #expect(QuickLookRender.image(for: package, maxPixels: 0) == nil)
    }

    @Test func pngRoundTrips() throws {
        let package = try Self.package()
        defer { Self.cleanUp(package) }
        let image = try #require(QuickLookRender.image(for: package, maxPixels: 64))
        let data = try #require(QuickLookRender.png(image))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == image.width && decoded.height == image.height)
    }
}
