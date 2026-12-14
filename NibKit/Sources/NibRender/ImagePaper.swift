import CoreGraphics
import Foundation
import ImageIO
import NibFormat
import Synchronization

/// Decoded image paper assets, keyed by file URL, least recently used dropped first.
/// Images are downsampled on decode to at most `maxPixel` on the long side, so a phone photo used as
/// a page background costs a few MB, not 50.
public final class ImageAssetCache: Sendable {
    public static let shared = ImageAssetCache()

    private struct Entry: @unchecked Sendable { let image: CGImage }

    /// A decode in progress: tile threads that miss while another thread decodes the
    /// same image wait here for its result instead of decoding their own copy.
    private final class Pending: @unchecked Sendable {
        private let condition = NSCondition()
        private var done = false
        private var image: CGImage?

        func finish(_ image: CGImage?) {
            condition.lock()
            self.image = image
            done = true
            condition.broadcast()
            condition.unlock()
        }

        func wait() -> CGImage? {
            condition.lock()
            defer { condition.unlock() }
            while !done { condition.wait() }
            return image
        }
    }

    private struct State: Sendable {
        var entries: [URL: Entry] = [:]
        var order: [URL] = []
        var pending: [URL: Pending] = [:]
    }

    private let state = Mutex(State())
    private let limit: Int
    public let maxPixel: Int
    private let decoder: @Sendable (URL, Int) -> CGImage?
    private let decodes = Atomic<Int>(0)

    public convenience init(limit: Int = 4, maxPixel: Int = 2400) {
        self.init(limit: limit, maxPixel: maxPixel, decoder: { url, maxPixel in
            LockedAssets.imageSource(at: url).flatMap { ImageAssetCache.downsample($0, maxPixel: maxPixel) }
        })
    }

    /// `decoder` turns a file into a downsampled image; tests pass one that counts or fails.
    init(limit: Int, maxPixel: Int, decoder: @escaping @Sendable (URL, Int) -> CGImage?) {
        self.limit = max(1, limit)
        self.maxPixel = maxPixel
        self.decoder = decoder
    }

    /// Decodes run so far (tests, benchmarks and logs).
    public var decodeCount: Int { decodes.load(ordering: .relaxed) }

    /// The image at `url`, decoded on first use. Nil when the file is missing or not an image.
    /// Concurrent first uses of one file share a single decode.
    public func image(at url: URL) -> CGImage? {
        enum Step { case hit(CGImage), wait(Pending), decode(Pending) }
        let key = url.standardizedFileURL
        let step = state.withLock { s -> Step in
            if let e = s.entries[key] {
                s.order.removeAll { $0 == key }
                s.order.append(key)
                return .hit(e.image)
            }
            if let p = s.pending[key] { return .wait(p) }
            let p = Pending()
            s.pending[key] = p
            return .decode(p)
        }
        switch step {
        case .hit(let image): return image
        case .wait(let pending): return pending.wait()
        case .decode(let pending):
            decodes.add(1, ordering: .relaxed)
            let image = decoder(key, maxPixel)
            state.withLock { s in
                // A trim during the decode removed this pending entry: hand the image to the waiters
                // but do not cache it. A failed decode is not cached either, so the next call retries.
                guard s.pending[key] === pending else { return }
                s.pending[key] = nil
                guard let image else { return }
                if s.entries[key] == nil { s.order.append(key) }
                s.entries[key] = Entry(image: image)
                while s.order.count > limit { s.entries[s.order.removeFirst()] = nil }
            }
            pending.finish(image)
            return image
        }
    }

    /// Drops every decoded image.
    public func removeAll() {
        state.withLock { s in
            s.entries = [:]
            s.order = []
            s.pending = [:]
        }
    }

    /// Drops every decoded image except those at `urls` (memory warning and going to the background):
    /// the pages on screen keep their paper, the rest is decoded again when shown.
    /// Kept images keep their least recently used order. Returns the bytes of the dropped decodes.
    @discardableResult
    public func removeAll(keeping urls: Set<URL>) -> Int {
        let keep = Set(urls.map(\.standardizedFileURL))
        let dropped = state.withLock { s -> [Entry] in
            let gone = s.entries.filter { !keep.contains($0.key) }.map(\.value)
            s.entries = s.entries.filter { keep.contains($0.key) }
            s.order.removeAll { !keep.contains($0) }
            s.pending = s.pending.filter { keep.contains($0.key) }
            return gone
        }
        return dropped.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
    }

    /// Decoded images, least recently used first (tests and logs).
    public var cachedURLs: [URL] { state.withLock { $0.order } }

    /// A thumbnail-sized decode of image data (no cache), for previews of a file not yet in a package.
    public static func image(data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return downsample(source, maxPixel: maxPixel)
    }

    static func downsample(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension PaperRenderer {
    /// Draws an image filling the page (aspect fill, centred, clipped) in page points, y-down.
    public static func drawImagePaper(_ image: CGImage, pageSize: Size, background: RGBA, in context: CGContext) {
        let page = CGRect(x: 0, y: 0, width: pageSize.w, height: pageSize.h)
        context.setFillColor(cgColor(background))
        context.fill(page)
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0 else { return }
        let scale = max(page.width / iw, page.height / ih)
        let drawn = CGRect(x: (page.width - iw * scale) / 2, y: (page.height - ih * scale) / 2,
                           width: iw * scale, height: ih * scale)
        context.saveGState()
        context.clip(to: page)
        // CGContext.draw expects y-up; flip around the drawn rect.
        context.translateBy(x: 0, y: drawn.minY + drawn.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .medium
        context.draw(image, in: drawn)
        context.restoreGState()
    }
}
