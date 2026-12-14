import Foundation
import UniformTypeIdentifiers

/// What a pasted or dropped item is, from its types (in the order the item lists them, best first) and its name: an
/// attachment (a file, a picture) or text, and which of its types to read so the stored bytes are the item's own.
public enum AttachmentTypes {
    /// Text kinds that make an item text when it has no file and no name (a web page's selection with pictures in it,
    /// a rich text selection).
    static func isText(_ t: UTType) -> Bool {
        t.conforms(to: .plainText) || t.conforms(to: .html) || t.conforms(to: .rtf) || t.conforms(to: .rtfd)
            || t.conforms(to: .flatRTFD)
    }

    /// An attachment: a file URL (Finder's Copy also lists the name as text; the file wins), a named file of any
    /// type (a drop from Finder or Photos, a `.md` or `.svg` file too), or picture data with no text beside it.
    public static func isAttachment(types: [UTType], suggestedName: String?) -> Bool {
        if types.contains(where: { $0.conforms(to: .fileURL) }) { return true }
        if let name = suggestedName, !(name as NSString).pathExtension.isEmpty,
           types.contains(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) }) {
            return true
        }
        if types.contains(where: isText) { return false }
        return types.contains { $0.conforms(to: .image) }
    }

    /// The type to read for a named file: the one the name's extension says, else the first data type listed that is
    /// not text (the item's own format comes first in its list).
    public static func fileType(types: [UTType], name: String) -> UTType? {
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let named = UTType(filenameExtension: ext),
           let hit = types.first(where: { $0 == named || $0.preferredFilenameExtension?.lowercased() == ext }) {
            return hit
        }
        let data = types.filter { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        return data.first { !isText($0) } ?? data.first
    }

    /// The type to read for picture data without a name: the first listed picture type that is kept as it is, else
    /// the first picture type (converted to PNG).
    public static func pictureType(types: [UTType]) -> UTType? {
        let images = types.filter { $0.conforms(to: .image) }
        return images.first { keptImageExtension($0) != nil } ?? images.first
    }

    /// The extension a picture's bytes keep (formats Obsidian on a computer draws); nil means convert to PNG (TIFF,
    /// HEIC and the rest).
    public static func keptImageExtension(_ type: UTType) -> String? {
        switch type {
        case .png: "png"
        case .jpeg: "jpg"
        case .gif: "gif"
        case .webP: "webp"
        default: nil
        }
    }
}
