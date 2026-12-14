import NibFormat

/// Which library thumbnails (`thumbs/<page id>.png`) closing a notebook renders.
///
/// A page's thumbnail is drawn from that page alone (paper, size, rotation, ink, objects), so a file
/// written for a page that did not change since is still the right image. Close keeps the files of the
/// first page (the notebook cover) and the first `bookmarkLimit` bookmarked pages. A page that was not
/// in that list when the session opened may have been changed in an earlier session without its file
/// being rewritten, so it is rendered when it joins the list (a new bookmark, a new first page).
public enum LibraryThumbnailPlan {
    /// Bookmarked pages with a library thumbnail (the Favorites page list).
    public static let bookmarkLimit = 24

    /// The pages with a library thumbnail: the first page, then the first `bookmarkLimit` bookmarked pages,
    /// without repeats, in that order.
    public static func pages(first: PageID?, bookmarked: [PageID]) -> [PageID] {
        var ids: [PageID] = first.map { [$0] } ?? []
        for id in bookmarked.prefix(bookmarkLimit) where !ids.contains(id) { ids.append(id) }
        return ids
    }

    /// Whether close renders page `id`: its file is missing, the user changed the page in this session,
    /// or the page was not in `pages(first:bookmarked:)` when the session opened.
    public static func needsRender(_ id: PageID, changed: Set<PageID>, listedAtOpen: Set<PageID>,
                                   fileExists: Bool) -> Bool {
        !fileExists || changed.contains(id) || !listedAtOpen.contains(id)
    }

    /// The older rule, for the close log and the old-against-new count: every listed page when anything
    /// at all changed in the session, else only missing files.
    public static func neededUnderPreviousRule(sessionEdited: Bool, fileExists: Bool) -> Bool {
        sessionEdited || !fileExists
    }
}
