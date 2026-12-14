import Foundation
import NibFormat
@testable import NibSearch
import NibStore
import Testing

/// System search (Spotlight): records per item and page, identifiers that open the right place, and the plan that
/// writes only what changed and removes what left the library.
@Suite struct SystemSearchTests {
    static let base = "test.nib.spotlight"

    static func item(_ key: String, kind: SystemSearch.Kind = .notebook, title: String = "Biology",
                     folder: String = "", readable: Bool = true) -> SystemSearch.Item {
        SystemSearch.Item(key: key, url: URL(filePath: "/tmp/\(key)"), kind: kind, title: title, folder: folder,
                          modified: Date(timeIntervalSinceReferenceDate: 1000), readable: readable)
    }

    static func index(pages: [PageID], entries: [IndexEntry]) -> NotebookIndex {
        NotebookIndex(notebookId: "n", title: "Biology", fingerprint: "f",
                      pages: pages.map { IndexedPage(id: $0, size: .letter, paper: .blank) },
                      entries: [IndexEntry(source: .title, pageId: nil, text: "Biology")] + entries)
    }

    // MARK: Identifiers

    @Test func identifiersRoundTrip() {
        let targets: [SystemSearch.Target] = [.item(key: "4F1C-AB"), .item(key: "md:Folder/Note: one.md"),
                                              .page(key: "4F1C-AB", page: PageID("P-1")),
                                              .page(key: "md:a:b.md", page: PageID("x"))]
        for t in targets { #expect(SystemSearch.Target(identifier: t.identifier) == t) }
        // Records written by the titles-only index before this one: a bare manifest id.
        #expect(SystemSearch.Target(identifier: "4F1C-AB") == .item(key: "4F1C-AB"))
        for bad in ["", "i:", "p:", "p::k", "p:page:", "x:y"] { #expect(SystemSearch.Target(identifier: bad) == nil) }
    }

    // MARK: Records

    @Test func notebookGetsOneRecordPerPageWithText() {
        let p1 = PageID("p1"), p2 = PageID("p2"), p3 = PageID("p3")
        let index = Self.index(pages: [p1, p2, p3], entries: [
            IndexEntry(source: .outline, pageId: p1, itemId: "o", text: "Cells chapter"),
            IndexEntry(source: .text, pageId: p1, itemId: "t", text: "Mitochondria"),
            IndexEntry(source: .handwriting, pageId: p3, text: "ribosome  written by hand"),
            IndexEntry(source: .pdf, pageId: p3, text: "Printed membrane text"),
        ])
        let records = SystemSearch.records(for: Self.item("nb", folder: "School/Year 2"), index: index, inkAndPDF: true,
                                           base: Self.base)
        #expect(records.map(\.target) == [.item(key: "nb"), .page(key: "nb", page: p1), .page(key: "nb", page: p3)])
        #expect(records[0].title == "Biology" && records[0].text == "Cells chapter")
        #expect(records[0].subtitle == "Betternotes \u{2013} School / Year 2")
        #expect(records[1].title == "Page 1" && records[1].container == "Biology" && records[1].text == "Mitochondria")
        #expect(records[2].title == "Page 3" && records[2].text == "ribosome  written by hand\nPrinted membrane text")
        #expect(Set(records.map(\.domain)) == [SystemSearch.domain(of: "nb", base: Self.base)])
        // The domain names no title or path: the base and 32 hex digits.
        #expect(records[0].domain.count == Self.base.count + 33 && records[0].domain.hasPrefix(Self.base + "."))
    }

    @Test func inkAndPDFOffLeavesThemOut() {
        let p1 = PageID("p1")
        let index = Self.index(pages: [p1], entries: [
            IndexEntry(source: .handwriting, pageId: p1, text: "hand"),
            IndexEntry(source: .pdf, pageId: p1, text: "printed"),
            IndexEntry(source: .text, pageId: p1, itemId: "t", text: "typed"),
        ])
        let records = SystemSearch.records(for: Self.item("nb"), index: index, inkAndPDF: false, base: Self.base)
        #expect(records.compactMap(\.text) == ["typed"])
    }

    @Test func documentsAndNotesAreOneRecord() {
        let p = PageID("md")
        let index = Self.index(pages: [p], entries: [
            IndexEntry(source: .text, pageId: p, itemId: "1", text: "First line"),
            IndexEntry(source: .text, pageId: p, itemId: "2", text: "  "),
            IndexEntry(source: .text, pageId: p, itemId: "3", text: "Third line"),
        ])
        for kind in [SystemSearch.Kind.markdown, .document, .studySet, .whiteboard] {
            let records = SystemSearch.records(for: Self.item("k", kind: kind), index: index, inkAndPDF: true,
                                               base: Self.base)
            #expect(records.count == 1)
            #expect(records[0].target == .item(key: "k") && records[0].text == "First line\nThird line")
        }
    }

    @Test func unreadableItemIsTitleOnly() {
        let records = SystemSearch.records(for: Self.item("nb", readable: false), index: nil, inkAndPDF: true,
                                           base: Self.base)
        #expect(records.count == 1 && records[0].text == nil && records[0].title == "Biology")
        #expect(records[0].subtitle == "Betternotes")
    }

    @Test func longTextIsCutAndExcerptsAreShort() {
        let p = PageID("p")
        let long = String(repeating: "word ", count: 30_000)
        let index = Self.index(pages: [p], entries: [IndexEntry(source: .text, pageId: p, itemId: "t", text: long)])
        let records = SystemSearch.records(for: Self.item("nb"), index: index, inkAndPDF: true, base: Self.base)
        #expect(records[1].text?.count == SystemSearch.maxRecordText)
        #expect(records[1].subtitle.count <= SystemSearch.excerptLength + 1 && records[1].subtitle.hasSuffix("\u{2026}"))
        #expect(SystemSearch.excerpt(String(repeating: "x", count: 500)).count == SystemSearch.excerptLength + 1)
    }

    // MARK: Plan

    static func marks(_ items: [SystemSearch.Item], change: String = "c") -> [String: String] {
        Dictionary(uniqueKeysWithValues: items.map {
            ($0.key, SystemSearch.mark(of: $0, changeMark: $0.readable ? change : nil, inkAndPDF: true))
        })
    }

    @Test func firstRunRebuildsEverything() {
        let items = [Self.item("a"), Self.item("b", kind: .markdown)]
        let plan = SystemSearch.plan(items: items, marks: Self.marks(items), stored: nil, identity: Self.base)
        #expect(plan.rebuild && plan.removed.isEmpty && plan.changed.map(\.key) == ["a", "b"])
        // Another version or another index also starts over.
        var stored = SystemSearch.State(identity: Self.base, items: plan.marks)
        stored.version = SystemSearch.version - 1
        #expect(SystemSearch.plan(items: items, marks: Self.marks(items), stored: stored, identity: Self.base).rebuild)
        #expect(SystemSearch.plan(items: items, marks: Self.marks(items),
                                  stored: SystemSearch.State(identity: "other", items: plan.marks), identity: Self.base).rebuild)
    }

