import CoreGraphics
import Foundation
import ImageIO
import NibFormat
import NibRender

/// Quick Look for Nib packages (system search part 3): what Finder's and Files' preview and thumbnail show without
/// the app. Reads only `manifest.json` and the first page's library thumbnail (`thumbs/<page id>.png`, written by the
/// app when a document closes); without one it draws the first page's paper, as the library's grid does. Never decrypts: a locked package
/// (`lock.json`) gives nothing, so the system shows its icon. Foundation, Core Graphics and ImageIO only, so the
/// extensions stay small (no NibStore).
public enum QuickLookRender {
    public enum Source: Equatable, Sendable {
        /// The library thumbnail of the first page.
        case thumbnail(URL)
        /// No thumbnail yet: the first page's paper.
        case paper(Paper, Size)
    }

    /// What to draw for `package`, as the library's grid draws its cover (`LibraryCoverCache.load`); nil when it is
    /// locked or its manifest is not readable (not downloaded, not a Nib package).
    public static func source(for package: URL) -> Source? {
        guard !PackageFiles.isLocked(package),
              let data = try? Data(contentsOf: package.appending(path: NibFormat.manifestFileName)),
              let manifest = (try? NibJSON.decoder().decode(Manifest.self, from: data))?.withCoverPage else { return nil }
        guard let first = manifest.pages.first else {
            return .paper(manifest.defaults.paper, manifest.defaults.pageSize)
        }
        let thumb = package.appending(path: Page.thumbnailPath(for: first.id))
        if FileManager.default.fileExists(atPath: thumb.path) { return .thumbnail(thumb) }
        return .paper(first.paper, first.size)
    }

    /// The image for `package`, at most `maxPixels` on its longer side; nil as `source(for:)`.
    public static func image(for package: URL, maxPixels: Int) -> CGImage? {
        guard maxPixels > 0, let source = source(for: package) else { return nil }
        switch source {
        case .thumbnail(let url):
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
        case .paper(let paper, let size):
            guard size.w > 0, size.h > 0 else { return nil }
            // A size from the manifest may be past what a number of pixels can be (`Size.pixelCount`).
            guard let width = size.w >= size.h ? maxPixels : Size.pixelCount(Double(maxPixels) * (size.w / size.h))
            else { return nil }
            return PaperRenderer.makeImage(paper, pageSize: size, pixelWidth: width, minimumLineWidth: 0.5,
                                           assetRoot: package)
        }
    }

    /// PNG bytes of `image`.
    public static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
