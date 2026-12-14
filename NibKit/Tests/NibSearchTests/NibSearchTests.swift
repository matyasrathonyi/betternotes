import Foundation
import NibFormat
@testable import NibSearch
import Testing

/// The highlighted parts of a snippet.
private func marked(_ s: Snippet) -> [String] {
    s.parts.filter(\.highlighted).map(\.text)
}

@Suite("Normalisation and matching")
struct MatchingTests {
    @Test func caseAndDiacriticInsensitive() throws {
        let m = try #require(SearchQuery("torekeny").match("TÖRÉKENY"))
        #expect(marked(m) == ["TÖRÉKENY"])
        #expect(SearchQuery("TÖRÉKENY").match("torekeny") != nil)
        // Hungarian double acute and long vowels.
        #expect(SearchQuery("oszi ur").match("Őszi ŰR kutatás") != nil)
        #expect(SearchQuery("kutatas").match("Őszi ŰR kutatás") != nil)
        #expect(SearchQuery("fuggvenytablazat").match("NÉGYJEGYŰ FÜGGVÉNYTÁBLÁZAT") != nil)
    }

    @Test func wordPrefixOnly() {
        #expect(SearchQuery("tore").match("TÖRÉKENY jegyzet") != nil)
        #expect(SearchQuery("jegy").match("TÖRÉKENY jegyzet") != nil)
        #expect(SearchQuery("ekeny").match("TÖRÉKENY jegyzet") == nil)
        #expect(SearchQuery("search").match("Nib Research Scratch") == nil)
    }

    @Test func everyWordMustMatchInAnyOrder() throws {
        let m = try #require(SearchQuery("research nib").match("Nib Research Scratch"))
        #expect(marked(m) == ["Nib", "Research"])
        #expect(SearchQuery("nib physics").match("Nib Research Scratch") == nil)
    }

    @Test func punctuationIsIgnoredInQueries() {
        #expect(SearchQuery("  ").isEmpty)
        #expect(SearchQuery("--").isEmpty)
        #expect(SearchQuery("kerti, napló!").match("Kerti napló") != nil)
    }

    @Test func compatibilityForms() {
        // PDF text often carries ligatures and full-width characters.
        #expect(SearchQuery("final").match("the \u{FB01}nal exam") != nil)
        #expect(SearchQuery("abc").match("\u{FF21}\u{FF22}\u{FF23}") != nil)
    }

    @Test func unspacedScriptsMatchInsideWords() {
        #expect(SearchQuery("字").match("漢字テスト") != nil)
        #expect(SearchQuery("テスト").match("漢字テスト") != nil)
    }

    @Test func rangesAreUTF16() throws {
        let text = "👩‍👩‍👧 Ünnep és ünnepély"
        let m = try #require(SearchQuery("unnep").match(text))
        #expect(marked(m) == ["Ünnep", "ünnep"])
        let ns = text as NSString
        #expect(ns.substring(with: NSRange(m.highlights[0])) == "Ünnep")
    }

    @Test func singleCharacterSearchesTitlesOnly() {
        #expect(!SearchQuery("t").searchesContent)
        #expect(SearchQuery("tö").searchesContent)
        #expect(SearchQuery("t").match("Kerti TÖRÉKENY") != nil)
    }

    @Test func snippetCutsAroundTheFirstMatch() {
        let filler = String(repeating: "lorem ipsum dolor ", count: 20)
        let text = filler + "A második\nvilágháború   kezdete " + filler
        let folded = FoldedText(text)
        let ranges = SearchQuery("vilaghaboru").ranges(in: folded)!
        let s = Snippet.around(ranges, in: text)
        #expect(s.text.hasPrefix("\u{2026}"))
        #expect(s.text.hasSuffix("\u{2026}"))
        #expect(s.text.contains("második világháború kezdete"))
        #expect(!s.text.contains("\n"))
        #expect(marked(s) == ["világháború"])
        #expect(s.text.count < 150)
    }

    @Test func snippetOfShortTextIsWhole() {
        let text = "Exam on Friday\nRead chapter 4"
        let s = Snippet.around(SearchQuery("chap").ranges(in: FoldedText(text))!, in: text)
        #expect(s.text == "Exam on Friday Read chapter 4")
        #expect(marked(s) == ["chap"])
    }
}

