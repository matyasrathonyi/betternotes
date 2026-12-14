import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Images (Files import, Photos, the share sheet) to a notebook: each image becomes one page of a
/// small PDF that goes through the PDF import, so the page background is a copied, content-addressed
/// asset that renders lazily like any imported PDF (FORMAT.md, PDF paper).
///
/// Each image is decoded once, downscaled to at most `maxPixelSize` on its long side with its
/// orientation applied, re-encoded as JPEG and placed on a page whose long side is `pageLongSide`
/// points. Nothing of the original file but its pixels is kept: EXIF, GPS and other metadata are
/// dropped. The source data is never modified.
public enum ImageImport {
    public enum Failure: Error, Equatable, Sendable {
        /// Not an image ImageIO can decode (the file name).
        case unreadable(String)
        case nothingToImport
    }

    /// Long side of the stored image in pixels: sharp on a 12.9 inch iPad at full-page zoom, small
    /// enough that a phone photo becomes a few hundred kilobytes.
    public static let maxPixelSize = 2400
    /// Long side of the page in points (US Letter's long side), so a photo page reads like paper.
    public static let pageLongSide: Double = 792
    public static let jpegQuality: Double = 0.85

    /// One image, decoded and ready to place.
    public struct Prepared: Sendable {
        public let jpeg: Data
        public let pixelWidth: Int
        public let pixelHeight: Int

        public var pageSize: CGSize {
            let w = Double(pixelWidth), h = Double(pixelHeight)
            guard w > 0, h > 0 else { return CGSize(width: 612, height: 792) }
            let scale = ImageImport.pageLongSide / max(w, h)
            return CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        }
    }

    /// File types the importer offers as images.
    public static let contentTypes: [UTType] = [.image]

    /// Decodes and downscales one image. Throws `unreadable` for data that is not an image.
    public static func prepare(_ data: Data, name: String = "Image") throws -> Prepared {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw Failure.unreadable(name) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.unreadable(name)
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.unreadable(name) }
        // Transparent images (PNG, HEIC with alpha) go on white, like paper.
        let flattened = flattenedOnWhite(image) ?? image
        CGImageDestinationAddImage(dest, flattened, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.unreadable(name) }
        return Prepared(jpeg: out as Data, pixelWidth: image.width, pixelHeight: image.height)
    }

    /// A PDF with one page per image, each page the size of its image (long side `pageLongSide`). `text`: per image, the
    /// lines read on it (`ScanText`), laid over the picture as invisible text so the page can be searched.
    public static func pdf(from images: [Prepared], text: [[ScanText.Line]] = []) throws -> Data {
        guard !images.isEmpty else { throw Failure.nothingToImport }
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData) else { throw Failure.nothingToImport }
        var box = CGRect(origin: .zero, size: images[0].pageSize)
        // No document info: the PDF carries nothing about where the images came from.
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw Failure.nothingToImport }
        for (k, image) in images.enumerated() {
            var page = CGRect(origin: .zero, size: image.pageSize)
            let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &page, count: MemoryLayout<CGRect>.size)] as CFDictionary
            context.beginPDFPage(pageInfo)
            // Drawn from the JPEG source so Quartz can keep the JPEG stream as it is.
            if let source = CGImageSourceCreateWithData(image.jpeg as CFData, nil),
               let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                context.draw(cg, in: page)
            }
            if k < text.count { ScanText.draw(text[k], in: context, page: page) }
            context.endPDFPage()
        }
        context.closePDF()
        return out as Data
    }

    /// Convenience: images (with a name each, for error messages) straight to the PDF.
    public static func pdf(fromImageData items: [(data: Data, name: String)]) throws -> Data {
        try pdf(from: items.map { try prepare($0.data, name: $0.name) })
    }

    /// Scanned sheets to the PDF, each with the text read on it (`ScanText`) as an invisible layer, so the pages are
    /// found by search. `readsText` false: the pictures only (Settings > Index PDF and Handwritten Notes off).
    public static func scannedPDF(fromImageData items: [(data: Data, name: String)], readsText: Bool = true) async throws -> Data {
        let prepared = try items.map { try prepare($0.data, name: $0.name) }
        let text = readsText ? await ScanText.recognize(prepared) : []
        return try pdf(from: prepared, text: text)
    }

    private static func flattenedOnWhite(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }
}
