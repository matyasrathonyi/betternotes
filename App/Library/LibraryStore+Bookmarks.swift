import Foundation
import NibEditing
import NibStore

/// Settings > Document Editing > `Convert Bookmarks to Outline Items`, in its own extension
/// file (the `LibraryStore+<Feature>.swift` pattern).
extension LibraryStore {
    struct BookmarkConversionResult: Equatable {
        var notebooks = 0
        var items = 0
        var skipped = 0
    }

    /// Adds an outline item for every bookmarked page of every notebook that has none yet. Refuses
    /// while a notebook is open in an editor (a second package on the same files would race it);
    /// read-only, locked and not-downloaded notebooks are skipped. Off the main thread per package.
    func convertBookmarksToOutline() async -> BookmarkConversionResult? {
        guard !hasLiveEditor else { return nil }
        // Kept editors (open behind Home) close first: a second package on their files would race them.
        guard let hold = await releaseKept(), !hasLiveEditor else { return nil }
        defer { hold.end() }
        var result = BookmarkConversionResult()
        for item in items where item.isNotebook {
            do {
                // Keep editors: never beside another package of it (`OpenPackages`); a busy one is skipped.
                let package = try await NotebookPackage.open(item.url, root: root, exclusive: KeepEditors.isOn,
                                                             allowing: hold.ids)
                if await !package.isReadOnly {
                    let (outline, added) = BookmarkConversion.converted(await package.manifest)
                    if added > 0 {
                        try await package.setOutline(outline)
                        result.notebooks += 1
                        result.items += added
                    }
                } else {
                    result.skipped += 1
                }
                try await package.close()
            } catch {
                result.skipped += 1
            }
        }
        if result.items > 0 { await reload() }
        return result
    }
}