@Suite("Index building")
struct IndexTests {
    @Test func indexesTitleOutlineTextBoxesAndPDFText() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let pdf = try SearchFixture.makePDF([
            "Első oldal\nA reformkor Magyarországon",
            "Second page about photosynthesis",
            "Harmadik oldal: TÖRÉKENY üveg",
        ])
        let p1 = SearchFixture.PageSpec(textBoxes: ["Exam on Friday\nRead chapter 4"])
        let p2 = SearchFixture.PageSpec(paper: .pdf(asset: "", pageIndex: 0))
        let p3 = SearchFixture.PageSpec(paper: .pdf(asset: "", pageIndex: 1))
        let p4 = SearchFixture.PageSpec(paper: .pdf(asset: "", pageIndex: 2), textBoxes: ["Kérdések", "Answers"])
        let outline = [OutlineEntry(title: "Bevezetés", pageId: p1.id,
                                    children: [OutlineEntry(title: "Fotoszintézis", pageId: p3.id)]),
                       OutlineEntry(title: "Gone", pageId: PageID())]
        let (url, _) = try f.makeNotebook(title: "Kerti napló", pages: [p1, p2, p3, p4], outline: outline, pdf: pdf)

        let index = try await NotebookIndexer.index(url)
        #expect(index.title == "Kerti napló")
        #expect(index.pages.map(\.id) == [p1.id, p2.id, p3.id, p4.id])
        let by = Dictionary(grouping: index.entries, by: \.source)
        #expect(by[.title]?.map(\.text) == ["Kerti napló"])
        // The outline item whose page is gone is dropped.
        #expect(by[.outline]?.map(\.text) == ["Bevezetés", "Fotoszintézis"])
        #expect(by[.text]?.map(\.text) == ["Exam on Friday\nRead chapter 4", "Kérdések", "Answers"])
        let pdfEntries = try #require(by[.pdf])
        #expect(pdfEntries.map(\.pageId) == [p2.id, p3.id, p4.id])
        // PDFKit gives the accented text back.
        #expect(pdfEntries[0].text.contains("Magyarországon"))
        #expect(pdfEntries[2].text.contains("TÖRÉKENY"))
        #expect(by[.handwriting] == nil)
    }

    @Test func missingAssetIsSkippedNotFatal() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let page = SearchFixture.PageSpec(paper: .pdf(asset: "assets/0000.pdf", pageIndex: 0), textBoxes: ["still here"])
        let (url, _) = try f.makeNotebook(title: "No Asset", pages: [page])
        let index = try await NotebookIndexer.index(url)
        #expect(index.entries.map(\.source) == [.title, .text])
    }

    @Test func unreadableManifestThrows() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let (url, _) = try f.makeNotebook(title: "Broken", pages: [SearchFixture.PageSpec()])
        try Data("{not json".utf8).write(to: url.appending(path: "manifest.json"))
        await #expect(throws: NotebookIndexer.IndexError.unreadableManifest) {
            try await NotebookIndexer.index(url)
        }
    }
}

@Suite("Library search")
struct EngineTests {
    @Test func findsPageHitsAcrossNotebooksWithoutAccents() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let pdf = try SearchFixture.makePDF(["Bevezető", "A második világháború kezdete 1939", "Összefoglalás"])
        let pages = (0..<3).map { SearchFixture.PageSpec(paper: .pdf(asset: "", pageIndex: $0)) }
        let (history, _) = try f.makeNotebook(title: "TÖRÉKENY", pages: pages, pdf: pdf)
        let notes = SearchFixture.PageSpec(textBoxes: ["Világháború vázlat"])
        let (other, _) = try f.makeNotebook(title: "Jegyzetek", pages: [SearchFixture.PageSpec(), notes])
        let (unrelated, _) = try f.makeNotebook(title: "Kerti", pages: [SearchFixture.PageSpec(textBoxes: ["x + y"])])

        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        let results = await engine.search(SearchQuery("vilaghaboru"), in: [history, other, unrelated])
        #expect(results.map(\.title).sorted() == ["Jegyzetek", "TÖRÉKENY"])

        let h = try #require(results.first { $0.title == "TÖRÉKENY" })
        #expect(h.titleMatch == nil)
        #expect(h.hits.count == 1)
        #expect(h.hits[0].pageIndex == 1)
        #expect(h.hits[0].pageNumber == 2)
        #expect(h.hits[0].pageId == pages[1].id)
        #expect(h.hits[0].source == .pdf)
        #expect(marked(h.hits[0].snippet) == ["világháború"])
        #expect(h.hits[0].page.paper.kind == .pdf)

