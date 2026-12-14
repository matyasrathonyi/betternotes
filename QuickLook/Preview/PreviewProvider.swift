import CoreGraphics
import NibQuickLook
import QuickLook
import UniformTypeIdentifiers

/// Space in Finder and a tap in Files (system search part 3): the document's first page, without the app. A
/// data-based preview (a PNG), so the extension draws nothing on screen itself.
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    struct NoPreview: Error {}

    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        guard let image = QuickLookRender.image(for: request.fileURL, maxPixels: 1600),
              let data = QuickLookRender.png(image) else { throw NoPreview() }
        return QLPreviewReply(dataOfContentType: .png, contentSize: CGSize(width: image.width, height: image.height)) { _ in
            data
        }
    }
}
