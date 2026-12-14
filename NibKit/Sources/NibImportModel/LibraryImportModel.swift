import Foundation

// The value types of a library import: what the picked files hold (the plan), how far a run is (progress), what it
// did (the report) and the journal a killed run resumes from. The app's import screens, the onboarding and their
// tests use only these and `LibraryImportEngine` (LibraryImportEngine.swift); the engine that reads the files is
// registered by the app.

/// What a picked file or folder turned out to be, told by its contents, not its name.
public enum ImportSourceKind: String, Codable, Sendable {
    /// One notebook document.
    case document
    /// A ZIP holding notebook documents and/or PDF notebooks in a folder tree (a backup or folder export).
    case libraryArchive
    /// A folder holding notebook documents and/or PDF notebooks (a backup folder, an unzipped export).
    case folder
    /// A PDF (folder exports in PDF format).
    case pdf
    /// A ZIP of `.nibnote` packages: Nib's own backup (Settings > Storage and Backup > Manual Backup Documents
    /// restores it).
    case nibBackup
    case unsupported
}

/// One notebook to import.
public struct LibraryImportItem: Codable, Sendable, Hashable {
    /// Raw values are stored in the run journal.
    public enum Format: String, Codable, Sendable {
        /// A notebook document (or a ZIP entry holding one).
        case document = "goodnotes"
        /// A notebook document stored unzipped as a folder (inside a ZIP or on disk).
        case expandedDocument = "expandedGoodnotes"
        case pdf
    }

    /// Stable within a plan: `<source index>:<path>`; the run journal lists finished keys.
    public var key: String
    public var format: Format
    /// Index into `LibraryImportPlan.sources`.
    public var source: Int
    /// Inside a ZIP: the entry path (or the expanded folder's path prefix). Inside a folder: the path relative to
    /// it. A picked file itself: "".
    public var path: String
    /// Folder names under the destination (sanitized when created).
    public var folder: [String]
    /// The file name without its extension: shown in the report, used as the PDF notebook's title.
    public var name: String
    /// Uncompressed bytes, for the free-space check.
    public var size: UInt64

    public init(key: String, format: Format, source: Int, path: String, folder: [String], name: String, size: UInt64) {
        self.key = key
        self.format = format
        self.source = source
        self.path = path
        self.folder = folder
        self.name = name
        self.size = size
    }
}

/// The notebooks a set of picked URLs holds, in import order.
public struct LibraryImportPlan: Sendable {
    public struct Source: Sendable {
        public var url: URL
        public var kind: ImportSourceKind

        public init(url: URL, kind: ImportSourceKind) {
            self.url = url
            self.kind = kind
        }
    }

    public var sources: [Source]
    public var items: [LibraryImportItem]
    /// Sources (or parts of a folder) that hold nothing importable, with the reason.
    public var refused: [LibraryImportReport.Refusal]

    /// Nib backups among the sources (the app restores them instead).
    public var nibBackups: [URL] { sources.filter { $0.kind == .nibBackup }.map(\.url) }
    public var totalBytes: UInt64 { items.reduce(0) { $0 + $1.size } }

    public init(sources: [Source], items: [LibraryImportItem], refused: [LibraryImportReport.Refusal]) {
        self.sources = sources
        self.items = items
        self.refused = refused
    }
}

// MARK: Report

/// What a library import did, per run and per notebook. Kept in the run journal, shown by
/// the app's report sheet. Notebook names are the user's own file names; logs print counts only.
public struct LibraryImportReport: Codable, Sendable, Equatable {
    public struct Refusal: Codable, Sendable, Equatable, Hashable {
        public var name: String
        public var reason: String
        public init(name: String, reason: String) {
            self.name = name
            self.reason = reason
        }
    }

    public struct Notebook: Codable, Sendable, Equatable, Identifiable {
        public enum Status: String, Codable, Sendable {
            case imported
            /// Changed since the last import: added next to the old one as "<name> (updated <date>)".
            case updatedCopy
            /// Same file as a notebook imported before (same SHA-256): nothing written.
            case skippedUnchanged
            /// The importer refused it (newer format, damaged, locked, ...): `reason` says why.
            case refused
        }