    @Test func onlyChangesAreWrittenAndGoneItemsRemoved() {
        let a = Self.item("a"), b = Self.item("b"), c = Self.item("c")
        let first = SystemSearch.plan(items: [a, b, c], marks: Self.marks([a, b, c]), stored: nil, identity: Self.base)
        let stored = SystemSearch.State(identity: Self.base, items: first.marks)
        #expect(SystemSearch.plan(items: [a, b, c], marks: Self.marks([a, b, c]), stored: stored, identity: Self.base).isEmpty)

        // b edited (its change mark moved), c renamed, a deleted or trashed or locked (gone from the list).
        var renamed = c
        renamed.title = "Chemistry"
        var marks = Self.marks([renamed])
        marks["b"] = SystemSearch.mark(of: b, changeMark: "edited", inkAndPDF: true)
        let plan = SystemSearch.plan(items: [b, renamed], marks: marks, stored: stored, identity: Self.base)
        #expect(!plan.rebuild)
        #expect(plan.changed.map(\.key) == ["b", "c"])
        #expect(plan.removed == [SystemSearch.hashedKey("a")])
        #expect(plan.marks.keys.sorted() == [SystemSearch.hashedKey("b"), SystemSearch.hashedKey("c")].sorted())
    }

    @Test func evictedItemKeepsItsRecordsAndNewPlaceholderIsTitleOnly() {
        let a = Self.item("a")
        let stored = SystemSearch.State(identity: Self.base,
                                        items: SystemSearch.plan(items: [a], marks: Self.marks([a]), stored: nil,
                                                                 identity: Self.base).marks)
        let evicted = Self.item("a", readable: false), arrived = Self.item("z", readable: false)
        let plan = SystemSearch.plan(items: [evicted, arrived], marks: Self.marks([evicted, arrived]), stored: stored,
                                     identity: Self.base)
        #expect(plan.changed.map(\.key) == ["z"] && plan.removed.isEmpty)
        #expect(plan.marks[SystemSearch.hashedKey("a")] == stored.items[SystemSearch.hashedKey("a")])
        // Renamed on another device while evicted: written again, title only.
        var renamed = evicted
        renamed.title = "Renamed"
        let moved = SystemSearch.plan(items: [renamed], marks: Self.marks([renamed]), stored: stored, identity: Self.base)
        #expect(moved.changed.map(\.title) == ["Renamed"])
        // Downloaded later: written in full.
        let downloaded = SystemSearch.plan(items: [Self.item("z")], marks: Self.marks([Self.item("z")]),
                                           stored: SystemSearch.State(identity: Self.base, items: plan.marks), identity: Self.base)
        #expect(downloaded.changed.map(\.key) == ["z"])
    }

