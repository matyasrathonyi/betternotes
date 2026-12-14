import CryptoKit
import Foundation
import NibFormat

/// The system's search (Spotlight on iPhone, iPad and Mac), the part without Core Spotlight: what a library item
/// puts into the system index, how a result names the place it opens, and which items need writing again.
/// `App/System/SpotlightIndex.swift` feeds it the library and hands the records to Core Spotlight.
///
/// Text comes from the library search's own index (`LibrarySearchEngine.systemIndex`): typed text, outline titles,
/// PDF text and the handwriting the app recognises, cached and shared with library search, so nothing is read or
/// recognised twice. The index is derived data: it can always be deleted and rebuilt.
public enum SystemSearch {
    /// Bump when what goes into a record changes: the app then empties its Spotlight domain and writes it again.
    public static let version = 1
    /// Text of one record is cut here (Spotlight keeps what it is given; a 900-page PDF stays cheap to write).
    public static let maxRecordText = 60_000
    /// Pages of one notebook that get their own record; later pages are found through the notebook's record.
    public static let maxPageRecords = 2_000
    /// The excerpt shown under a page result.
    public static let excerptLength = 160

    public enum Kind: String, Sendable, Codable, CaseIterable {
        case notebook, whiteboard, document, markdown, studySet
    }

    /// A library item as the system index sees it.
    public struct Item: Sendable, Hashable {
        /// Stable identity: the manifest id of a package, `md:<library path>` of a Markdown note.
        public var key: String
        public var url: URL
        public var kind: Kind
        public var title: String
        /// Library-relative folder ("" at the top).
        public var folder: String
        public var modified: Date?
        /// The item's files are on this device (not an iCloud placeholder), so its text can be read.
        public var readable: Bool

        public init(key: String, url: URL, kind: Kind, title: String, folder: String, modified: Date?, readable: Bool) {
            self.key = key
            self.url = url
            self.kind = kind
            self.title = title
            self.folder = folder
            self.modified = modified
            self.readable = readable
        }

        /// The key of a Markdown note at library path `path`.
        public static func markdownKey(path: String) -> String { "md:" + path }
    }

    /// What a result opens: an item, or one page (a notebook page, a whiteboard's board) of it.
    public enum Target: Sendable, Hashable {
        case item(key: String)
        case page(key: String, page: PageID)

        public var key: String {
            switch self {
            case .item(let key), .page(let key, _): key
            }
        }

        public var page: PageID? {
            if case .page(_, let page) = self { return page }
            return nil
        }

        /// The record's unique identifier: `i:<key>` or `p:<page>:<key>`.
        public var identifier: String {
            switch self {
            case .item(let key): "i:" + key
            case .page(let key, let page): "p:\(page.rawValue):" + key
            }
        }

        /// The target of a record identifier. A bare string (titles-only records of builds before this one) is a
        /// manifest id. Nil for an empty or malformed identifier.
        public init?(identifier: String) {
            if identifier.hasPrefix("i:") {
                let key = String(identifier.dropFirst(2))
                guard !key.isEmpty else { return nil }
                self = .item(key: key)
            } else if identifier.hasPrefix("p:") {
                let rest = identifier.dropFirst(2)
                guard let colon = rest.firstIndex(of: ":") else { return nil }
                let page = String(rest[..<colon]), key = String(rest[rest.index(after: colon)...])
                guard !page.isEmpty, !key.isEmpty else { return nil }
                self = .page(key: key, page: PageID(page))
            } else {
                guard !identifier.isEmpty, !identifier.contains(":") else { return nil }
                self = .item(key: identifier)
            }
        }

        /// A page id that can go into an identifier (no separator in it).
        static func canName(_ page: PageID) -> Bool { !page.rawValue.isEmpty && !page.rawValue.contains(":") }
    }

    /// One entry for the system index.
    public struct Record: Sendable, Hashable {
        public var target: Target
        /// The item's domain (`SystemSearch.domain`): removing it removes every record of the item.
        public var domain: String
        public var title: String
        /// Shown under the title: the folder, or an excerpt of the page.
        public var subtitle: String
        /// For a page: the item it belongs to (Spotlight's container title).
        public var container: String?
        /// The searchable text.
        public var text: String?
        public var modified: Date?
        public var kind: Kind

        public var identifier: String { target.identifier }
    }

    // MARK: Domains

    /// The domain of one item under `base`: the base and a hash of the key (no titles or paths in it).
    public static func domain(of key: String, base: String) -> String {
        base + "." + hashedKey(key)
    }

    /// 32 hex digits of SHA-256 of the key.
    public static func hashedKey(_ key: String) -> String {
        String(NotebookIndexer.hex(SHA256.hash(data: Data(key.utf8))).prefix(32))
    }

    // MARK: Records

