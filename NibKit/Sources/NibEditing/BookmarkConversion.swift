import NibFormat

/// Settings > Document Editing > `Convert Bookmarks to Outline Items`: every bookmarked page
/// that no outline item leads to yet gets a top-level item `Page N`, in page order after the
/// existing items. Bookmarks stay; the user removes them in Favorites if they want.
public enum BookmarkConversion {
    /// The outline with the new items, and how many were added (0 leaves the manifest unchanged).
    public static func converted(_ manifest: Manifest) -> (outline: [OutlineEntry], added: Int) {
        var outline = manifest.outline
        var linked = Set<PageID>()
        func collect(_ entries: [OutlineEntry]) {
            for e in entries { linked.insert(e.pageId); collect(e.children) }
        }
        collect(outline)
        var added = 0
        for (index, page) in manifest.pages.enumerated() where page.bookmarked && !linked.contains(page.id) {
            outline.append(OutlineEntry(title: "Page \(index + 1)", pageId: page.id))
            linked.insert(page.id)
            added += 1
        }
        return (outline, added)
    }
}
