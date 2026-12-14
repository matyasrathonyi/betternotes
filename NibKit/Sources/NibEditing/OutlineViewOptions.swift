import Foundation
import NibFormat

/// The Outlines tab's `...` > View Options and Sort by Page Number.
/// A per-device view preference; it never changes the notebook.
public struct OutlineViewOptions: Codable, Sendable, Equatable {
    public var showThumbnail = true
    public var showPDFOutline = true
    public var showCustomOutlines = true
    public var sortByPageNumber = false

    public init() {}

    static let key = "NibOutlineViewOptions"

    public static func load(_ defaults: UserDefaults = .standard) -> OutlineViewOptions {
        guard let data = defaults.data(forKey: key),
              let options = try? JSONDecoder().decode(OutlineViewOptions.self, from: data) else { return OutlineViewOptions() }
        return options
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

/// One item of an imported PDF's own outline (its bookmarks), as PDFKit reads it.
public struct PDFOutlineItem: Sendable, Equatable {
    public var title: String
    public var level: Int
    /// The PDF page the item leads to (0 based), nil when it has no page destination.
    public var pdfPage: Int?

    public init(title: String, level: Int, pdfPage: Int?) {
        self.title = title
        self.level = level
        self.pdfPage = pdfPage
    }
}

/// A row of the Outlines tab: a custom item (editable) or an item of a PDF's own outline (read only).
public struct OutlineListRow: Sendable, Equatable {
    public enum Source: Sendable, Equatable { case custom, pdf }
    public var id: String
    public var title: String
    public var pageId: PageID
    public var level: Int
    public var source: Source

    public init(id: String, title: String, pageId: PageID, level: Int, source: Source) {
        self.id = id
        self.title = title
        self.pageId = pageId
        self.level = level
        self.source = source
    }
}

public enum OutlineList {
    /// The rows the Outlines tab shows for `options`: the PDF outlines of imported PDFs first (in page
    /// order of their first page), then the custom outline, or everything by page number.
    ///
    /// `pdfOutlines` maps a PDF asset path to its outline; an item reaches the notebook page whose
    /// paper is that asset's `pdfPage`. Items whose PDF page is not in the notebook (deleted pages)
    /// are left out.
    public static func rows(custom: [OutlineEntry], pdfOutlines: [String: [PDFOutlineItem]],
                            pages: [(id: PageID, paper: Paper)], options: OutlineViewOptions) -> [OutlineListRow] {
        var out: [OutlineListRow] = []
        if options.showPDFOutline, !pdfOutlines.isEmpty {
            var firstPage: [String: Int] = [:]
            var pageOf: [String: [Int: PageID]] = [:]
            for (i, page) in pages.enumerated() {
                guard page.paper.kind == .pdf, let asset = page.paper.asset, pdfOutlines[asset] != nil else { continue }
                if firstPage[asset] == nil { firstPage[asset] = i }
                let pdfPage = page.paper.pageIndex ?? 0
                if pageOf[asset]?[pdfPage] == nil { pageOf[asset, default: [:]][pdfPage] = page.id }
            }
            for asset in firstPage.keys.sorted(by: { firstPage[$0]! < firstPage[$1]! }) {
                for (n, item) in (pdfOutlines[asset] ?? []).enumerated() {
                    guard let p = item.pdfPage, let id = pageOf[asset]?[p] else { continue }
                    out.append(OutlineListRow(id: "pdf:\(asset):\(n)", title: item.title, pageId: id,
                                              level: item.level, source: .pdf))
                }
            }
        }
        if options.showCustomOutlines {
            out += OutlineEditing.rows(custom).map {
                OutlineListRow(id: $0.id, title: $0.title, pageId: $0.pageId, level: $0.level, source: .custom)
            }
        }
        guard options.sortByPageNumber else { return out }
        var index: [PageID: Int] = [:]
        for (i, p) in pages.enumerated() { index[p.id] = i }
        return out.enumerated().sorted { a, b in
            let pa = index[a.element.pageId] ?? Int.max, pb = index[b.element.pageId] ?? Int.max
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map(\.element)
    }
}
