import CryptoKit
import Foundation
import NibFormat
import PDFKit

/// Builds a notebook's `NotebookIndex` from its package. Reads only; never writes into the package.
public enum NotebookIndexer {
    /// The files an index is built from, read in one coordinated read.
    struct Inputs: Sendable {
        var manifest: Manifest
        var manifestData: Data
        /// Object files by page, for pages that have one.
        var objects: [PageID: Data]
        /// Package-relative asset path to its size, or nil when the file is not there (not downloaded).
        var assets: [String: Int?]
        /// Ink stamps (size and modification time) by page; only read when handwriting reads ink.
        var ink: [PageID: String]
        /// A text document's `text/document.json` (FORMAT.md section 11).
        var textDocument: Data? = nil
        /// A study set's `cards/set.json` (FORMAT.md section 13).
        var studySet: Data? = nil
        /// A whiteboard's boards (FORMAT.md section 10), by board id: its tile objects files and, when handwriting
        /// reads ink, its tile ink files with their stamps, both in tile order (row, then column).
        var boards: [String: BoardFiles] = [:]
    }

    /// The tile files of one board.
    struct BoardFiles: Sendable {
        var objects: [Data] = []
        /// Package-relative path and stamp (size and modification time) of each ink tile.
        var ink: [(path: String, stamp: String)] = []
    }

    public enum IndexError: Error, Equatable {
        /// `manifest.json` is missing or could not be decoded.
        case unreadableManifest
    }

