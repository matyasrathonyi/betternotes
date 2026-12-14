import SwiftUI
import NibRender
import NibFormat

/// Favorites, below the notebooks: a "Pages" section with every bookmarked page of every notebook.
/// Tapping one opens its notebook at that page.
struct BookmarkedPagesSection: View {
    let pages: [PageBookmarkItem]
    let columns: [GridItem]
    let compact: Bool
    let open: (PageBookmarkItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pages")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("favorites.pages")
            LazyVGrid(columns: columns, alignment: .center, spacing: 20) {
                ForEach(pages) { bookmark in
                    BookmarkedPageCell(bookmark: bookmark) { open(bookmark) }
                }
            }
            .padding(.horizontal, compact ? 4 : 16)
        }
        .padding(.top, 8)
        .padding(.bottom, 40)
    }
}

/// One bookmarked page: its thumbnail (the editor writes `thumbs/<id>.png` on close) over its
/// paper, a red ribbon, then the label "<notebook> - P.<n>" and the notebook's date.
struct BookmarkedPageCell: View {
    let bookmark: PageBookmarkItem
    let onTap: () -> Void
    @Environment(\.libraryCellWidth) private var cellWidth
    /// The library grid's tile size: in the Favorites grid a page scales with the notebooks beside it.
    @Environment(\.libraryTileScale) private var tile

    static func label(title: String, page: Int) -> String { "\(title) - P.\(page)" }

    var pageSize: CGSize {
        let s = bookmark.page.size
        let aspect = s.h > 0 ? CGFloat(s.w / s.h) : 612.0 / 792.0
        let box = aspect > 1 ? LibraryGridCell.landscapeCoverMax : LibraryGridCell.coverMax
        let w = min(box.width, box.height * aspect) * tile
        return CGSize(width: w, height: w / aspect)
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onTap) {
                PageThumbnailImage(url: bookmark.item.url, page: bookmark.page,
                                   modified: bookmark.item.info?.modifiedAt)
                    .frame(width: pageSize.width, height: pageSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .overlay(alignment: .topTrailing) {
                        Image(nib: "bookmark.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(Color(red: 0xE5 / 255, green: 0x3E / 255, blue: 0x3E / 255))
                            .padding(.trailing, 8)
                            .accessibilityHidden(true)
                    }
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            }
            .buttonStyle(.plain)
            .frame(width: cellWidth, height: LibraryGridCell.artHeight * tile, alignment: .bottom)
            .accessibilityLabel("Page \(bookmark.page.number) of \(bookmark.item.title)")
            .accessibilityHint("Opens the notebook at this page")
            .accessibilityIdentifier("favorites.page.\(bookmark.item.title).\(bookmark.page.number)")

            // "<notebook> - P.<n>", the date under it.
            Text(BookmarkedPageCell.label(title: bookmark.item.title, page: bookmark.page.number))
                .font(.system(size: 13))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .padding(.top, 21)
                .accessibilityIdentifier("favorites.page.\(bookmark.item.title).\(bookmark.page.number).label")
            Text(LibraryDate.string(bookmark.item.modified))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(width: cellWidth)
    }
}

/// `thumbs/<page id>.png` over the page's paper.
struct PageThumbnailImage: View {
    let url: URL
    let page: BookmarkedPage
    let modified: Date?
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    /// Through `LibraryCoverCache`: decoded off the main thread at display size, the page's paper
    /// rendered off main when the editor has not written a thumbnail.
    private var request: CoverRequest {
        CoverRequest(package: url, notebookID: nil, pageID: page.id, paper: page.paper, pageSize: page.size,
                     modified: modified, pixelWidth: Int((SearchHitRow.thumbWidth * 1.3 * max(2, displayScale)).rounded(.up)))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().interpolation(.medium).scaledToFill()
            } else {
                Color(rgba: page.paper.rgba ?? PaperRenderer.defaultPaperColor)
            }
        }
        .task(id: request) {
            if let hit = LibraryCoverCache.shared.cached(request) { image = hit; return }
            image = await LibraryCoverCache.shared.image(request)
        }
    }
}
