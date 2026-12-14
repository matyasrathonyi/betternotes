import Foundation
import NibFormat

/// Where a piece of searchable text came from.
public enum SearchSource: String, Codable, Sendable, Hashable, CaseIterable {
    /// The notebook title.
    case title
    /// An outline item title (leads to a page).
    case outline
    /// The plain text of a text box (`objects/<pageID>.json`).
    case text
    /// Text of the imported PDF page under a page.
    case pdf
    /// Recognised handwriting (in-notebook search; the library's `HandwritingTextProvider` is not wired yet).
    case handwriting

    /// Order of hits on the same page.
    var rank: Int {
        switch self {
        case .title: 0
        case .outline: 1
        case .text: 2
        case .handwriting: 3
        case .pdf: 4
        }
    }
}

/// One piece of searchable text in a notebook.
public struct IndexEntry: Codable, Sendable, Hashable {
    public var source: SearchSource
    /// The page it belongs to; nil for the title.
    public var pageId: PageID?
    /// Text box id or outline item id, when the text came from one.
    public var itemId: String?
    public var text: String

    public init(source: SearchSource, pageId: PageID?, itemId: String? = nil, text: String) {
        self.source = source
        self.pageId = pageId
        self.itemId = itemId
        self.text = text
    }
}

/// What a result row needs to draw a page: its id, size and paper.
public struct IndexedPage: Codable, Sendable, Hashable {
    public var id: PageID
    public var size: Size
    public var paper: Paper

    public init(id: PageID, size: Size, paper: Paper) {
        self.id = id
        self.size = size
        self.paper = paper
    }
}

/// The searchable text of one notebook. Cached outside the package in
/// `Application Support/Nib/SearchIndex/<notebookID>.json`, valid while `fingerprint` matches.
public struct NotebookIndex: Codable, Sendable, Hashable {
    public static let schemaName = "nib.search.index"
    /// Bump when the stored shape or what is extracted changes; old caches are then rebuilt.
    /// 2: whiteboards' typed text and handwriting, per board.
    public static let currentVersion = 2

    public var schema: String
    public var version: Int
    public var notebookId: String
    public var title: String
    public var fingerprint: String
    /// Pages in notebook order.
    public var pages: [IndexedPage]
    public var entries: [IndexEntry]

    public init(notebookId: String, title: String, fingerprint: String, pages: [IndexedPage], entries: [IndexEntry]) {
        schema = Self.schemaName
        version = Self.currentVersion
        self.notebookId = notebookId
        self.title = title
        self.fingerprint = fingerprint
        self.pages = pages
        self.entries = entries
    }
}

/// One match on a page.
public struct SearchHit: Sendable, Hashable, Identifiable {
    public var notebookId: String
    public var pageId: PageID
    /// Zero-based position of the page in the notebook.
    public var pageIndex: Int
    public var page: IndexedPage
    public var source: SearchSource
    public var itemId: String?
    public var snippet: Snippet

    public var id: String { "\(notebookId)|\(pageId.rawValue)|\(source.rawValue)|\(itemId ?? "")" }
    /// One-based page number for display.
    public var pageNumber: Int { pageIndex + 1 }
}

/// The matches of one notebook.
public struct NotebookSearchResult: Sendable, Hashable, Identifiable {
    /// The package searched.
    public var url: URL
    public var notebookId: String
    public var title: String
    /// The title with its matches marked, when the title matches.
    public var titleMatch: Snippet?
    /// Page hits in page order (outline, text boxes, handwriting, then PDF text on the same page).
    public var hits: [SearchHit]

    public var id: URL { url }
}
