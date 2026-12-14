import Foundation

/// A link area (also written by the notebook import for links on selections and page areas): a box on the page that
/// leads to a page of this notebook, another notebook or a web address. Type `link` (FORMAT.md section 4,
/// objects version 3). Reserved since version 0; a reader before version 3 keeps it as an unknown item.
///
/// ```json
/// { "id": "...", "type": "link", "z": "a2",
///   "frame": { "x": 72, "y": 120, "w": 180, "h": 40 }, "rotation": 0, "opacity": 1, "locked": false,
///   "createdAt": "...", "modifiedAt": "...",
///   "target": { "kind": "page", "pageId": "C3D4E5F6-0000-4000-8000-000000000002" } }
/// ```
public struct LinkObject: Codable, Sendable, Hashable {
    public var header: ObjectHeader
    /// Where the link leads: `page`, `notebook` or `url` (the same object as a text run's `link`).
    public var target: TextLink
    public var extra: JSONObject

    public init(header: ObjectHeader, target: TextLink, extra: JSONObject = [:]) {
        self.header = header
        self.target = target
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case target }

    struct Invalid: Error {}

    public init(from decoder: any Decoder) throws {
        header = try ObjectHeader(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target = try c.decode(TextLink.self, forKey: .target)
        let f = header.frame
        guard [f.x, f.y, f.w, f.h].allSatisfy(\.isFinite), f.w >= 0, f.h >= 0 else { throw Invalid() }
        extra = try decoder.unknownFields(known: CodingKeys.names.union(ObjectHeader.CodingKeys.names))
    }

    public func encode(to encoder: any Encoder) throws {
        try header.encode(to: encoder, type: "link")
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(target, forKey: .target)
        try encoder.encodeUnknownFields(extra)
    }
}

extension TextLink {
    /// URL schemes a link may open (links come from imported files and other writers): web pages and mail.
    public static let openableSchemes: Set<String> = ["http", "https", "mailto"]

    /// The web address of a `url` link when its scheme is one Nib opens (`openableSchemes`); nil otherwise.
    public var webURL: URL? {
        guard kind == .url, let s = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let u = URL(string: s), let scheme = u.scheme?.lowercased(),
              TextLink.openableSchemes.contains(scheme) else { return nil }
        return u
    }
}
