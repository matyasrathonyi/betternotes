import Foundation
import NibQuickLook
import QuickLookThumbnailing

/// Finder and Files thumbnails of Nib documents: the first page as the library shows it,
/// without the app. The reply is an image file, never a drawing: drawn replies came back fully transparent in the
/// simulator (QuickLookUITests). The page's library thumbnail is handed over as it is; before there is
/// one, its paper is written as a PNG to this extension's own temporary folder. Locked or unreadable: an error, so
/// the system shows the icon.
final class ThumbnailProvider: QLThumbnailProvider {
    struct NoThumbnail: Error {}

    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void) {
        switch QuickLookRender.source(for: request.fileURL) {
        case .thumbnail(let url)?:
            handler(QLThumbnailReply(imageFileURL: url), nil)
        case .paper?:
            let box = request.maximumSize
            let pixels = Int((max(box.width, box.height) * request.scale).rounded(.up))
            guard let image = QuickLookRender.image(for: request.fileURL, maxPixels: pixels),
                  let data = QuickLookRender.png(image),
                  let file = try? Self.write(data) else {
                handler(nil, NoThumbnail())
                return
            }
            handler(QLThumbnailReply(imageFileURL: file), nil)
        case nil:
            handler(nil, NoThumbnail())
        }
    }

    /// Writes a paper PNG to the temporary folder, removing ones older than a minute (their replies are long read).
    private static func write(_ data: Data) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "paper", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = Date().addingTimeInterval(-60)
        for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where ((try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) < old {
            try? fm.removeItem(at: file)
        }
        let file = folder.appending(path: "\(UUID().uuidString).png")
        try data.write(to: file)
        return file
    }
}
