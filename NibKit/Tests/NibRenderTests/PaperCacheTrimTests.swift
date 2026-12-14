import CoreGraphics
import Foundation
import ImageIO
import NibFormat
@testable import NibRender
import Synchronization
import Testing

/// The paper caches keep the on-screen assets through a trim, drop the rest,
/// and concurrent first uses of one image share a single decode.
struct PaperCacheTrimTests {
    /// A temp folder laid out like a package, with small PDFs and PNGs in `assets/`.
    final class Folder {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "nib-paper-trim-\(UUID().uuidString)", directoryHint: .isDirectory)
        init() throws {
            try FileManager.default.createDirectory(at: root.appending(path: "assets"), withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func url(_ name: String) -> URL { root.appending(path: "assets/\(name)") }

        func pdf(_ name: String) throws -> URL {
            let data = NSMutableData()
            var media = CGRect(x: 0, y: 0, width: 200, height: 300)
            let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
            let ctx = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.4, alpha: 1))
            ctx.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
            ctx.endPDFPage()
            ctx.closePDF()
            try (data as Data).write(to: url(name))
            return url(name)
        }

        func png(_ name: String, width: Int, height: Int) throws -> URL {
            let image = PaperCacheTrimTests.bitmap(width: width, height: height)
            let dest = try #require(CGImageDestinationCreateWithURL(url(name) as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, image, nil)
            #expect(CGImageDestinationFinalize(dest))
            return url(name)
        }
    }

    static func bitmap(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.5, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    // MARK: PDFAssetCache

    @Test func pdfTrimKeepsNamedDocumentsAndLRUOrder() throws {
        let f = try Folder()
        let a = try f.pdf("a.pdf"), b = try f.pdf("b.pdf"), c = try f.pdf("c.pdf"), d = try f.pdf("d.pdf")
        let cache = PDFAssetCache(limit: 3)
        let docA = try #require(cache.document(at: a))
        _ = try #require(cache.document(at: b))
        let docC = try #require(cache.document(at: c))
        _ = cache.document(at: a) // a is now the most recent
        #expect(cache.openURLs == [b, c, a].map(\.standardizedFileURL))

        // The kept set may name a file through a non-standard path; the cache standardizes it.
        let aOddPath = f.root.appending(path: "assets/./a.pdf")
        #expect(cache.removeAll(keeping: [aOddPath, c]) == 1)
        #expect(cache.openURLs == [c, a].map(\.standardizedFileURL))
        // Kept documents are the same objects (no reopen, Core Graphics' decoded images survive).
        #expect(cache.document(at: a) === docA)
        #expect(cache.document(at: c) === docC)
        #expect(cache.openURLs == [a, c].map(\.standardizedFileURL))

        // Least recently used order still decides eviction after the trim.
        _ = try #require(cache.document(at: b))
        _ = try #require(cache.document(at: d))
        #expect(cache.openURLs == [c, b, d].map(\.standardizedFileURL))

        #expect(cache.removeAll(keeping: []) == 3)
        #expect(cache.openURLs.isEmpty)
    }

    // MARK: ImageAssetCache

    @Test func imageTrimDropsOffScreenAndKeepsOnScreen() throws {
        let f = try Folder()
        let a = try f.png("a.png", width: 300, height: 200)
        let b = try f.png("b.png", width: 120, height: 80)
        let c = try f.png("c.png", width: 64, height: 64)
        let cache = ImageAssetCache(limit: 4, maxPixel: 2400)
        let imA = try #require(cache.image(at: a))
        let imB = try #require(cache.image(at: b))
        let imC = try #require(cache.image(at: c))
        #expect(cache.decodeCount == 3)

        let released = cache.removeAll(keeping: [b])
        #expect(released == imA.bytesPerRow * imA.height + imC.bytesPerRow * imC.height)
        #expect(released > 0)
        #expect(cache.cachedURLs == [b.standardizedFileURL])
        // The kept image is served without a new decode; a dropped one is decoded again.
        #expect(cache.image(at: b) === imB)
        #expect(cache.decodeCount == 3)
        _ = try #require(cache.image(at: a))
        #expect(cache.decodeCount == 4)
        #expect(cache.cachedURLs == [b, a].map(\.standardizedFileURL))
    }

    @Test func concurrentRequestsShareOneDecode() throws {
        let decodes = Atomic<Int>(0)
        let cache = ImageAssetCache(limit: 4, maxPixel: 2400) { _, _ in
            decodes.add(1, ordering: .relaxed)
            Thread.sleep(forTimeInterval: 0.2) // long enough that the other threads arrive while it runs
            return PaperCacheTrimTests.bitmap(width: 40, height: 30)
        }
        let url = URL(fileURLWithPath: "/nonexistent/assets/photo.jpg")
        let n = 8
        let results = Mutex([CGImage?](repeating: nil, count: n))
        DispatchQueue.concurrentPerform(iterations: n) { i in
            let image = cache.image(at: url)
            results.withLock { $0[i] = image }
        }
        let images = results.withLock { $0 }
        #expect(decodes.load(ordering: .relaxed) == 1)
        #expect(cache.decodeCount == 1)
        let first = try #require(images[0])
        #expect(images.allSatisfy { $0 === first })
        #expect(cache.image(at: url) === first)
        #expect(cache.decodeCount == 1)
    }

    @Test func failedDecodeDoesNotPoisonTheInFlightEntry() throws {
        let calls = Atomic<Int>(0)
        let cache = ImageAssetCache(limit: 4, maxPixel: 2400) { _, _ in
            let call = calls.add(1, ordering: .relaxed).newValue
            Thread.sleep(forTimeInterval: 0.1)
            return call == 1 ? nil : PaperCacheTrimTests.bitmap(width: 10, height: 10)
        }
        let url = URL(fileURLWithPath: "/nonexistent/assets/broken.jpg")
        let failures = Atomic<Int>(0)
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            if cache.image(at: url) == nil { failures.add(1, ordering: .relaxed) }
        }
        // The first decode failed. Threads that waited on it got nil too; threads that arrived after
        // the failure started a fresh decode, which succeeded. Nothing waits forever.
        #expect(calls.load(ordering: .relaxed) >= 1)
        #expect(failures.load(ordering: .relaxed) >= 1)
        // The failure was not cached: the next call decodes again (or finds the retry's result).
        let image = try #require(cache.image(at: url))
        #expect(cache.image(at: url) === image)
        #expect(cache.cachedURLs == [url.standardizedFileURL])
    }

    @Test func failedDecodeAloneIsRetriedOnTheNextCall() throws {
        let calls = Atomic<Int>(0)
        let cache = ImageAssetCache(limit: 4, maxPixel: 2400) { _, _ in
            calls.add(1, ordering: .relaxed).newValue == 1 ? nil : PaperCacheTrimTests.bitmap(width: 10, height: 10)
        }
        let url = URL(fileURLWithPath: "/nonexistent/assets/once.jpg")
        #expect(cache.image(at: url) == nil)
        #expect(cache.cachedURLs.isEmpty)
        #expect(cache.image(at: url) != nil)
        #expect(cache.decodeCount == 2)
    }

    @Test func trimDuringDecodeHandsTheImageOverButDoesNotCacheIt() throws {
        let started = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
        let cache = ImageAssetCache(limit: 4, maxPixel: 2400) { _, _ in
            started.signal()
            proceed.wait()
            return PaperCacheTrimTests.bitmap(width: 10, height: 10)
        }
        let url = URL(fileURLWithPath: "/nonexistent/assets/offscreen.jpg")
        let result = Mutex<CGImage?>(nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let image = cache.image(at: url)
            result.withLock { $0 = image }
            done.signal()
        }
        started.wait()
        cache.removeAll(keeping: [])
        proceed.signal()
        done.wait()
        #expect(result.withLock { $0 } != nil)
        #expect(cache.cachedURLs.isEmpty)
    }

    /// No pixel of paper changes: image paper drawn from the cache, after a trim and a fresh decode,
    /// and from a direct downsample (the old path's decode) are byte-identical.
    @Test func imagePaperPixelsUnchangedByTrimAndSharedDecode() throws {
        let f = try Folder()
        let url = try f.png("p.png", width: 900, height: 600)
        let cache = ImageAssetCache(limit: 4, maxPixel: 2400)
        func render(_ image: CGImage) -> Data {
            let ctx = CGContext(data: nil, width: 300, height: 400, bitsPerComponent: 8, bytesPerRow: 1200,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            PaperRenderer.drawImagePaper(image, pageSize: Size(w: 300, h: 400), background: .white, in: ctx)
            return Data(bytes: ctx.data!, count: 1200 * 400)
        }
        let first = render(try #require(cache.image(at: url)))
        cache.removeAll(keeping: [])
        let again = render(try #require(cache.image(at: url)))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let direct = render(try #require(ImageAssetCache.downsample(source, maxPixel: 2400)))
        #expect(first == again)
        #expect(first == direct)
    }

    // MARK: Which assets a paper draws from

    @Test func cachedAssetURLsPerPaperKind() {
        let root = URL(fileURLWithPath: "/pkg")
        #expect(PaperRenderer.cachedAssetURLs(for: .pdf(asset: "assets/x.pdf", pageIndex: 2), assetRoot: root)
                == [root.appending(path: "assets/x.pdf")])
        #expect(PaperRenderer.cachedAssetURLs(for: .image(asset: "assets/p.jpg"), assetRoot: root)
                == [root.appending(path: "assets/p.jpg")])
        #expect(PaperRenderer.cachedAssetURLs(for: Paper(kind: .template, template: .lined), assetRoot: root).isEmpty)
        let cover = Paper.cover(.image(asset: "assets/c.png"))
        #expect(PaperRenderer.cachedAssetURLs(for: cover, assetRoot: root) == [root.appending(path: "assets/c.png")])
    }
}
