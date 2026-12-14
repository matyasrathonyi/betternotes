import Foundation

/// One item of a notebook's custom outline (table of contents): a title that leads to a page.
/// Stored in `manifest.json` as the optional top-level `outline` array. Items nest through
/// `children`; Nib edits up to `maxDepth` levels and keeps deeper trees from other writers as they are.
/// The same page may appear in several items.
public struct OutlineEntry: Codable, Sendable, Hashable, Identifiable {
    /// Stable item id (uppercase UUID string for new items).
    public var id: String
    public var title: String
    /// The page the item leads to.
    public var pageId: PageID
    public var children: [OutlineEntry]
    public var extra: JSONObject

    /// Levels Nib lets the user build: top level, child, grandchild.
    public static let maxDepth = 3

    public init(id: String = UUID().uuidString, title: String, pageId: PageID,
                children: [OutlineEntry] = [], extra: JSONObject = [:]) {
        self.id = id
        self.title = title
        self.pageId = pageId
        self.children = children
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case id, title, pageId, children }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        pageId = try c.decode(PageID.self, forKey: .pageId)
        children = try c.decodeIfPresent([OutlineEntry].self, forKey: .children) ?? []
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(pageId, forKey: .pageId)
        if !children.isEmpty { try c.encode(children, forKey: .children) }
        try encoder.encodeUnknownFields(extra)
    }

    /// Levels of this item and its descendants: 1 for an item without children.
    public var depth: Int { 1 + (children.map(\.depth).max() ?? 0) }

    /// Drops items whose page is not in `pages` (deleted, possibly by another device or an older
    /// reader). The children of a dropped item take its place, so items that still lead somewhere
    /// are never lost with their parent.
    public static func pruned(_ entries: [OutlineEntry], keeping pages: Set<PageID>) -> [OutlineEntry] {
        var out: [OutlineEntry] = []
        for entry in entries {
            let children = pruned(entry.children, keeping: pages)
            if pages.contains(entry.pageId) {
                var kept = entry
                kept.children = children
                out.append(kept)
            } else {
                out.append(contentsOf: children)
            }
        }
        return out
    }
}

extension Manifest {
    /// The outline without items that lead to pages this manifest does not list.
    public var validOutline: [OutlineEntry] {
        OutlineEntry.pruned(outline, keeping: Set(pages.map(\.id)))
    }

    /// Bookmarked pages in page order.
    public var bookmarkedPages: [Page] { pages.filter(\.bookmarked) }
}
