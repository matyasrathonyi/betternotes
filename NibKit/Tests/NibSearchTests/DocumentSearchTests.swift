import Foundation
import NibFormat
@testable import NibSearch
import Testing

@Suite struct DocumentSearchTests {
    let p1 = PageID("P1"), p2 = PageID("P2"), p3 = PageID("P3")
    var pages: [PageID] { [p1, p2, p3] }

    var entries: [IndexEntry] {
        [
            IndexEntry(source: .title, pageId: nil, text: "Nib Research Scratch"),
            IndexEntry(source: .outline, pageId: p3, itemId: "o1", text: "Nib outline"),
            IndexEntry(source: .pdf, pageId: p2, text: "A PDF about nibs and NIB pens"),
            IndexEntry(source: .text, pageId: p2, itemId: "t1", text: "Nib research text box"),
            IndexEntry(source: .handwriting, pageId: p3, text: "HELLO NIB\nsecond line"),
            IndexEntry(source: .text, pageId: PageID("gone"), itemId: "t2", text: "Nib on a deleted page"),
        ]
    }

    @Test func groupsByPageInNotebookOrder() {
        let r = DocumentSearch.search(SearchQuery("nib"), entries: entries, pages: pages)
        #expect(r.pages.map(\.pageNumber) == [2, 3])
        // Text box before PDF on page 2 (source rank), title and outline not in Notes.
        #expect(r.pages[0].hits.map(\.source) == [.text, .pdf])
        #expect(r.pages[1].hits.map(\.source) == [.handwriting])
        #expect(r.matchCount == 4)   // text box 1, PDF 2 ("nibs", "NIB"), handwriting 1
        #expect(r.summary == "4 matches found")
    }

    @Test func outlinesScope() {
        let r = DocumentSearch.search(SearchQuery("nib"), entries: entries, pages: pages, scope: .outlines)
        #expect(r.pages.map(\.pageId) == [p3])
        #expect(r.pages[0].hits.first?.itemId == "o1")
    }

    @Test func matchesAreInReadingOrder() {
        let r = DocumentSearch.search(SearchQuery("nib"), entries: entries, pages: pages)
        let m = r.matches
        #expect(m.count == 4)
        #expect(m.map(\.pageIndex) == [1, 1, 1, 2])
        #expect(m.map(\.source) == [.text, .pdf, .pdf, .handwriting])
        #expect(m[1].range.lowerBound < m[2].range.lowerBound)
        // Each range points at the matched word in the hit's text.
        let hit = r.pages[0].hits[m[2].hit]
        let utf16 = Array(hit.text.utf16)
        #expect(String(decoding: utf16[m[2].range], as: UTF16.self) == "NIB")
    }

    @Test func accentAndCaseInsensitiveAndOneLetter() {
        let e = [IndexEntry(source: .handwriting, pageId: p1, text: "Törékeny óra")]
        #expect(DocumentSearch.search(SearchQuery("TORE"), entries: e, pages: pages).matchCount == 1)
        // One letter searches contents in a notebook (unlike the library).
        #expect(DocumentSearch.search(SearchQuery("o"), entries: e, pages: pages).matchCount == 1)
        #expect(DocumentSearch.search(SearchQuery("   "), entries: e, pages: pages).isEmpty)
        #expect(DocumentSearch.search(SearchQuery("xyz"), entries: e, pages: pages).summary == "No matches")
    }

    @Test func multiWordQueryNeedsAllWordsInOnePiece() {
        let r = DocumentSearch.search(SearchQuery("research nib"), entries: entries, pages: pages)
        #expect(r.pages.map(\.pageId) == [p2])
        #expect(r.pages[0].hits.map(\.source) == [.text])
        #expect(r.matchCount == 2)
    }

    @Test func cursorStartsAtCurrentPageAndWraps() {
        let m = DocumentSearch.search(SearchQuery("nib"), entries: entries, pages: pages).matches
        var c = MatchCursor(m, startingAt: 2)
        #expect(c.position == 3)
        #expect(c.label == "4 of 4")
        c.next()
        #expect(c.position == 0)
        c.previous()
        #expect(c.position == 3)
        c.select(1)
        #expect(c.label == "2 of 4")
        // Past the last page: first match.
        #expect(MatchCursor(m, startingAt: 9).position == 0)
        var empty = MatchCursor([], startingAt: 0)
        empty.next()
        #expect(empty.position == nil && empty.label == nil && !empty.canMove)
    }
}

