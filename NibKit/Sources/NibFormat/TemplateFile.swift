import Foundation

/// A shared custom template, a `.nibtemplate` file: one JSON object holding the template's
/// name, the gallery row it came from and its image or PDF bytes (base64). See FORMAT.md section 3,
/// "Template files". Plain JSON so any tool can read it; one file so it travels through the share
/// sheet, AirDrop, Mail and Files.
public struct NibTemplateFile: Codable, Sendable, Equatable {
    public static let format = "nib.template"
    public static let version = 1
    public static let fileExtension = "nibtemplate"
    public static let typeIdentifier = "com.matyasrathonyi.nib.template"
    /// Refuse files above this size when reading (a template is one page, not a book).
    public static let maxBytes = 64 * 1024 * 1024

    public enum Kind: String, Codable, Sendable { case image, pdf }

    public var format: String
    public var version: Int
    public var name: String
    /// The gallery row's name and id the template was in (`Essentials`, or a group the user made).
    public var group: String?
    public var groupID: String?
    public var kind: Kind
    /// File extension of `data` (`png`, `jpg`, `pdf`, ...).
    public var ext: String
    /// The first page's size in points, for PDFs.
    public var pageSize: Size?
    public var data: Data

    public init(name: String, group: String?, groupID: String?, kind: Kind, ext: String, pageSize: Size?, data: Data) {
        self.format = Self.format
        self.version = Self.version
        self.name = name
        self.group = group
        self.groupID = groupID
        self.kind = kind
        self.ext = ext
        self.pageSize = pageSize
        self.data = data
    }

    public enum ReadError: Error, Equatable, LocalizedError {
        case notATemplate, newerVersion(Int), tooLarge, unsafeExtension
        public var errorDescription: String? {
            switch self {
            case .notATemplate: "This file is not a Betternotes template."
            case .newerVersion: "This template was made by a newer version of Betternotes."
            case .tooLarge: "This template is too large."
            case .unsafeExtension: "This template has an unsupported file type."
            }
        }
    }

    static let allowedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "tiff", "tif", "webp", "pdf"]

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    /// Reads and checks a template file: format, version, size, file type.
    public static func decode(_ bytes: Data) throws -> NibTemplateFile {
        guard bytes.count <= maxBytes * 4 / 3 + 4096 else { throw ReadError.tooLarge }
        guard let t = try? JSONDecoder().decode(NibTemplateFile.self, from: bytes), t.format == format else {
            throw ReadError.notATemplate
        }
        guard t.version <= version else { throw ReadError.newerVersion(t.version) }
        guard t.data.count <= maxBytes else { throw ReadError.tooLarge }
        let ext = t.ext.lowercased()
        guard allowedExtensions.contains(ext), (t.kind == .pdf) == (ext == "pdf") else { throw ReadError.unsafeExtension }
        return t
    }
}