        public var id: String { key }
        public var key: String
        public var name: String
        /// Folder path in the source ("" at the destination's top).
        public var folder: String
        public var status: Status
        public var reason: String?
        public var pages = 0
        public var strokes = 0
        /// Content not carried into Nib, by kind (the phase 1 report's `dropped` and `notMapped` tables).
        public var lost: [String: Int] = [:]
        /// Pages (1-based) whose ink Nib placed itself (strokes of a missing container, stacked): "Worth a look".
        public var pagesToCheck: [Int]?
        /// The new notebook, relative to the library's Documents folder.
        /// The new notebook (or, when skipped as unchanged, the notebook already in the library), relative to the
        /// library's Documents folder.
        public var notebookPath: String?
        public var seconds = 0.0
        /// The source file's SHA-256 and the notebook's id in the source, for a resumed run (notebooks this run imported are not
        /// "earlier runs" for the skip rule).
        public var sha256: String?
        public var documentId: String?

        public init(key: String, name: String, folder: String, status: Status, reason: String? = nil) {
            self.key = key
            self.name = name
            self.folder = folder
            self.status = status
            self.reason = reason
        }
    }

    public enum Stop: Codable, Sendable, Equatable {
        case cancelled
        case outOfSpace(needed: Int64, available: Int64)
    }

    public var startedAt: Date
    public var finishedAt: Date?
    /// Notebooks the plan held.
    public var total = 0
    public var notebooks: [Notebook] = []
    public var refused: [Refusal] = []
    public var stop: Stop?
    /// Folders given their icon or colour from the source, and styles that named a folder not
    /// in the import or an icon or colour Nib has no match for. Nil when the source carried no folder styles.
    public var foldersStyled: Int?
    public var folderStylesNotMapped: Int?

    public init(startedAt: Date) { self.startedAt = startedAt }

    public var imported: [Notebook] { notebooks.filter { $0.status == .imported || $0.status == .updatedCopy } }
    public var skipped: [Notebook] { notebooks.filter { $0.status == .skippedUnchanged } }
    public var refusedNotebooks: [Notebook] { notebooks.filter { $0.status == .refused } }
    public var pagesImported: Int { imported.reduce(0) { $0 + $1.pages } }
    /// Planned notebooks not reached (cancel, out of space).
    public var notAttempted: Int { max(0, total - notebooks.count) }

    /// Lost content over every notebook, by kind.
    public var lostTotals: [String: Int] {
        notebooks.reduce(into: [:]) { acc, n in for (k, v) in n.lost { acc[k, default: 0] += v } }
    }

    /// Plain words for a lost-content kind and count ("3 text boxes").
    public static func describe(_ kind: String, _ count: Int) -> String {
        let (one, many): (String, String) = switch kind {
        case "shape.textBox", "text.richText": ("text box", "text boxes")
        case "shape.shape", "shape.damaged": ("shape", "shapes")
        case "outline.entry": ("outline entry", "outline entries")
        case "page.rotation": ("page rotation", "page rotations")
        case "page.damaged": ("damaged page", "damaged pages")
        case "paper.notPDF": ("page background", "page backgrounds")
        case "stroke.eraserMasks": ("partly erased stroke (kept whole)", "partly erased strokes (kept whole)")
        case "stroke.stackScaledToFit":
            ("of them scaled down to fit the page", "of them scaled down to fit the page")
        case "stroke.containerMissingStacked":
            ("stroke from a box the backup leaves out (placed by Betternotes)", "strokes from boxes the backup leaves out (placed by Betternotes)")
        case "stroke.lineStyle": ("dashed stroke (drawn solid)", "dashed strokes (drawn solid)")
        case "studySet.pageSide", "studySet.sideType":
            ("study card side that is not text (left empty)", "study card sides that are not text (left empty)")
        case "whiteboard.objectAboveInk":
            ("whiteboard object that was over the ink (now under it)", "whiteboard objects that were over the ink (now under it)")
        case "whiteboard.pageLink": ("link to a page on a whiteboard", "links to pages on a whiteboard")
        case "whiteboard.paper": ("whiteboard page background", "whiteboard page backgrounds")
        case "whiteboard.backgroundKind": ("whiteboard background (shown as Dot Grid)", "whiteboard backgrounds (shown as Dot Grid)")
        case "whiteboard.audio": ("audio recording on a whiteboard", "audio recordings on whiteboards")
        case "whiteboard.audioLink": ("audio link on a whiteboard", "audio links on whiteboards")
        case "whiteboard.strokeOrder":
            ("pair of whiteboard strokes drawn in the other order", "pairs of whiteboard strokes drawn in the other order")
        case "whiteboard.favourite": ("favourite mark on a whiteboard", "favourite marks on whiteboards")
        case "whiteboard.outline": ("whiteboard outline entry", "whiteboard outline entries")
        case "math.asSource": ("math item (shown as its LaTeX source)", "math items (shown as their LaTeX source)")
        case "math.noSource", "math.noFrame": ("math item that could not be read", "math items that could not be read")
        case "participant.otherLayer":
            ("item from another participant", "items from other participants")
        case "page.pointBudget", "stroke.tooManyPoints": ("very long stroke", "very long strokes")
        case "audio.attachmentMissing", "audio.attachmentDamaged", "audio.unknownFormat", "audio.noAudio":
            ("audio recording", "audio recordings")
        // Typed text documents: the text always comes across; these are looks Nib has no place for.
        case "nexus.listStart": ("numbered list start (numbered from 1)", "numbered list starts (numbered from 1)")
        case "nexus.listStyle": ("list marker style", "list marker styles")
        case "nexus.marginLeft", "nexus.paragraphIndent": ("indented paragraph", "indented paragraphs")
        case "nexus.colSizes": ("table column width", "table column widths")
        case "nexus.tableHeader": ("table header row (shown as a plain row)", "table header rows (shown as plain rows)")
        case "nexus.cellFormat": ("formatted table cell (shown plain)", "formatted table cells (shown plain)")
        case "nexus.format": ("text style", "text styles")
        case "nexus.blockType": ("paragraph style", "paragraph styles")
        case "nexus.embed", "nexus.other": ("embedded item in a text document", "embedded items in text documents")
        case "nexus.pageItem": ("item on a text document's page", "items on text documents' pages")
        case "nexus.unresolved": ("piece of typed text that could not be placed", "pieces of typed text that could not be placed")
        case "item.nexus.damaged", "item.nexus.missing":
            ("text document whose text could not be read", "text documents whose text could not be read")
        case "item.nexus": ("typed text item", "typed text items")
        default:
            if kind.hasPrefix("item.image") { ("image", "images") }
            else if kind.hasPrefix("nexus.") { ("text document detail", "text document details") }
            else if kind.hasPrefix("stroke.") { ("stroke that could not be read", "strokes that could not be read") }
            else if kind.hasPrefix("item.") { ("item of an unsupported kind", "items of unsupported kinds") }
            else { ("other item", "other items") }
        }
        return "\(count) \(count == 1 ? one : many)"
    }
}