@Suite struct RecognizedInkTests {
    let ink = RecognizedInk(engine: "vision3", lines: [
        .init(text: "HELLO NIB", box: Rect(x: 10, y: 10, w: 200, h: 40),
              words: [.init(start: 0, length: 5, box: Rect(x: 10, y: 10, w: 110, h: 40)),
                      .init(start: 6, length: 3, box: Rect(x: 140, y: 10, w: 70, h: 40))]),
        .init(text: "  ", box: nil),
        .init(text: "second line", box: Rect(x: 10, y: 80, w: 150, h: 30)),
    ])

    @Test func dropsBlankLinesAndJoinsText() {
        #expect(ink.lines.count == 2)
        #expect(ink.text == "HELLO NIB\nsecond line")
    }

    @Test func boxesForAMatch() {
        let q = SearchQuery("nib")
        let ranges = q.ranges(in: FoldedText(ink.text))!
        #expect(ink.boxes(for: ranges[0]) == [Rect(x: 140, y: 10, w: 70, h: 40)])
        // No word boxes on the second line: the line box.
        let r2 = SearchQuery("line").ranges(in: FoldedText(ink.text))!
        #expect(ink.boxes(for: r2[0]) == [Rect(x: 10, y: 80, w: 150, h: 30)])
        // A range across the line break touches both lines.
        #expect(ink.boxes(for: 7..<12).count == 2)
        // No geometry at all: nothing to draw.
        let bare = RecognizedInk(engine: "pk9", lines: [.init(text: "hello")])
        #expect(bare.boxes(for: 0..<5).isEmpty)
    }

    @Test func addingAnotherEngineKeepsOnlyNewWords() {
        let pk = RecognizedInk(engine: "pk9", lines: [.init(text: "Hello nib, Bottle"), .init(text: "Ünïcode SENS")])
        let merged = ink.adding(pk)
        #expect(merged.engine == "vision3+pk9")
        // "Hello" and "nib" are already there (case-insensitive); the rest is one extra line.
        #expect(merged.lines.count == 3)
        #expect(merged.lines[2].text == "Bottle Ünïcode SENS")
        #expect(merged.lines[2].box == nil)
        // Only one match for a word both engines read.
        let r = DocumentSearch.search(SearchQuery("nib"), entries: [IndexEntry(source: .handwriting, pageId: PageID("P"), text: merged.text)],
                                      pages: [PageID("P")])
        #expect(r.matchCount == 1)
        // Nothing new: same lines, engines named.
        #expect(ink.adding(RecognizedInk(engine: "pk9", lines: [.init(text: "HELLO")])).lines == ink.lines)
        #expect(RecognizedInk.empty(engine: "vision3").adding(pk).engine == "pk9")
        #expect(ink.adding(.empty(engine: "pk9")).engine == "vision3")
    }

    @Test func cacheKeyDependsOnInkAndRecognizer() {
        let a = HandwritingCacheKey.make(ink: Data([1, 2, 3]), recognizer: "vision3")
        #expect(a == HandwritingCacheKey.make(ink: Data([1, 2, 3]), recognizer: "vision3"))
        #expect(a != HandwritingCacheKey.make(ink: Data([1, 2, 4]), recognizer: "vision3"))
        #expect(a != HandwritingCacheKey.make(ink: Data([1, 2, 3]), recognizer: "pk9+vision3"))
        #expect(a.count == 64)
    }

    @Test func storeRoundTripsThroughDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nib-hw-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = HandwritingCacheKey.make(ink: Data("ink".utf8), recognizer: "vision3")
        let store = HandwritingStore(directory: dir)
        #expect(await store.value(for: key) == nil)
        await store.store(ink, for: key)
        // A new store (app relaunch) reads it from disk.
        let again = HandwritingStore(directory: dir)
        #expect(await again.value(for: key) == ink)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: String(key.prefix(2))).appending(path: key + ".json").path))
        #expect(await again.prune(olderThan: Date().addingTimeInterval(-60)) == 0)
        #expect(await again.prune(olderThan: Date().addingTimeInterval(60)) == 1)
        #expect(await again.value(for: key) == nil)
    }
}