    @Test func stateHoldsNoTitlesAndBatchesSplit() throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        let secret = Self.item("md:Diary/Secret plans.md", kind: .markdown, title: "Secret plans")
        let plan = SystemSearch.plan(items: [secret], marks: Self.marks([secret]), stored: nil, identity: Self.base)
        let file = fixture.base.appending(path: "state.json")
        try SystemSearch.State(identity: Self.base, items: plan.marks).save(to: file)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("Secret") && !text.contains("Diary"))
        #expect(SystemSearch.State.load(file)?.items == plan.marks)
        #expect(SystemSearch.batches(Array(0..<10), size: 4) == [[0, 1, 2, 3], [4, 5, 6, 7], [8, 9]])
        #expect(SystemSearch.batches([Int](), size: 4).isEmpty)
    }

    // MARK: From the packages

    @Test func whiteboardBoardsAreIndexedPerBoard() async throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        func text(_ s: String, x: Double) -> PageItem {
            .text(TextObject(header: ObjectHeader(z: "a1", frame: Rect(x: x, y: 0, w: 100, h: 40)), text: s))
        }
        let one = BoardMeta(title: "Board 1"), two = BoardMeta(title: "Board 2")
        let package = try await WhiteboardPackage.create(in: fixture.library, title: "Ideas", seeds: [
            BoardSeed(meta: one, objects: [BoardTile(x: 0, y: 0): [text("Photosynthesis", x: 0)],
                                           BoardTile(x: 1, y: 0): [text("Chlorophyll", x: 2100)]]),
            BoardSeed(meta: two, objects: [BoardTile(x: 0, y: 0): [text("Osmosis", x: 0)]]),
        ])
        let boardURL = await package.url
        let engine = LibrarySearchEngine(cacheDirectory: fixture.cache, stampReuse: .zero)
        let index = try await engine.systemIndex(for: boardURL)
        let item = SystemSearch.Item(key: index.notebookId, url: boardURL, kind: .whiteboard, title: "Ideas", folder: "",
                                     modified: nil, readable: true)
        let records = SystemSearch.records(for: item, index: index, inkAndPDF: true, base: Self.base)
        #expect(records.map(\.target) == [.item(key: index.notebookId),
                                          .page(key: index.notebookId, page: PageID(one.id)),
                                          .page(key: index.notebookId, page: PageID(two.id))])
        #expect(records[1].text == "Photosynthesis\nChlorophyll" && records[1].title == "Board 1")
        #expect(records[2].text == "Osmosis")
        // Library search finds board text too.
        let hits = await engine.search(SearchQuery("osmosis"), in: [boardURL])
        #expect(hits.first?.hits.first?.pageId == PageID(two.id))

        // An edit on a board moves the change mark (its tiles are a level below the package).
        let before = LibrarySearchEngine.changeMark(boardURL, readsInk: false)
        try await Task.sleep(for: .milliseconds(20))
        let tile = boardURL.appending(path: BoardPaths.objects(two.id, BoardTile(x: 3, y: 3)))
        try FileManager.default.copyItem(at: boardURL.appending(path: BoardPaths.objects(two.id, BoardTile(x: 0, y: 0))),
                                         to: tile)
        #expect(LibrarySearchEngine.changeMark(boardURL, readsInk: false) != before)
    }

    @Test func systemIndexLeavesNoMemoryAndSharesTheDiskCache() async throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        let (url, _) = try fixture.makeNotebook(title: "Bio", pages: [.init(textBoxes: ["Mitochondria"])])
        let engine = LibrarySearchEngine(cacheDirectory: fixture.cache, stampReuse: .zero)
        let index = try await engine.systemIndex(for: url)
        #expect(index.entries.contains { $0.text == "Mitochondria" })
        // Written to the disk cache, and a later search loads it from there instead of building again.
        #expect(await engine.search(SearchQuery("mito"), in: [url]).count == 1)
        #expect(await engine.lastLoad[url.standardizedFileURL] == .disk)
        // Without handwriting nothing new is cached.
        let markdown = fixture.library.appending(path: "Plans.md")
        try Data("Buy peat\n".utf8).write(to: markdown)
        let note = try await engine.systemIndex(for: markdown, handwriting: false)
        #expect(note.entries.contains { $0.text == "Buy peat" })
    }
}
