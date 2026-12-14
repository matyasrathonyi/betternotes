import Foundation

/// The Favorites summary the app shares with the Home Screen widget through the App Group
/// container: at most four favorites, most recently modified first, with id, title, kind, cover
/// colour and modified date. Never page content, never a locked notebook (locked notebooks keep
/// their titles out of the widget as they do out of Spotlight and quick actions).
public struct WidgetFavorites: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        /// Manifest id; the widget opens it with `nib://open?id=<id>`.
        public var id: String
        public var title: String
        /// `DocumentKind` raw value: `notebook`, `whiteboard` or `textDocument`.
        public var kind: String
        /// Cover colour as `#RRGGBBAA`; nil draws a plain page.
        public var cover: String?
        public var modified: Date?

        public init(id: String, title: String, kind: String, cover: String?, modified: Date?) {
            self.id = id
            self.title = title
            self.kind = kind
            self.cover = cover
            self.modified = modified
        }
    }

    /// A favorite as the library knows it, before filtering.
    public struct Candidate: Sendable, Hashable {
        public var id: String
        public var title: String
        public var cover: String?
        public var modified: Date?
        public var locked: Bool

        public init(id: String, title: String, cover: String?, modified: Date?, locked: Bool) {
            self.id = id
            self.title = title
            self.cover = cover
            self.modified = modified
            self.locked = locked
        }
    }

    public static let appGroup = "group.com.matyasrathonyi.nib"
    public static let fileName = "widget-favorites.json"
    public static let maxItems = 4
    public static let maxTitleLength = 60
    /// Upper bound of the encoded file.
    public static let maxBytes = 2048

    public var items: [Item]

    public init(items: [Item] = []) {
        self.items = items
    }

    /// The favorites to show: unlocked only, newest first (ties by title), at most `maxItems`.
    /// Kinds are looked up for the chosen few only (`kind` may read a manifest).
    public static func make(from candidates: [Candidate], maxBytes: Int = maxBytes,
                            kind: (String) -> String = { _ in "notebook" }) -> WidgetFavorites {
        let chosen = candidates
            .filter { !$0.locked }
            .sorted { a, b in
                let x = a.modified ?? .distantPast, y = b.modified ?? .distantPast
                if x != y { return x > y }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
            .prefix(maxItems)
        var result = WidgetFavorites(items: chosen.map { c in
            Item(id: c.id, title: truncated(c.title), kind: kind(c.id), cover: c.cover, modified: c.modified)
        })
        while result.items.count > 0, result.encoded().count > maxBytes { result.items.removeLast() }
        return result
    }

    static func truncated(_ title: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > maxTitleLength else { return t }
        return String(t.prefix(maxTitleLength - 1)) + "\u{2026}"
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }

    public static func decode(_ data: Data) -> WidgetFavorites? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetFavorites.self, from: data)
    }

    /// The shared file, or nil when the App Group is not in the entitlements.
    public static var sharedURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: fileName)
    }

    public static func load(from url: URL) -> WidgetFavorites {
        (try? Data(contentsOf: url)).flatMap(decode) ?? WidgetFavorites()
    }

    /// Writes atomically; returns false when nothing changed (no widget reload needed).
    @discardableResult
    public func save(to url: URL) throws -> Bool {
        let data = encoded()
        if (try? Data(contentsOf: url)) == data { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }
}
