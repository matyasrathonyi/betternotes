import Foundation
import NibFormat

/// What the library shows of a notebook, read from its manifest. Display only: every write path
/// reads the real manifest.
public struct NotebookSummary: Sendable, Hashable, Codable {
    /// A bookmarked page as the library shows it.
    public struct Bookmark: Sendable, Hashable, Codable {
        public var id: PageID
        /// 1-based page number.
        public var number: Int
        public var paper: Paper
        public var size: Size

        public init(id: PageID, number: Int, paper: Paper, size: Size) {
            self.id = id
            self.number = number
            self.paper = paper
            self.size = size
        }
    }

    /// Manifest id: identity across renames and moves (favorites are keyed by it).
    public var id: String
    public var title: String
    public var createdAt: Date
    /// Newest of the package, manifest, ink and objects folder dates. Ink saves do not touch the
    /// package folder itself, so its own date alone would go stale.
    public var modifiedAt: Date?
    public var cover: Cover?
    public var firstPaper: Paper
    public var firstPageSize: Size
    /// First page id; its thumbnail is `thumbs/<id>.png` when the editor has written one.
    public var firstPageID: PageID?
    /// Pages the user bookmarked, in page order. Shown under Favorites.
    public var bookmarks: [Bookmark]
    /// The notebook is locked (`lock.json`): the library draws the lock cover and leaves it out of
    /// search. Optional so older catalogs still load.
    public var isLocked: Bool?
    public var locked: Bool { isLocked == true }
    /// Page 1 is a cover page with ink or objects on it, so the library tile shows the page as
    /// it looks (`thumbs/<id>.png`) rather than the plain design. Optional so older catalogs load.
    public var coverHasMarks: Bool?

    public init(id: String, title: String, createdAt: Date, modifiedAt: Date?, cover: Cover?, firstPaper: Paper,
                firstPageSize: Size, firstPageID: PageID?, bookmarks: [Bookmark] = []) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.cover = cover
        self.firstPaper = firstPaper
        self.firstPageSize = firstPageSize
        self.firstPageID = firstPageID
        self.bookmarks = bookmarks
    }

    /// The summary of a decoded manifest; `modifiedAt` is the package's newest date.
    public init(_ manifest: Manifest, modifiedAt: Date?) {
        // Numbered as the editor numbers it, with the cover page a notebook from before the
        // cover was a page gets when it is opened (the file is not written here).
        let manifest = manifest.withCoverPage
        let first = manifest.pages.first
        self.init(id: manifest.id, title: manifest.title, createdAt: manifest.createdAt, modifiedAt: modifiedAt,
                  cover: manifest.cover, firstPaper: first?.paper ?? manifest.defaults.paper,
                  firstPageSize: first?.size ?? manifest.defaults.pageSize, firstPageID: first?.id,
                  bookmarks: manifest.pages.enumerated().filter { $0.element.bookmarked }.map {
                      Bookmark(id: $0.element.id, number: $0.offset + 1, paper: $0.element.paper, size: $0.element.size)
                  })
        if let first, first.paper.isCover, first.inked || first.objects != nil { coverHasMarks = true }
    }

    /// Reads a package's summary without coordination (callers coordinate: one coordinated read
    /// per notebook in iCloud mode, one for the whole library folder in local mode).
    public static func read(package: URL) -> NotebookSummary? {
        if LibraryScanner.isMarkdownFile(package) { return markdown(file: package) }
        if let lock = LockInfo.read(package: package) {
            // Locked: only what lock.json says. The title is the file name (the caller falls back
            // to it); no cover, paper or bookmarks, which would need the sealed manifest.
            var s = NotebookSummary(id: lock.notebookID, title: "", createdAt: lock.createdAt,
                                    modifiedAt: newestDate(in: package), cover: nil, firstPaper: .blank,
                                    firstPageSize: .a4, firstPageID: nil)
            s.isLocked = true
            return s
        }
        guard let data = try? Data(contentsOf: package.appending(path: NibFormat.manifestFileName)),
              let manifest = try? NibJSON.decode(Manifest.self, from: data) else { return nil }
        return NotebookSummary(manifest, modifiedAt: newestDate(in: package))
    }

    /// Newest of the package, manifest, ink folder and objects folder modification dates, and of a
    /// study set's `cards` and a text doc's `text` folder: six `stat`s (a missing folder is one failed
    /// stat), the check that decides whether a cached summary is still good. Without
    /// the two kind folders a study set's save moved no date, so its cover kept "0 Cards".
    public static func newestDate(in package: URL) -> Date? {
        if LibraryScanner.isMarkdownFile(package) {
            return try? package.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        let candidates = [package, package.appending(path: NibFormat.manifestFileName),
                          package.appending(path: NibFormat.inkFolder, directoryHint: .isDirectory),
                          package.appending(path: NibFormat.objectsFolder, directoryHint: .isDirectory),
                          package.appending(path: DocumentKind.studySetFolder, directoryHint: .isDirectory),
                          package.appending(path: DocumentKind.textFolder, directoryHint: .isDirectory)]
        return candidates.compactMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
    }

    /// The library id of a Markdown note. A plain file has no manifest id, so it is its resolved path: stable on this
    /// device until the note is renamed or moved (Betternotes' own rename and move carry favorites and recents over).
    /// Favorites, recents and caches are per device, so no other device needs the same id.
    public static func markdownID(_ file: URL) -> String {
        "md:" + file.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// A Markdown note's summary from the file system: title from the file name.
    public static func markdown(file: URL) -> NotebookSummary? {
        guard let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else {
            return nil
        }
        return NotebookSummary(id: markdownID(file), title: LibraryEntry.displayName(of: file.lastPathComponent),
                               createdAt: values.creationDate ?? values.contentModificationDate ?? Date(timeIntervalSince1970: 0),
                               modifiedAt: values.contentModificationDate, cover: nil, firstPaper: .blank,
                               firstPageSize: .a4, firstPageID: nil)
    }

    /// Dates from the file system compared with a millisecond of slack (they survive the catalog's
    /// JSON round trip exactly, but other copies of a date may be rounded).
    public static func sameDate(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return abs(x.timeIntervalSince(y)) < 0.001
        default: return false
        }
    }
}

