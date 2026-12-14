import Foundation
import NibFormat

/// Version history of a text document (FORMAT.md section 11, `text/versions/<id>.json`): whole copies of the document,
/// one file each, kept inside the package so they travel with it. Automatic ones on a time and change threshold,
/// named ones on request, a copy of the current document before a restore. Capped by count and size.
public struct TextVersion: Codable, Sendable, Hashable {
    public static let formatName = "nib.text.version"
    public static let folder = "\(DocumentKind.textFolder)/versions"

    public enum Reason: String, Codable, Sendable, Hashable { case auto, named, beforeRestore }

    public var format: String
    public var formatVersion: Int
    public var id: String
    public var created: Date
    public var name: String?
    public var reason: Reason
    public var document: TextDocument
    /// The document's hash as encoded and its plain text length, kept in the file so listing the history needs no
    /// re-encoding (read back when present).
    var digest: String?
    var plainLength: Int?

    public init(id: String = UUID().uuidString, created: Date = .nibNow(), name: String? = nil, reason: Reason,
                document: TextDocument) {
        format = Self.formatName
        formatVersion = 0
        self.id = id
        self.created = created
        self.name = name
        self.reason = reason
        // Content only: sync stamps and write ids change with every save (and restore never uses them).
        self.document = document.versionContent
        digest = Self.digest(document)
        plainLength = (document.plainText as NSString).length
    }

    /// The listing entry for this version, its file `size` bytes.
    func info(size: Int) -> TextVersionInfo {
        TextVersionInfo(id: id, created: created, name: name, reason: reason, size: size,
                        digest: digest ?? (try? NibJSON.encode(document)).map(sha256Hex) ?? "",
                        plainLength: plainLength ?? (document.plainText as NSString).length)
    }

    public static func path(_ id: String) -> String { "\(folder)/\(id).json" }

    enum CodingKeys: String, CodingKey { case format, formatVersion, id, created, name, reason, document, digest, plainLength }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        guard format == Self.formatName else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: c, debugDescription: "not a text version")
        }
        formatVersion = (try? c.decodeIfPresent(Int.self, forKey: .formatVersion)) ?? 0
        // A version from a newer format is not read (restoring it could lose what this build does not know).
        guard formatVersion == 0 else {
            throw DecodingError.dataCorruptedError(forKey: .formatVersion, in: c, debugDescription: "newer text version")
        }
        id = try c.decode(String.self, forKey: .id)
        created = try c.decode(Date.self, forKey: .created)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        reason = (try? c.decodeIfPresent(Reason.self, forKey: .reason)) ?? .auto
        document = try c.decode(TextDocument.self, forKey: .document)
        digest = try? c.decodeIfPresent(String.self, forKey: .digest)
        plainLength = try? c.decodeIfPresent(Int.self, forKey: .plainLength)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(id, forKey: .id)
        try c.encode(created, forKey: .created)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(reason, forKey: .reason)
        try c.encode(document, forKey: .document)
        try c.encodeIfPresent(digest, forKey: .digest)
        try c.encodeIfPresent(plainLength, forKey: .plainLength)
    }
}

/// A version as the history panel lists it (without its document).
public struct TextVersionInfo: Sendable, Hashable, Identifiable {
    public var id: String
    public var created: Date
    public var name: String?
    public var reason: TextVersion.Reason
    /// Bytes of the version's file.
    public var size: Int
    /// Hash of the version's document as encoded, to tell whether the current document differs.
    public var digest: String
    /// UTF-16 length of the document's plain text.
    public var plainLength: Int

    public var isNamed: Bool { name?.isEmpty == false }
}

/// When to keep a version and which to remove.
public enum TextVersionPolicy {
    /// An automatic version when the newest is this old (and the document differs) ...
    public static let interval: TimeInterval = 10 * 60
    /// ... or when the plain text grew or shrank this much since the newest.
    public static let lengthChange = 2_000
    public static let maxCount = 100
    public static let maxBytes = 10_000_000

    public static func shouldCapture(newest: TextVersionInfo?, digest: String, plainLength: Int, now: Date) -> Bool {
        guard let newest else { return true }
        guard newest.digest != digest else { return false }
        return now.timeIntervalSince(newest.created) >= interval || abs(plainLength - newest.plainLength) >= lengthChange
    }

    /// The versions to remove so the rest fit the caps: the oldest automatic ones (and copies kept before a restore)
    /// first, named ones only when named ones alone are over. The newest version always stays.
    public static func excess(_ versions: [TextVersionInfo]) -> [String] {
        let newestFirst = versions.sorted { $0.created != $1.created ? $0.created > $1.created : $0.id > $1.id }
        guard let newest = newestFirst.first else { return [] }
        var count = newestFirst.count
        var bytes = newestFirst.reduce(0) { $0 + $1.size }
        let named = newestFirst.filter(\.isNamed)
        var namedCount = named.count
        var namedBytes = named.reduce(0) { $0 + $1.size }
        var out: [String] = []
        let candidates = newestFirst.dropFirst().reversed()   // oldest first, never the newest
        for v in candidates where !v.isNamed {
            guard count > maxCount || bytes > maxBytes else { return out }
            out.append(v.id)
            count -= 1
            bytes -= v.size
        }
        // Named versions go only while the named ones alone are over a cap; otherwise the folder stays over.
        for v in candidates where v.isNamed {
            guard namedCount > maxCount || namedBytes > maxBytes else { return out }
            out.append(v.id)
            namedCount -= 1
            namedBytes -= v.size
        }
        return out
    }
}

extension TextDocument {
    /// The document without block sync stamps and write ids: what a version keeps and compares.
    var versionContent: TextDocument {
        var d = self
        d.writes = []
        for i in d.blocks.indices { d.blocks[i].sync = nil }
        return d
    }
}

extension TextDocument {
    /// `versionContent` for a content comparison: the format versions are left out too (they read 0, as every file
    /// before 1.1.0 wrote them), so a document 1.1.0 stamped compares equal to the same content written earlier.
    var digestContent: TextDocument {
        var d = versionContent
        d.formatVersion = 0
        d.minReaderFormatVersion = 0
        return d
    }
}

extension TextVersion {
    /// The hash a version compares by: its content as encoded (`digestContent`).
    static func digest(_ doc: TextDocument) -> String? {
        (try? NibJSON.encode(doc.digestContent)).map(sha256Hex)
    }
}
