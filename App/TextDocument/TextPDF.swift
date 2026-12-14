import UIKit
import ImageIO
import NibFormat
import NibTextLayout

/// PDF export of a text document (Share > Export as PDF, and the library's Export): the paginator's pages
/// (`TextExportPages`), so the PDF matches the page view page for page, with the document's paper, margins, headers,
/// footers and page numbers.
///
/// `-NibTextPDFLegacy YES` writes the PDF the way it was made before (Letter, 54 pt margins, TextKit 1 flowing the
/// export string), kept for one release of comparison. `-NibTextPDFSplitLines YES` lets
/// paragraphs break across pages (denser print; no longer the page view's pages).
@MainActor enum TextPDF {
    static var legacy: Bool { UserDefaults.standard.bool(forKey: "NibTextPDFLegacy") }
    static var splitLines: Bool { UserDefaults.standard.bool(forKey: "NibTextPDFSplitLines") }

    static func pdf(_ doc: TextDocument, assetRoot: URL?, title: String?) -> Data {
        if legacy { return TextExport.pdf(doc, assetRoot: assetRoot) }
        return TextExportPages.pdf(doc, assets: assets(assetRoot), title: title, splitLines: splitLines)
    }

    /// Images read through `PackageFiles` (which opens a locked document's sealed files), decoded with ImageIO.
    static func assets(_ root: URL?) -> TextAssets {
        guard let root else { return .none }
        func source(_ asset: String) -> CGImageSource? {
            guard let data = try? PackageFiles.read(root.appending(path: asset)) else { return nil }
            return CGImageSourceCreateWithData(data as CFData, nil)
        }
        return TextAssets(size: { asset in
            guard let s = source(asset), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double
            else { return nil }
            return CGSize(width: w, height: h)
        }, image: { asset in
            source(asset).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        })
    }
}