        let j = try #require(results.first { $0.title == "Jegyzetek" })
        #expect(j.hits.map(\.pageIndex) == [1])
        #expect(j.hits[0].source == .text)

        // Title match with highlight.
        let byTitle = await engine.search(SearchQuery("torekeny"), in: [history, other, unrelated])
        #expect(byTitle.map(\.title) == ["TÖRÉKENY"])
        #expect(byTitle[0].titleMatch.map(marked) == ["TÖRÉKENY"])
    }

    @Test func singleCharacterReturnsNoPageHits() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let (url, _) = try f.makeNotebook(title: "Mappa", pages: [SearchFixture.PageSpec(textBoxes: ["mátrix"])])
        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        let results = await engine.search(SearchQuery("m"), in: [url])
        #expect(results.count == 1)
        #expect(results[0].titleMatch != nil)
        #expect(results[0].hits.isEmpty)
        #expect(await engine.search(SearchQuery("ma"), in: [url])[0].hits.count == 1)
    }

    @Test func hitsAreInPageOrderOutlineFirst() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let a = SearchFixture.PageSpec(textBoxes: ["Cells overview"])
        let b = SearchFixture.PageSpec(textBoxes: ["More cells", "cell wall"])
        let (url, _) = try f.makeNotebook(title: "Biology", pages: [a, b],
                                          outline: [OutlineEntry(title: "Cells", pageId: b.id)])
        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        let r = try #require(await engine.search(SearchQuery("cell"), in: [url]).first)
        #expect(r.hits.map(\.pageIndex) == [0, 1, 1, 1])
        #expect(r.hits.map(\.source) == [.text, .outline, .text, .text])
    }

    @Test func unreadableNotebookIsSkipped() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let (good, _) = try f.makeNotebook(title: "Good", pages: [SearchFixture.PageSpec(textBoxes: ["needle"])])
        let (bad, _) = try f.makeNotebook(title: "Bad", pages: [SearchFixture.PageSpec(textBoxes: ["needle"])])
        try Data().write(to: bad.appending(path: "manifest.json"))
        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        let results = await engine.search(SearchQuery("needle"), in: [good, bad, f.library.appending(path: "Missing.nibnote")])
        #expect(results.map(\.title) == ["Good"])
    }
}

@Suite("Index cache")
struct CacheTests {
    private func listing(_ url: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        while let file = e?.nextObject() as? URL {
            if let data = try? Data(contentsOf: file) { out[file.path] = data }
        }
        return out
    }

    @Test func cachedOutsideThePackageAndReusedAcrossLaunches() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let pdf = try SearchFixture.makePDF(["Fotoszintézis és légzés"])
        let page = SearchFixture.PageSpec(paper: .pdf(asset: "", pageIndex: 0))
        let (url, manifest) = try f.makeNotebook(title: "Biológia", pages: [page], pdf: pdf)
        let before = listing(url)

        let first = LibrarySearchEngine(cacheDirectory: f.cache)
        #expect(await first.search(SearchQuery("legzes"), in: [url]).count == 1)
        #expect(await first.lastLoad[url.standardizedFileURL] == .built)
        let cacheFile = f.cache.appending(path: "\(manifest.id).json")
        #expect(FileManager.default.fileExists(atPath: cacheFile.path))
        // Nothing was written into the package.
        #expect(listing(url) == before)

        // Same engine, nothing changed: memory.
        _ = await first.search(SearchQuery("legzes"), in: [url])
        #expect(await first.lastLoad[url.standardizedFileURL] == .memory)