    /// The records of one item. `index` nil (not on this device, or its text could not be read): the title only.
    /// `inkAndPDF` false leaves handwriting and PDF text out (Settings, "Index PDF and Handwritten Notes" off).
    ///
    /// A notebook: one record for the notebook (title and outline), and one per page that has text, so a result
    /// opens that page. A whiteboard with several boards: one record per board with text. Documents, Markdown notes,
    /// study sets and single-board whiteboards: one record with all their text.
    public static func records(for item: Item, index: NotebookIndex?, inkAndPDF: Bool, base: String) -> [Record] {
        let domain = domain(of: item.key, base: base)
        let folder = item.folder.split(separator: "/").joined(separator: " / ")
        var main = Record(target: .item(key: item.key), domain: domain, title: item.title,
                          subtitle: folder.isEmpty ? "Betternotes" : "Betternotes \u{2013} \(folder)", container: nil,
                          text: nil, modified: item.modified, kind: item.kind)
        guard let index else { return [main] }
        let entries = index.entries.filter { e in
            e.source != .title && (inkAndPDF || (e.source != .handwriting && e.source != .pdf))
        }
        let perPage = item.kind == .notebook || (item.kind == .whiteboard && index.pages.count > 1)
        guard perPage else {
            main.text = joined(entries.map(\.text))
            return [main]
        }
        // Outline titles stay on the notebook's own record; the rest goes to its page.
        main.text = joined(entries.filter { $0.source == .outline }.map(\.text))
        var byPage: [PageID: [String]] = [:]
        for e in entries where e.source != .outline {
            if let page = e.pageId { byPage[page, default: []].append(e.text) }
        }
        var out = [main]
        var overflow: [String] = []
        for (n, page) in index.pages.enumerated() {
            guard let texts = byPage[page.id], let text = joined(texts) else { continue }
            guard out.count <= maxPageRecords, Target.canName(page.id) else {
                overflow.append(text)
                continue
            }
            let name = item.kind == .whiteboard ? "Board \(n + 1)" : "Page \(n + 1)"
            out.append(Record(target: .page(key: item.key, page: page.id), domain: domain, title: name,
                              subtitle: excerpt(text), container: item.title, text: text, modified: item.modified,
                              kind: item.kind))
        }
        if !overflow.isEmpty { out[0].text = joined([out[0].text ?? ""] + overflow) }
        return out
    }

    /// Non-empty texts joined by line breaks and cut to `maxRecordText`; nil when there is no text.
    static func joined(_ texts: [String]) -> String? {
        var out = ""
        for t in texts {
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if !out.isEmpty { out += "\n" }
            out += trimmed
            if out.count >= maxRecordText { return String(out.prefix(maxRecordText)) }
        }
        return out.isEmpty ? nil : out
    }

    /// The start of a page's text on one line.
    static func excerpt(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        var out = ""
        for w in words {
            if out.count + w.count + 1 > excerptLength {
                return (out.isEmpty ? String(w.prefix(excerptLength)) : out) + "\u{2026}"
            }
            out += out.isEmpty ? String(w) : " " + w
        }
        return out
    }

    // MARK: What changed

    /// What the system index holds, kept on the device next to the app's other caches: per item (by hashed key) a
    /// hash of what was indexed. No titles, paths or text.
    public struct State: Codable, Sendable, Equatable {
        public var version: Int
        /// The index and library this state describes (another library, or a test library, starts over).
        public var identity: String
        public var items: [String: String]

        public init(identity: String, items: [String: String] = [:]) {
            version = SystemSearch.version
            self.identity = identity
            self.items = items
        }

        public static func load(_ url: URL) -> State? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(State.self, from: data)
        }

        public func save(to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        }
    }

    /// The mark of one item: everything a record depends on, as `<meta>.<content>` (two hashes): the meta part covers
    /// kind, title, folder and date, the content part the package's change mark (`LibrarySearchEngine.changeMark`,
    /// nil when the item is not readable) and whether handwriting and PDF text go in.
    public static func mark(of item: Item, changeMark: String?, inkAndPDF: Bool) -> String {
        let meta = ["v\(version)", item.kind.rawValue, item.title, item.folder,
                    String(item.modified?.timeIntervalSinceReferenceDate ?? -1)]
        let content = [changeMark ?? "title-only", inkAndPDF ? "ink" : "no-ink"]
        func hash(_ parts: [String]) -> String {
            String(NotebookIndexer.hex(SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))).prefix(32))
        }
        return hash(meta) + "." + hash(content)
    }

    static func metaPart(_ mark: String) -> Substring { mark.prefix { $0 != "." } }

    /// The work to bring the system index from `stored` to the library.
    public struct Plan: Sendable, Equatable {
        /// Start over: no state, another version, or another index or library. Everything in the base domain is
        /// removed first.
        public var rebuild: Bool
        /// Hashed keys of items to remove (deleted, trashed, locked, no longer in the library).
        public var removed: [String]
        /// Items to write again, in the order given (the caller puts what matters most first).
        public var changed: [Item]
        /// The marks to store once the changed items are written.
        public var marks: [String: String]

        public var isEmpty: Bool { !rebuild && removed.isEmpty && changed.isEmpty }
    }

    /// Plans the work. `marks` holds each current item's mark (`mark(of:)`). An unreadable item (an iCloud
    /// placeholder, or one open in an editor) that is already in the index keeps its records while its title,
    /// folder and date are unchanged: they were read when it was here, and an eviction does not change the note.
    /// Renamed or moved meanwhile, it is written again with its new title only. The identity should name whether
    /// handwriting and PDF text go in, so turning that off rewrites everything, kept items included.
    public static func plan(items: [Item], marks: [String: String], stored: State?, identity: String) -> Plan {
        let rebuild = stored == nil || stored?.version != version || stored?.identity != identity
        let old = rebuild ? [:] : stored?.items ?? [:]
        var now: [String: String] = [:]
        var changed: [Item] = []
        for item in items {
            let hashed = hashedKey(item.key)
            guard now[hashed] == nil, let mark = marks[item.key] else { continue }
            if !item.readable, let kept = old[hashed], metaPart(kept) == metaPart(mark) {
                now[hashed] = kept
                continue
            }
            now[hashed] = mark
            if old[hashed] != mark { changed.append(item) }
        }
        let removed = old.keys.filter { now[$0] == nil }.sorted()
        return Plan(rebuild: rebuild, removed: removed, changed: changed, marks: now)
    }

    /// `items` in groups of `size`, for writing a few at a time.
    public static func batches<T>(_ items: [T], size: Int) -> [[T]] {
        let size = max(1, size)
        return stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }
}