// MARK: Progress and journal

public struct LibraryImportProgress: Sendable, Equatable {
    /// Notebooks finished in this run, whatever the outcome (resumed runs count the earlier ones too).
    public var notebooksDone = 0
    public var notebooksTotal = 0
    /// Pages written in this run so far, including the current notebook's.
    public var pagesWritten = 0
    /// The notebook being imported (its file name) and its page progress.
    public var currentName: String?
    public var currentPage = 0
    public var currentPages = 0

    public init() {}

    /// 0...1, notebooks with the current one's pages as a part.
    public var fraction: Double {
        guard notebooksTotal > 0 else { return 0 }
        let part = currentPages > 0 ? Double(currentPage) / Double(currentPages) : 0
        return min(1, (Double(notebooksDone) + part) / Double(notebooksTotal))
    }
}

/// Written after every notebook, so a killed run resumes from the next one. Removed when a run ends normally
/// (finished, cancelled or out of space; importing again then skips what is already in).
public struct LibraryImportJournal: Codable, Sendable {
    public var version = 1
    public var runID = UUID()
    /// Paths of the sources at the start (for display); the app keeps bookmarks in `appData`.
    public var sourcePaths: [String]
    /// Destination folder, relative to the library's Documents folder ("" is the top).
    public var destination: String
    public var report: LibraryImportReport
    /// The app's own resume data (security-scoped bookmarks of the sources, ...).
    public var appData: Data?
    /// The notebook being moved into the library, written right before the move. A resumed run that finds it
    /// there (same path, same manifest id) counts it as imported: a kill between the move and the notebook's
    /// report entry neither loses it nor makes it look like an earlier run's notebook.
    public var pending: PendingMove?

    public struct PendingMove: Codable, Sendable, Equatable {
        public var key: String
        /// The target, relative to the library's Documents folder.
        public var path: String
        public var notebookID: String
        public var status: LibraryImportReport.Notebook.Status
        public var sha256: String
        public var documentId: String?
        public init(key: String, path: String, notebookID: String, status: LibraryImportReport.Notebook.Status,
                    sha256: String, documentId: String?) {
            self.key = key
            self.path = path
            self.notebookID = notebookID
            self.status = status
            self.sha256 = sha256
            self.documentId = documentId
        }
    }

    public init(sourcePaths: [String], destination: String, report: LibraryImportReport, appData: Data? = nil) {
        self.sourcePaths = sourcePaths
        self.destination = destination
        self.report = report
        self.appData = appData
    }

    public static func load(_ url: URL) -> LibraryImportJournal? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LibraryImportJournal.self, from: data)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