        // A new engine (next launch) reads the disk cache instead of extracting the PDF again.
        let second = LibrarySearchEngine(cacheDirectory: f.cache)
        #expect(await second.search(SearchQuery("fotoszintezis"), in: [url]).count == 1)
        #expect(await second.lastLoad[url.standardizedFileURL] == .disk)
    }

    @Test func editingObjectsInvalidatesTheCache() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let page = SearchFixture.PageSpec(textBoxes: ["első változat"])
        let (url, manifest) = try f.makeNotebook(title: "Napló", pages: [page])
        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        let old = try await engine.index(for: url)
        #expect(await engine.search(SearchQuery("elso"), in: [url]).count == 1)

        // The text box editor saves a new objects file (atomic replace).
        try f.writeObjects(["második változat"], page: page.id, in: url)
        // The library tells the engine (reload, a notebook closed); without it the dates are re-read
        // once `stampReuse` (2 s) has passed.
        await engine.libraryChanged()
        #expect(await engine.search(SearchQuery("elso"), in: [url]).isEmpty)
        #expect(await engine.search(SearchQuery("masodik"), in: [url]).count == 1)
        let new = try await engine.index(for: url)
        #expect(new.fingerprint != old.fingerprint)

        // The disk cache was rewritten too: a fresh engine loads it without rebuilding.
        let fresh = LibrarySearchEngine(cacheDirectory: f.cache)
        #expect(try await fresh.index(for: url).fingerprint == new.fingerprint)
        #expect(await fresh.lastLoad[url.standardizedFileURL] == .disk)
        _ = manifest
    }

    @Test func manifestChangesInvalidateTheCache() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let page = SearchFixture.PageSpec()
        var (url, manifest) = try f.makeNotebook(title: "Old Title", pages: [page])
        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        #expect(await engine.search(SearchQuery("old"), in: [url]).count == 1)
        manifest.title = "Új cím"
        manifest.outline = [OutlineEntry(title: "Első fejezet", pageId: page.id)]
        try NibJSON.encode(manifest).write(to: url.appending(path: "manifest.json"), options: .atomic)
        await engine.libraryChanged()
        #expect(await engine.search(SearchQuery("old"), in: [url]).isEmpty)
        #expect(try #require(await engine.search(SearchQuery("uj cim"), in: [url]).first).titleMatch != nil)
        // All words must match within one piece of text: "uj" is only in the title, "fejezet" only in the outline.
        #expect(await engine.search(SearchQuery("uj fejezet"), in: [url]).isEmpty)
        #expect(try #require(await engine.search(SearchQuery("fejezet"), in: [url]).first).hits.map(\.source) == [.outline])
    }

    @Test func staleOrForeignCacheFileIsIgnored() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let (url, manifest) = try f.makeNotebook(title: "Fűszerek", pages: [SearchFixture.PageSpec(textBoxes: ["molekula"])])
        // A cache file left by another build, with a wrong fingerprint and made-up text.
        let stale = NotebookIndex(notebookId: manifest.id, title: "Fűszerek", fingerprint: "old",
                                  pages: [], entries: [IndexEntry(source: .text, pageId: nil, text: "bogus")])
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        try JSONEncoder().encode(stale).write(to: f.cache.appending(path: "\(manifest.id).json"))
        try Data("garbage".utf8).write(to: f.cache.appending(path: "other.json"))

        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        #expect(await engine.search(SearchQuery("bogus"), in: [url]).isEmpty)
        #expect(await engine.lastLoad[url.standardizedFileURL] == .built)
        #expect(await engine.search(SearchQuery("molek"), in: [url]).count == 1)

        await engine.pruneCache(keeping: [manifest.id])
        let left = try FileManager.default.contentsOfDirectory(atPath: f.cache.path)
        #expect(left == ["\(manifest.id).json"])
    }

    struct FakeHandwriting: HandwritingTextProvider {
        var identifier: String
        var text: String
        func recognizedText(page: PageID, inkURL: URL) async -> String? {
            FileManager.default.fileExists(atPath: inkURL.path) ? text : nil
        }
    }

    @Test func handwritingSeamFeedsTheIndexAndItsVersionInvalidates() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let page = SearchFixture.PageSpec()
        let (url, _) = try f.makeNotebook(title: "Kézírás", pages: [SearchFixture.PageSpec(), page])
        try Data("wrd-ink".utf8).write(to: url.appending(path: Page.inkPath(for: page.id)))

        // Today's provider: no handwriting entries.
        let none = LibrarySearchEngine(cacheDirectory: f.cache)
        #expect(await none.search(SearchQuery("szia"), in: [url]).isEmpty)

        let v1 = LibrarySearchEngine(cacheDirectory: f.cache, handwriting: FakeHandwriting(identifier: "fake-1", text: "Szia világ"))
        let r = try #require(await v1.search(SearchQuery("szia"), in: [url]).first)
        #expect(r.hits.map(\.source) == [.handwriting])
        #expect(r.hits.map(\.pageIndex) == [1])
        #expect(await v1.lastLoad[url.standardizedFileURL] == .built)

        // A new recogniser version rebuilds even though the disk cache exists.
        let v2 = LibrarySearchEngine(cacheDirectory: f.cache, handwriting: FakeHandwriting(identifier: "fake-2", text: "Helló"))
        #expect(await v2.search(SearchQuery("hello"), in: [url]).count == 1)
        #expect(await v2.lastLoad[url.standardizedFileURL] == .built)
    }
}

