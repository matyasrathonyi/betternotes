import Foundation

/// What changed between two sets of items keyed by id, each with a stable fingerprint (a string that changes when
/// the item's indexed content changes): ids to write again and ids to remove. Spotlight uses it to update only what
/// changed instead of rebuilding its domain on every library change (a whole-library import used to rebuild it
/// once per finished notebook and again on every launch).
public struct FingerprintDiff: Equatable, Sendable {
    public var changed: [String]
    public var removed: [String]

    public init(old: [String: String], new: [String: String]) {
        changed = new.filter { old[$0.key] != $0.value }.map(\.key).sorted()
        removed = old.keys.filter { new[$0] == nil }.sorted()
    }

    public var isEmpty: Bool { changed.isEmpty && removed.isEmpty }

    /// The stored fingerprints (`load` returns nil when there is none or it does not decode: rebuild from scratch).
    public static func load(_ url: URL) -> [String: String]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    public static func save(_ fingerprints: [String: String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(fingerprints).write(to: url, options: .atomic)
    }
}
