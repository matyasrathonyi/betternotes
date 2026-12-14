import QuickLookThumbnailing
import UIKit
import XCTest

/// Quick Look: the system's thumbnail service draws a notebook package through
/// Betternotes' thumbnail extension (QuickLook/Thumbnail), without the app running. Packages are written as files
/// in the test runner's own folder: a manifest, and for some a solid red first-page library thumbnail. The app is
/// launched once first (on an empty test library), because the test run installs it, and so registers its
/// extensions, only at its first launch. Test bodies are synchronous: a failed assertion in an async test hung XCTest
/// in Tear Down. Needs a 300 s test timeout (`NIB_TEST_TIMEOUT=300`).
@MainActor
final class QuickLookUITests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "quicklook-\(UUID().uuidString)", directoryHint: .isDirectory)
        let app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments(["-NibStorageRoot", folder.appending(path: "library").path,
                                                  "-NibCoaches", "off", "-NibOnboarding", "off"])
        app.launch()
        app.terminate()
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func writePackage(named name: String, thumbnail: Bool = true) throws -> URL {
        let page = "5E0A1C2B-0000-4000-8000-00000000B001"
        let package = folder.appending(path: "\(name).nibnote", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package.appending(path: "thumbs"), withIntermediateDirectories: true)
        let manifest = """
        { "format": "nib.notebook", "formatVersion": 3, "minReaderFormatVersion": 3,
          "id": "5E0A1C2B-0000-4000-8000-00000000A001", "title": "\(name)",
          "createdAt": "2026-12-11T00:00:00Z", "modifiedAt": "2026-12-11T00:00:00Z", "createdBy": { "app": "Nib" },
          "pages": [ { "id": "\(page)", "size": { "w": 600, "h": 800 }, "paper": { "kind": "blank" },
                       "ink": "ink/\(page).nibink", "inked": false } ] }
        """
        try Data(manifest.utf8).write(to: package.appending(path: "manifest.json"))
        guard thumbnail else { return package }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let red = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        }
        try red.write(to: package.appending(path: "thumbs/\(page).png"))
        return package
    }

    /// The best thumbnail Quick Look gives `package` (thumbnail type only, never the icon), asked again for up to
    /// 20 s while the system has not yet found the just-installed extension when `retry`.
    private func thumbnail(_ package: URL, retry: Bool = true) -> (QLThumbnailRepresentation?, String) {
        let request = QLThumbnailGenerator.Request(fileAt: package, size: CGSize(width: 120, height: 120), scale: 2,
                                                   representationTypes: .thumbnail)
        var last = "none"
        let deadline = Date().addingTimeInterval(retry ? 20 : 0)
        repeat {
            let done = expectation(description: "thumbnail")
            let box = Reply()
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, error in
                box.lock.withLock {
                    box.representation = representation
                    box.error = error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" }
                }
                done.fulfill()
            }
            wait(for: [done], timeout: 30)
            let (result, error) = box.lock.withLock { (box.representation, box.error) }
            if let result { return (result, "") }
            if let error { last = error }
            if retry { Thread.sleep(forTimeInterval: 1) }
        } while Date() < deadline
        return (nil, last)
    }

    private final class Reply: @unchecked Sendable {
        let lock = NSLock()
        var representation: QLThumbnailRepresentation?
        var error: String?
    }

    private func check(_ name: String, thumbnail hasThumbnail: Bool, expect: (r: Int, g: Int, b: Int)) throws {
        let package = try writePackage(named: name, thumbnail: hasThumbnail)
        let (result, error) = thumbnail(package)
        let representation = try XCTUnwrap(result, "\(name): no thumbnail (\(error))")
        XCTAssertEqual(representation.type, .thumbnail)
        let image = representation.cgImage
        let attachment = XCTAttachment(image: representation.uiImage)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let pixel = try XCTUnwrap(Self.middlePixel(image))
        print("QUICKLOOK-THUMBNAIL \(name) \(image.width)x\(image.height) alpha \(image.alphaInfo.rawValue) "
              + "bpc \(image.bitsPerComponent) middle \(pixel)")
        XCTAssertLessThanOrEqual(max(image.width, image.height), 240)
        XCTAssertEqual(Double(image.width) / Double(image.height), 0.75, accuracy: 0.03)
        XCTAssertLessThan(abs(pixel.r - expect.r) + abs(pixel.g - expect.g) + abs(pixel.b - expect.b), 90,
                          "\(name): middle pixel \(pixel), expected \(expect)")
    }

    /// The service returns a real thumbnail (not the type's icon) in the page's shape: the page's library thumbnail
    /// (red) when there is one, else its paper (white).
    func testThumbnailComesFromTheExtension() throws {
        try check("With Thumbnail", thumbnail: true, expect: (255, 0, 0))
        try check("Paper Only", thumbnail: false, expect: (255, 255, 255))
    }

    /// A locked package gets no thumbnail from the extension (the system falls back to the icon). Its unlocked twin
    /// does, so nil here is the lock, not a missing extension.
    func testLockedPackageGetsNoThumbnail() throws {
        let twin = try writePackage(named: "Unlocked Twin")
        XCTAssertNotNil(thumbnail(twin).0, "the extension gave no thumbnail at all")
        let package = try writePackage(named: "Locked")
        try Data("{}".utf8).write(to: package.appending(path: "lock.json"))
        XCTAssertNil(thumbnail(package, retry: false).0, "a locked package got a thumbnail")
    }

    private static func middlePixel(_ image: CGImage) -> (r: Int, g: Int, b: Int, a: Int)? {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), Int(bytes[3]))
    }
}