    /// Reads the manifest, every page's objects file and the asset sizes. `.withoutChanges`: an open
    /// editor is not asked to save first (search must never trigger a save).
    static func readInputs(_ package: URL, readsInk: Bool) throws -> Inputs {
        var result: Result<Inputs, any Error> = .failure(IndexError.unreadableManifest)
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: package, options: .withoutChanges,
                                                         error: &coordinationError) { url in
            result = Result { try readUncoordinated(url, readsInk: readsInk) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    static func readUncoordinated(_ package: URL, readsInk: Bool) throws -> Inputs {
        let fm = FileManager.default
        guard let manifestData = try? PackageFiles.read(package.appending(path: NibFormat.manifestFileName)),
              let manifest = (try? NibJSON.decode(Manifest.self, from: manifestData))?.withCoverPage
        else { throw IndexError.unreadableManifest }
        var objects: [PageID: Data] = [:]
        var assets: [String: Int?] = [:]
        var ink: [PageID: String] = [:]
        for page in manifest.pages {
            // The manifest points at objects files that exist; the default path is read too, so a
            // file whose manifest entry was lost in a merge is still searched.
            for path in Set([page.objects, Page.objectsPath(for: page.id)].compactMap { $0 }) {
                if objects[page.id] == nil, let data = try? PackageFiles.read(package.appending(path: path)) {
                    objects[page.id] = data
                }
            }
            if page.paper.kind == .pdf, let asset = page.paper.asset, assets[asset] == nil {
                let attrs = try? fm.attributesOfItem(atPath: package.appending(path: asset).path)
                assets[asset] = (attrs?[.size] as? NSNumber)?.intValue
            }
            if readsInk {
                let attrs = try? fm.attributesOfItem(atPath: package.appending(path: page.ink).path)
                let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
                let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                ink[page.id] = "\(size)@\(date)"
            }
        }
        var inputs = Inputs(manifest: manifest, manifestData: manifestData, objects: objects, assets: assets, ink: ink)
        if manifest.kind == .textDocument {
            inputs.textDocument = (try? PackageFiles.read(package.appending(path: TextDocument.path)))
                ?? (try? PackageFiles.read(package.appending(path: TextDocument.previousPath)))
        }
        if manifest.kind == .studySet {
            inputs.studySet = (try? PackageFiles.read(package.appending(path: StudySet.path)))
                ?? (try? PackageFiles.read(package.appending(path: StudySet.previousPath)))
        }
        if manifest.kind == .whiteboard {
            // One preview page per board, whose id is the board id (FORMAT.md section 10).
            for page in manifest.pages {
                inputs.boards[page.id.rawValue] = readBoard(page.id.rawValue, in: package, readsInk: readsInk)
            }
        }
        return inputs
    }

    /// A board's tile files in tile order. Conflict copies and iCloud placeholders are skipped.
    static func readBoard(_ id: String, in package: URL, readsInk: Bool) -> BoardFiles {
        let fm = FileManager.default
        func tiles(_ sub: String, ext: String) -> [(name: String, url: URL)] {
            let dir = package.appending(path: BoardPaths.folder(id)).appending(path: sub, directoryHint: .isDirectory)
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            return names.compactMap { name -> (BoardTile, String)? in
                guard !name.hasPrefix("."), (name as NSString).pathExtension == ext,
                      let t = BoardPaths.tile(ofFile: name), !t.isConflict else { return nil }
                return (t.tile, name)
            }
            .sorted { ($0.0.y, $0.0.x) < ($1.0.y, $1.0.x) }
            .map { ($0.1, dir.appending(path: $0.1)) }
        }
        var files = BoardFiles()
        for tile in tiles(BoardPaths.objectsFolder, ext: "json") {
            if let data = try? PackageFiles.read(tile.url) { files.objects.append(data) }
        }
        if readsInk {
            for tile in tiles(BoardPaths.inkFolder, ext: NibFormat.boardInkExtension) {
                let attrs = try? fm.attributesOfItem(atPath: tile.url.path)
                let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
                let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                files.ink.append(("\(BoardPaths.folder(id))/\(BoardPaths.inkFolder)/\(tile.name)", "\(size)@\(date)"))
            }
        }
        return files
    }

    /// SHA-256 over everything the index is made from: index and extractor versions, the handwriting
    /// provider, the manifest bytes, each objects file's hash, each PDF asset's name (assets are
    /// content addressed and never modified) and whether it is present, and ink stamps when the
    /// handwriting provider reads ink.
    static func fingerprint(_ inputs: Inputs, handwriting: any HandwritingTextProvider) -> String {
        var h = SHA256()
        func add(_ s: String) { h.update(data: Data((s + "\n").utf8)) }
        add("index \(NotebookIndex.currentVersion)")
        add("handwriting \(handwriting.identifier)")
        add("manifest \(hex(SHA256.hash(data: inputs.manifestData)))")
        for page in inputs.manifest.pages {
            if let data = inputs.objects[page.id] { add("objects \(page.id.rawValue) \(hex(SHA256.hash(data: data)))") }
            if let stamp = inputs.ink[page.id] { add("ink \(page.id.rawValue) \(stamp)") }
        }
        if let text = inputs.textDocument { add("text \(hex(SHA256.hash(data: text)))") }
        if let cards = inputs.studySet { add("cards \(hex(SHA256.hash(data: cards)))") }
        for (id, board) in inputs.boards.sorted(by: { $0.key < $1.key }) {
            for data in board.objects { add("board \(id) objects \(hex(SHA256.hash(data: data)))") }
            for tile in board.ink { add("board \(id) ink \(tile.path) \(tile.stamp)") }
        }
        for (asset, size) in inputs.assets.sorted(by: { $0.key < $1.key }) {
            add("asset \(asset) \(size.map(String.init) ?? "missing")")
        }
        return hex(h.finalize())
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Builds the index from the inputs. PDF text comes from PDFKit (`PDFPage.string`).
    static func build(_ package: URL, inputs: Inputs, fingerprint: String,
                      handwriting: any HandwritingTextProvider, pdfTextCache: URL? = nil) async -> NotebookIndex {
        let manifest = inputs.manifest
        var entries: [IndexEntry] = [IndexEntry(source: .title, pageId: nil, text: manifest.title)]

        func outline(_ items: [OutlineEntry]) {
            for item in items {
                entries.append(IndexEntry(source: .outline, pageId: item.pageId, itemId: item.id, text: item.title))
                outline(item.children)
            }
        }
        outline(manifest.validOutline)

        var texts: [String: [String]?] = [:]
        for page in manifest.pages {
            if let data = inputs.objects[page.id], let objects = try? NibJSON.decode(PageObjects.self, from: data) {
                for layer in objects.layers {
                    for item in layer.sortedItems {
                        if case .text(let box) = item, !box.text.isEmpty {
                            entries.append(IndexEntry(source: .text, pageId: page.id, itemId: box.header.id, text: box.text))
                        }
                    }
                }
            }
            if let board = inputs.boards[page.id.rawValue] {
                // A whiteboard's board: typed text of its tiles, then its handwriting as one drawing.
                for data in board.objects {
                    guard let objects = try? NibJSON.decode(PageObjects.self, from: data) else { continue }
                    for layer in objects.layers {
                        entries += boardTextEntries(layer.sortedItems, board: page.id)
                    }
                }
                if handwriting.readsInk, !board.ink.isEmpty, !Task.isCancelled,
                   let text = await handwriting.recognizedBoardText(board: page.id,
                                                                    tiles: board.ink.map { package.appending(path: $0.path) }),
                   !text.isEmpty {
                    entries.append(IndexEntry(source: .handwriting, pageId: page.id, text: text))
                }
                continue
            }
            if handwriting.readsInk, !Task.isCancelled,
               let text = await handwriting.recognizedText(page: page.id, inkURL: package.appending(path: page.ink)),
               !text.isEmpty {
                entries.append(IndexEntry(source: .handwriting, pageId: page.id, text: text))
            }
            if page.paper.kind == .pdf, let asset = page.paper.asset, let index = page.paper.pageIndex,
               (inputs.assets[asset] ?? nil) != nil {
                if texts[asset] == nil {
                    texts[asset] = PDFTextCache.pageTexts(of: package.appending(path: asset),
                                                         cacheDirectory: PackageFiles.isLocked(package) ? nil : pdfTextCache)
                }
                if let all = texts[asset] ?? nil, all.indices.contains(index), case let text = all[index],
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    entries.append(IndexEntry(source: .pdf, pageId: page.id, text: text))
                }
            }
        }
        // A text document's blocks, one entry each, on its preview page.
        if let data = inputs.textDocument, let page = manifest.pages.first,
           let document = try? NibJSON.decode(TextDocument.self, from: data) {
            // The first block is the document title (searched with the manifest title); a later Title is text.
            for (i, block) in document.blocks.enumerated() where !(i == 0 && block.type == .title) {
                let text = block.plainText
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    entries.append(IndexEntry(source: .text, pageId: page.id, itemId: block.id, text: text))
                }
            }
        }
        // A study set's cards, one entry per card (front and back text), on its preview page.
        if let data = inputs.studySet, let page = manifest.pages.first,
           let set = try? NibJSON.decode(StudySet.self, from: data) {
            for card in set.cards where !card.plainText.isEmpty {
                entries.append(IndexEntry(source: .text, pageId: page.id, itemId: card.id, text: card.plainText))
            }
        }
        return NotebookIndex(notebookId: manifest.id, title: manifest.title, fingerprint: fingerprint,
                             pages: manifest.pages.map { IndexedPage(id: $0.id, size: $0.size, paper: $0.paper) },
                             entries: entries)
    }

    /// Searchable text on a board: text boxes and sticky notes, and shape labels (as the board's own search reads them,
    /// `BoardSearchController.textEntries`).
    public static func boardTextEntries(_ items: [PageItem], board: PageID) -> [IndexEntry] {
        var out: [IndexEntry] = []
        for item in items {
            switch item {
            case .text(let t) where !t.text.isEmpty:
                out.append(IndexEntry(source: .text, pageId: board, itemId: t.header.id, text: t.text))
            case .shape(let s):
                if let label = s.label, !label.text.isEmpty {
                    out.append(IndexEntry(source: .text, pageId: board, itemId: s.header.id, text: label.text))
                }
            default: break
            }
        }
        return out
    }

    static func openPDF(_ url: URL) -> PDFDocument? {
        let locked = PackageFiles.isLocked(url)
        guard let doc = locked ? (try? PackageFiles.read(url)).flatMap(PDFDocument.init(data:)) : PDFDocument(url: url)
        else { return nil }
        if doc.isLocked, !doc.unlock(withPassword: "") { return nil }
        return doc
    }

    /// Reads the package and builds its index (no cache). For tests and one-off use.
    public static func index(_ package: URL,
                             handwriting: any HandwritingTextProvider = NoHandwritingText()) async throws -> NotebookIndex {
        let inputs = try readInputs(package, readsInk: handwriting.readsInk)
        return await build(package, inputs: inputs, fingerprint: fingerprint(inputs, handwriting: handwriting),
                           handwriting: handwriting)
    }
}

/// The text of every page of an imported PDF, extracted once per PDF ever. Assets
/// are content-addressed (`assets/<sha256>.pdf`) and never modified, so the cache file
/// `<cacheDirectory>/<sha256>.json` stays valid through every edit of every notebook holding that PDF.
/// A cache, never the source of truth: delete it and the text is extracted again.
public enum PDFTextCache {
    struct File: Codable { var schema = "nib.pdf-text"; var version = 1; var pages: [String] }

    /// Page texts of the PDF at `url`; nil when it cannot be opened. With `cacheDirectory` nil
    /// nothing is cached (tests, one-off use).
    public static func pageTexts(of url: URL, cacheDirectory: URL?) -> [String]? {
        let stem = url.deletingPathExtension().lastPathComponent
        let cacheFile = cacheDirectory.flatMap { dir -> URL? in
            // Only content-addressed names are cached: 64 hex digits.
            stem.count == 64 && stem.allSatisfy(\.isHexDigit) ? dir.appending(path: stem + ".json") : nil
        }
        if let cacheFile, let data = try? Data(contentsOf: cacheFile),
           let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 {
            return file.pages
        }
        guard let doc = NotebookIndexer.openPDF(url) else { return nil }
        var pages: [String] = []
        pages.reserveCapacity(doc.pageCount)
        for i in 0..<doc.pageCount { pages.append(doc.page(at: i)?.string ?? "") }
        if let cacheFile {
            try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(File(pages: pages)).write(to: cacheFile, options: .atomic)
        }
        return pages
    }
}