/// The saved library listing: what the library showed last time,
/// so a launch draws the grid from one small file before any package is touched, then checks dates
/// in the background and re-reads only the manifests that changed.
///
/// A derived cache in `Application Support` (never synced, never inside a package): a missing,
/// damaged, older-version or other-root catalog is ignored and rebuilt by the next reload.
public struct LibraryCatalog: Sendable, Codable, Equatable {
    public static let currentVersion = 1
    public static let fileName = "library-catalog.json"

    public struct Item: Sendable, Codable, Equatable {
        public var relativePath: String
        public var isFolder: Bool
        public var displayName: String
        /// The entry's own modification date (folders: validates `folderRGBA`).
        public var modified: Date?
        /// Notebooks: the newest package date the summary was read at.
        public var checkedDate: Date?
        /// Notebooks: in iCloud only when the listing was taken.
        public var remote: Bool
        public var notebook: NotebookSummary?
        public var folderRGBA: RGBA?
        /// Folders: the icon from `.nibfolder.json` (an SF Symbol name or one emoji). Absent in
        /// older catalogs; those folders show no icon until the next scan.
        public var folderIcon: String?

        public init(relativePath: String, isFolder: Bool, displayName: String, modified: Date?, checkedDate: Date?,
                    remote: Bool, notebook: NotebookSummary?, folderRGBA: RGBA?, folderIcon: String? = nil) {
            self.relativePath = relativePath
            self.isFolder = isFolder
            self.displayName = displayName
            self.modified = modified
            self.checkedDate = checkedDate
            self.remote = remote
            self.notebook = notebook
            self.folderRGBA = folderRGBA
            self.folderIcon = folderIcon
        }
    }

    public var version: Int
    /// The documents folder the catalog describes, so a catalog of another root is never shown.
    public var documentsPath: String
    public var items: [Item]

    public init(documents: URL, items: [Item]) {
        version = Self.currentVersion
        documentsPath = Self.key(documents)
        self.items = items
    }

    /// The documents folder relative to the app's home folder when it is inside it: the app's
    /// container path changes with every app update and reinstall, the library inside it does not.
    static func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The catalog at `url` for this documents folder, or nil when it is missing, damaged, of
    /// another version or of another root.
    public static func load(from url: URL, documents: URL) -> LibraryCatalog? {
        guard let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(LibraryCatalog.self, from: data),
              catalog.version == currentVersion, catalog.documentsPath == key(documents) else { return nil }
        return catalog
    }

    /// Writes atomically. Plain JSON dates (seconds as a double) round-trip exactly.
    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// The listing as library entries under `documents`.
    public func entries(documents: URL) -> [LibraryEntry] {
        items.map { item in
            let url = documents.appending(path: item.relativePath, directoryHint: .isDirectory)
            let parent = (item.relativePath as NSString).deletingLastPathComponent
            return LibraryEntry(id: url, kind: item.isFolder ? .folder : .notebook, displayName: item.displayName,
                                relativePath: item.relativePath, parentPath: parent,
                                downloadState: item.remote ? .notDownloaded : .current, hasConflicts: false,
                                modified: item.modified)
        }
    }
}