@Suite struct SearchSpeedTests {
    /// Keystrokes inside `stampReuse` reuse the index without re-reading the package; after the window
    /// (here zero) an edit is picked up without `libraryChanged()`.
    @Test func stampReuseWindow() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let page = SearchFixture.PageSpec(textBoxes: ["alpha"])
        let (url, _) = try f.makeNotebook(title: "Reuse", pages: [page])
        let quick = LibrarySearchEngine(cacheDirectory: f.cache, stampReuse: .zero)
        #expect(await quick.search(SearchQuery("alpha"), in: [url]).count == 1)
        try f.writeObjects(["beta"], page: page.id, in: url)
        #expect(await quick.search(SearchQuery("beta"), in: [url]).count == 1)
    }

    /// PDF page text is extracted once per PDF and read back from the cache by asset hash.
    @Test func pdfTextIsCachedByAssetHash() throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let dir = f.cache.appending(path: "pdf-text")
        let data = try SearchFixture.makePDF(["Photosynthesis", "Mitochondria"])
        let name = String(repeating: "ab", count: 32) + ".pdf"
        let url = f.cache.deletingLastPathComponent().appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        let first = try #require(PDFTextCache.pageTexts(of: url, cacheDirectory: dir))
        #expect(first.count == 2 && first[0].contains("Photosynthesis"))
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: String(repeating: "ab", count: 32) + ".json").path))
        try FileManager.default.removeItem(at: url)
        // The PDF is gone: the cache answers alone.
        #expect(PDFTextCache.pageTexts(of: url, cacheDirectory: dir) == first)
    }
}

@Suite struct SearchSpeedNumbers {
    /// Host numbers: a warm query over 500 notebooks, re-stamping every package per
    /// keystroke (before) and reusing stamps inside the window (after).
    @Test func warmQueryOver500Notebooks() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        var urls: [URL] = []
        for i in 0..<500 {
            let (url, _) = try f.makeNotebook(title: "Notebook \(i)", pages: [SearchFixture.PageSpec(textBoxes: ["lecture \(i) notes"])])
            urls.append(url)
        }
        let clock = ContinuousClock()
        for (label, reuse) in [("before (stat per key)", Duration.zero), ("after (2 s reuse)", Duration.seconds(2))] {
            let engine = LibrarySearchEngine(cacheDirectory: f.cache, stampReuse: reuse)
            _ = await engine.search(SearchQuery("lecture"), in: urls)
            var times: [Duration] = []
            for q in ["l", "le", "lec", "lect", "lectu"] {
                times.append(await clock.measure { _ = await engine.search(SearchQuery(q), in: urls) })
            }
            print("PERF host search 500 notebooks \(label): \(times.map { "\(Int($0 / .milliseconds(1))) ms" })")
        }
    }
}

/// Search counts the cover as page 1, also for a notebook written before the cover was a page.
@Suite struct CoverPageSearchTests {
    @Test func oldNotebookWithACoverNumbersItsPagesAfterTheCover() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let p1 = SearchFixture.PageSpec(textBoxes: ["first content page"])
        let (url, written) = try f.makeNotebook(title: "Covered", pages: [p1])
        var m = written
        m.cover = .design("journey", variant: "navy", rgba: RGBA(hex: "#1F2A44FF")!)
        m.formatVersion = 0
        try NibJSON.encode(m).write(to: url.appending(path: NibFormat.manifestFileName), options: .atomic)
        let index = try await NotebookIndexer.index(url)
        let cover = Manifest.migratedCoverPageID(notebookID: m.id)
        #expect(index.pages.map(\.id) == [cover, p1.id])
        let hit = try #require(index.entries.first { $0.source == .text })
        #expect(hit.pageId == p1.id)
        #expect(index.pages.firstIndex { $0.id == hit.pageId }.map { $0 + 1 } == 2)
    }
}
