import CryptoKit
import Foundation
import Synchronization
import NibFormat

/// Library-wide search. Keeps one index per notebook: in memory while the app runs, and on disk in
/// `cacheDirectory/<notebookID>.json` (Application Support, never inside the synced package).
/// Indexes are built lazily, off the main thread, the first time a search needs them, and rebuilt
/// when the notebook's fingerprint changes.
public actor LibrarySearchEngine {
    public let cacheDirectory: URL
    public let handwriting: any HandwritingTextProvider
    /// Notebooks indexed at the same time.
    public let maxConcurrentBuilds: Int

    /// Cheap change check: modification dates of the files and folders the index depends on.
    struct Stamp: Sendable, Hashable {
        var dates: [Double]
    }

    struct Loaded: Sendable {
        var stamp: Stamp
        /// When the stamp was last checked against the disk.
        var checkedAt: ContinuousClock.Instant = .now
        var index: NotebookIndex
        var prepared: [(entry: IndexEntry, folded: FoldedText)]
        /// Page position by id.
        var pageIndex: [PageID: Int]
    }

    private var memory: [URL: Loaded] = [:]
    /// Keystrokes within this window reuse an index without re-reading its package's dates, so a
    /// query typed over 500 notebooks does not stat 2,000 paths per key.
    /// `libraryChanged()` ends the window early.
    public let stampReuse: Duration
    /// PDF page texts by asset hash, shared by every notebook (`PDFTextCache`).
    public var pdfTextDirectory: URL { cacheDirectory.appending(path: "pdf-text", directoryHint: .isDirectory) }
    private var inflight: [URL: Task<Loaded, any Error>] = [:]

    /// What happened on the last load of each notebook, for tests.
    public enum LoadKind: Sendable, Equatable { case memory, disk, built }
    public private(set) var lastLoad: [URL: LoadKind] = [:]

    public init(cacheDirectory: URL, handwriting: any HandwritingTextProvider = NoHandwritingText(),
                maxConcurrentBuilds: Int = 3, stampReuse: Duration = .seconds(2)) {
        self.cacheDirectory = cacheDirectory
        self.stampReuse = stampReuse
        self.handwriting = handwriting
        self.maxConcurrentBuilds = max(1, maxConcurrentBuilds)
    }

    // MARK: Search

    /// Searches page contents (outline titles, text boxes, PDF text, handwriting) of `packages`.
    /// Returns the notebooks with at least one page hit or a title match, most hits first.
    /// Notebooks that cannot be read are skipped.
    public func search(_ query: SearchQuery, in packages: [URL]) async -> [NotebookSearchResult] {
        guard !query.isEmpty else { return [] }
        let unique = Array(Set(packages.map(\.standardizedFileURL)))
        var results: [NotebookSearchResult] = []
        await withTaskGroup(of: NotebookSearchResult?.self) { group in
            var next = 0
            func addNext() {
                guard next < unique.count else { return }
                let url = unique[next]
                next += 1
                group.addTask {
                    guard !Task.isCancelled, let loaded = try? await self.loaded(url) else { return nil }
                    return Self.match(query, in: loaded, url: url)
                }
            }
            for _ in 0..<maxConcurrentBuilds { addNext() }
            for await result in group {
                if let result { results.append(result) }
                addNext()
            }
        }
        return results.sorted { a, b in
            if a.hits.count != b.hits.count { return a.hits.count > b.hits.count }
            let order = a.title.localizedStandardCompare(b.title)
            if order != .orderedSame { return order == .orderedAscending }
            return a.url.path < b.url.path
        }
    }

    static func match(_ query: SearchQuery, in loaded: Loaded, url: URL) -> NotebookSearchResult? {
        var titleMatch: Snippet?
        var hits: [SearchHit] = []
        for (entry, folded) in loaded.prepared {
            guard let ranges = query.ranges(in: folded) else { continue }
            if entry.source == .title {
                titleMatch = Snippet(text: entry.text, highlights: ranges)
                continue
            }
            guard query.searchesContent, let pageId = entry.pageId, let index = loaded.pageIndex[pageId] else { continue }
            hits.append(SearchHit(notebookId: loaded.index.notebookId, pageId: pageId, pageIndex: index,
                                  page: loaded.index.pages[index], source: entry.source, itemId: entry.itemId,
                                  snippet: Snippet.around(ranges, in: entry.text)))
        }
        guard titleMatch != nil || !hits.isEmpty else { return nil }
        hits.sort { a, b in
            if a.pageIndex != b.pageIndex { return a.pageIndex < b.pageIndex }
            return a.source.rank < b.source.rank
        }
        return NotebookSearchResult(url: url, notebookId: loaded.index.notebookId, title: loaded.index.title,
                                    titleMatch: titleMatch, hits: hits)
    }

    // MARK: Index loading

    /// The current index of a notebook: from memory when nothing changed, else from the disk cache
    /// when the fingerprint matches, else built and written to the cache.
    public func index(for package: URL) async throws -> NotebookIndex {
        try await loaded(package.standardizedFileURL).index
    }

    /// The current index of a package for the system index (Spotlight, `SystemSearch`), without keeping it in memory:
    /// a library swept for Spotlight would otherwise hold every notebook's text for the rest of the run. Uses the
    /// in-memory index when one is current and the disk cache when it matches; a build is written to the disk cache,
    /// so library search gets it too. With `handwriting` false nothing is recognised and nothing is cached (the
    /// index then differs from library search's).
    public func systemIndex(for package: URL, handwriting: Bool = true) async throws -> NotebookIndex {
        let url = package.standardizedFileURL
        let provider: any HandwritingTextProvider = handwriting ? self.handwriting : NoHandwritingText()
        let stamp = Self.stamp(url, readsInk: provider.readsInk)
        if handwriting, let m = memory[url], m.stamp == stamp { return m.index }
        if handwriting, let running = inflight[url] { return try await running.value.index }
        let directory = cacheDirectory, pdfText = pdfTextDirectory
        return try await Task.detached(priority: .utility) { () throws -> NotebookIndex in
            if !handwriting {
                if NibFormat.isMarkdown(url) { return MarkdownIndexer.build(url, data: try MarkdownIndexer.read(url)) }
                let inputs = try NotebookIndexer.readInputs(url, readsInk: false)
                return await NotebookIndexer.build(url, inputs: inputs,
                                                   fingerprint: NotebookIndexer.fingerprint(inputs, handwriting: provider),
                                                   handwriting: provider,
                                                   pdfTextCache: PackageFiles.isLocked(url) ? nil : pdfText)
            }
            return try await Self.load(url, stamp: stamp, previous: nil, cacheDirectory: directory, handwriting: provider,
                                       pdfTextCache: pdfText).0.index
        }.value
    }

    /// Builds or loads the indexes of `packages` ahead of a search.
    public func warm(_ packages: [URL]) async {
        let unique = Array(Set(packages.map(\.standardizedFileURL)))
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func addNext() {
                guard next < unique.count else { return }
                let url = unique[next]
                next += 1
                group.addTask { _ = try? await self.loaded(url) }
            }
            for _ in 0..<maxConcurrentBuilds { addNext() }
            for await _ in group { addNext() }
        }
    }

    func loaded(_ url: URL) async throws -> Loaded {
        if let m = memory[url], ContinuousClock.now - m.checkedAt < stampReuse {
            lastLoad[url] = .memory
            return m
        }
        let stamp = Self.stamp(url, readsInk: handwriting.readsInk)
        if var m = memory[url], m.stamp == stamp {
            m.checkedAt = .now
            memory[url] = m
            lastLoad[url] = .memory
            return m
        }
        if let running = inflight[url] { return try await running.value }
        let previous = memory[url]
        let directory = cacheDirectory
        let provider = handwriting
        let pdfText = pdfTextDirectory
        let task = Task.detached(priority: .utility) { () throws -> (Loaded, LoadKind) in
            try await Self.load(url, stamp: stamp, previous: previous, cacheDirectory: directory, handwriting: provider,
                                pdfTextCache: pdfText)
        }
        let wrapped = Task { try await task.value.0 }
        inflight[url] = wrapped
        defer { inflight[url] = nil }
        let (result, kind) = try await task.value
        memory[url] = result
        lastLoad[url] = kind
        return result
    }

    static func load(_ url: URL, stamp: Stamp, previous: Loaded?, cacheDirectory: URL,
                     handwriting: any HandwritingTextProvider, pdfTextCache: URL? = nil) async throws -> (Loaded, LoadKind) {
        // A Markdown note: its lines, from the file (`MarkdownIndexer`); no manifest and no cache file.
        if NibFormat.isMarkdown(url) {
            let index = MarkdownIndexer.build(url, data: try MarkdownIndexer.read(url))
            if var previous, previous.index.fingerprint == index.fingerprint {
                previous.stamp = stamp
                return (previous, .memory)
            }
            return (prepare(index, stamp: stamp), .built)
        }
        let inputs = try NotebookIndexer.readInputs(url, readsInk: handwriting.readsInk)
        let fingerprint = NotebookIndexer.fingerprint(inputs, handwriting: handwriting)
        if var previous, previous.index.fingerprint == fingerprint {
            previous.stamp = stamp
            return (previous, .memory)
        }
        // A locked notebook's index lives in memory only (document lock).
        let locked = PackageFiles.isLocked(url)
        let file = cacheFile(for: inputs.manifest.id, in: cacheDirectory)
        if !locked, let data = try? Data(contentsOf: file),
           let cached = try? JSONDecoder().decode(NotebookIndex.self, from: data),
           cached.schema == NotebookIndex.schemaName, cached.version == NotebookIndex.currentVersion,
           cached.fingerprint == fingerprint {
            return (prepare(cached, stamp: stamp), .disk)
        }
        let index = await NotebookIndexer.build(url, inputs: inputs, fingerprint: fingerprint, handwriting: handwriting,
                                                pdfTextCache: pdfTextCache)
        if !locked { try? writeCache(index, to: file) }
        return (prepare(index, stamp: stamp), .built)
    }

    static func prepare(_ index: NotebookIndex, stamp: Stamp) -> Loaded {
        var pageIndex: [PageID: Int] = [:]
        for (i, p) in index.pages.enumerated() where pageIndex[p.id] == nil { pageIndex[p.id] = i }
        return Loaded(stamp: stamp, index: index,
                      prepared: index.entries.map { ($0, FoldedText($0.text)) }, pageIndex: pageIndex)
    }

    static func stamp(_ package: URL, readsInk: Bool) -> Stamp {
        if NibFormat.isMarkdown(package) {
            let attrs = try? FileManager.default.attributesOfItem(atPath: package.path)
            let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            return Stamp(dates: [date, Double((attrs?[.size] as? NSNumber)?.intValue ?? -1)])
        }
        // `text`: a text document's blocks.
        var paths = [NibFormat.manifestFileName, NibFormat.objectsFolder, NibFormat.assetsFolder, DocumentKind.textFolder,
                     DocumentKind.studySetFolder]
        if readsInk { paths.append(NibFormat.inkFolder) }
        let fm = FileManager.default
        // A whiteboard's tiles live one level down (`boards/<id>/objects`, `boards/<id>/ink`): their folders' dates too.
        let boards = package.appending(path: DocumentKind.whiteboardFolder, directoryHint: .isDirectory)
        for id in ((try? fm.contentsOfDirectory(atPath: boards.path)) ?? []).sorted() where !id.hasPrefix(".") {
            paths.append("\(BoardPaths.folder(id))/\(BoardPaths.objectsFolder)")
            if readsInk { paths.append("\(BoardPaths.folder(id))/\(BoardPaths.inkFolder)") }
        }
        return Stamp(dates: paths.map { path in
            let date = (try? fm.attributesOfItem(atPath: package.appending(path: path).path))?[.modificationDate] as? Date
            return date?.timeIntervalSince1970 ?? -1
        })
    }

    /// A cheap change mark of a package or Markdown note for the system index (`SystemSearch`): a hash of the dates
    /// the search index depends on. Equal marks mean the index need not be read again.
    public static func changeMark(_ package: URL, readsInk: Bool) -> String {
        let dates = stamp(package, readsInk: readsInk).dates.map { String($0) }.joined(separator: ",")
        return NotebookIndexer.hex(SHA256.hash(data: Data(dates.utf8)))
    }

    // MARK: Disk cache

    static func cacheFile(for notebookId: String, in directory: URL) -> URL {
        // Notebook ids are UUID strings; anything else is made file-name safe.
        let safe = notebookId.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return directory.appending(path: String(safe) + ".json")
    }

    static func writeCache(_ index: NotebookIndex, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(index).write(to: file, options: .atomic)
    }

    /// Deletes cached indexes of notebooks that are no longer in the library (or Recently Deleted)
    /// and forgets packages that are gone.
    public func pruneCache(keeping notebookIds: Set<String>) {
        let keep = Set(notebookIds.map { Self.cacheFile(for: $0, in: cacheDirectory).lastPathComponent })
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: cacheDirectory.path)) ?? []
        where !keep.contains(name) && name != pdfTextDirectory.lastPathComponent {
            try? fm.removeItem(at: cacheDirectory.appending(path: name))
        }
        memory = memory.filter { fm.fileExists(atPath: $0.key.path) }
    }

    /// Drops the in-memory indexes (the disk cache stays).
    public func clearMemory() {
        memory = [:]
    }

    /// The library changed (reload, a notebook closed or was imported): the next query re-checks
    /// every package's dates instead of reusing them for `stampReuse`.
    public func libraryChanged() {
        for key in memory.keys { memory[key]?.checkedAt = .now - stampReuse - .seconds(1) }
    }

    /// Builds or refreshes one notebook's index at background priority, for after a notebook closes
    /// or a PDF is imported, so the first search does not pay for it.
    public func indexInBackground(_ package: URL) {
        let url = package.standardizedFileURL
        memory[url]?.checkedAt = .now - stampReuse - .seconds(1)
        let runner = Self.backgroundRunner
        Task(priority: .background) {
            if let runner {
                await runner { _ = try? await self.loaded(url) }
            } else {
                _ = try? await self.loaded(url)
            }
        }
    }

    /// Runs background indexing work (not searches the user waits for). The app sets it to its
    /// `WorkScheduler`, so indexing yields to the pen, heat and Low Power Mode.
    public typealias BackgroundRunner = @Sendable (_ work: @escaping @Sendable () async -> Void) async -> Void
    private static let runnerBox = Mutex<BackgroundRunner?>(nil)
    public static var backgroundRunner: BackgroundRunner? {
        get { runnerBox.withLock { $0 } }
        set { runnerBox.withLock { $0 = newValue } }
    }
}
