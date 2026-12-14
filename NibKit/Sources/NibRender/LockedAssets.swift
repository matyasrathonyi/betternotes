import CoreGraphics
import Foundation
import ImageIO
import NibFormat

/// PDFs and images of a notebook package, opened through the document lock: files
/// of a locked package are opened in memory with the key of its unlocked session (nil while it is
/// locked); every other file is opened from its URL as before, so large unlocked PDFs stay mapped
/// lazily instead of being read whole.
public enum LockedAssets {
    public static func pdfDocument(at url: URL) -> CGPDFDocument? {
        guard PackageFiles.isLocked(url) else { return CGPDFDocument(url as CFURL) }
        guard let data = try? PackageFiles.read(url), let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    public static func imageSource(at url: URL, options: CFDictionary? = nil) -> CGImageSource? {
        guard PackageFiles.isLocked(url) else { return CGImageSourceCreateWithURL(url as CFURL, options) }
        guard let data = try? PackageFiles.read(url) else { return nil }
        return CGImageSourceCreateWithData(data as CFData, options)
    }
}
