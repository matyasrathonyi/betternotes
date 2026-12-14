import Foundation

// The notebook's cover is a real page, page 1:
// numbered, in the page pill, Go to Page, the sidebar, export and print, and it takes ink, objects,
// bookmarks and every page action.
//
// The page's paper is kind `cover` (the cover's look: `rgba`, `design`, `variant`, or `asset` for an
// image cover, `asset` with `pageIndex` for a PDF cover, format version 2). `manifest.cover` stays,
// for the library tile and older readers, and always mirrors the paper of page 1 when page 1 is a
// cover page (nil otherwise). Notebooks written before this change have `manifest.cover` and no
// cover page: `addCoverPageIfNeeded()` inserts it in front of the first page with an id derived from the notebook id, so every reader and device that migrates
// the same file makes the same page, and every outline item, bookmark, link and audio mark (all of
// them refer to page ids) keeps pointing at the same content page.

extension Paper {
    /// The paper of a cover page with `cover`'s look.
    public static func cover(_ cover: Cover) -> Paper {
        var extra = cover.extra
        for key in Paper.CodingKeys.names { extra[key] = nil }
        // Format version 2: a PDF cover is a cover paper with a PDF `asset` and its `pageIndex` (always
        // written for a PDF, so the page says which kind its asset is without opening it).
        let pdf = cover.kind == .pdf
        return Paper(kind: .cover, rgba: cover.rgba, asset: cover.kind == .image || pdf ? cover.asset : nil,
                     pageIndex: pdf && cover.asset != nil ? max(0, cover.pageIndex ?? 0) : nil,
                     design: cover.design, variant: cover.variant, extra: extra)
    }

    /// The cover this page shows, for a `cover` paper; nil for every other kind.
    public var coverValue: Cover? {
        guard kind == .cover else { return nil }
        var extra = self.extra
        for key in Cover.CodingKeys.names { extra[key] = nil }
        if let asset {
            if isPDFCover {
                return Cover(kind: .pdf, rgba: rgba, asset: asset, pageIndex: max(0, pageIndex ?? 0), design: design,
                             variant: variant, extra: extra)
            }
            return Cover(kind: .image, rgba: rgba, asset: asset, design: design, variant: variant, extra: extra)
        }
        return Cover(kind: .color, rgba: rgba, design: design, variant: variant, extra: extra)
    }

    /// A cover paper whose asset is a PDF page: `pageIndex` is set, or (a file of another writer that left it
    /// out) the asset is a `.pdf`.
    public var isPDFCover: Bool {
        guard kind == .cover, let asset else { return false }
        return pageIndex != nil || asset.lowercased().hasSuffix(".pdf")
    }

    /// True for the paper of a cover page.
    public var isCover: Bool { kind == .cover }
}

extension Cover {
    /// Whether this cover is drawn as a cover page: colour covers (designed or flat) and image covers
    /// with an asset. A cover kind this build does not know is kept as it is, with no page.
    public var makesCoverPage: Bool {
        switch kind {
        case .color: true
        case .image, .pdf: asset != nil
        case .other: false
        }
    }
}

extension Manifest {
    /// The id of the cover page a migration makes: derived from the notebook id, so two devices that
    /// migrate the same notebook make the same page (their manifests then merge as one page).
    public static func migratedCoverPageID(notebookID: String) -> PageID {
        let safe = String(notebookID.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-"
        }.map(Character.init))
        return PageID(safe.isEmpty ? "cover" : "\(safe)-cover")
    }

    /// Page 1 when it is a cover page.
    public var coverPage: Page? {
        guard let first = pages.first, first.paper.isCover else { return nil }
        return first
    }

    /// The size a new cover page takes: the first content page's unturned size (the cover is the
    /// front of the notebook, so it keeps the paper's own orientation), else the notebook default.
    public var coverPageSize: Size {
        guard let first = pages.first(where: { !$0.paper.isCover }) else { return defaults.pageSize }
        return PageRotation.rotatedSize(first.size, turns: -first.rotation)
    }

    /// True when this notebook has a cover that is not a page yet (written before format version 1,
    /// or by an older reader that set the cover again).
    public var needsCoverPage: Bool {
        guard kind == .notebook, let cover, cover.makesCoverPage, coverPage == nil else { return false }
        // A cover page that was moved away from the front is not added a second time.
        return page(Self.migratedCoverPageID(notebookID: id)) == nil
    }

    /// Inserts the cover page in front of page 1 when the notebook needs one (`needsCoverPage`).
    /// Content pages, their ids, outline, bookmarks and every other field stay as they were. Returns
    /// the new page's id, or nil when nothing changed.
    @discardableResult
    public mutating func addCoverPageIfNeeded() -> PageID? {
        guard needsCoverPage, let cover else { return nil }
        let id = Self.migratedCoverPageID(notebookID: id)
        pages.insert(Page(id: id, size: coverPageSize, paper: .cover(cover)), at: 0)
        formatVersion = max(formatVersion, 1)
        return id
    }

    /// The manifest as a version 1 reader sees it: with the cover page added when it needs one.
    /// Pure; for readers that only look (library summary, search index, export of a closed notebook).
    public var withCoverPage: Manifest {
        var m = self
        m.addCoverPageIfNeeded()
        return m
    }

    /// Keeps `cover` in step with page 1: the cover page's look when page 1 is a cover page, else no
    /// cover (the cover page was deleted, moved, or got a paper template). A cover that makes no page
    /// (a kind this build does not know, an image cover without its asset) is left alone. Call it only
    /// after `addCoverPageIfNeeded()`. Returns true when `cover` changed.
    @discardableResult
    public mutating func syncCoverWithFirstPage() -> Bool {
        guard kind == .notebook else { return false }
        if let cover, !cover.makesCoverPage { return false }
        let derived = coverPage?.paper.coverValue
        // A PDF cover is a version 2 member.
        if derived?.kind == .pdf { formatVersion = max(formatVersion, 2) }
        guard derived != cover else { return false }
        cover = derived
        return true
    }
}
