import Foundation
import NibFormat
@testable import NibSearch
import Testing

/// A library search hit opens its item at the match: the text the find bar looks for, the
/// start of a Markdown note's line, and the first match from there.
@Suite struct OpenPlaceTests {
    @Test func findTextIsTheItemsOwnSpelling() {
        // Accent and case folding found it; the find bar gets the text as written.
        let one = SearchQuery("cafe").match("Le Café du Monde")!
        #expect(OpenPlace.findText(one) == "Café")
        // A word start: only the typed part.
        let prefix = SearchQuery("photosyn").match("Photosynthesis needs light")!
        #expect(OpenPlace.findText(prefix) == "Photosyn")
    }

    @Test func wordsTogetherAreOnePhrase() {
        let phrase = SearchQuery("red fox").match("the red fox jumps")!
        #expect(OpenPlace.findText(phrase) == "red fox")
        // Apart, or out of order: the longest word.
        let apart = SearchQuery("red jumps").match("the red fox jumps")!
        #expect(OpenPlace.findText(apart) == "jumps")
        #expect(OpenPlace.findText(Snippet(text: "plain", highlights: [])) == nil)
    }

    @Test func placeOfAHit() async throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        let url = fixture.library.appending(path: "Field notes.md")
        try Data("# Mosses\n\nSphagnum holds wáter.\nMore water here.\n".utf8).write(to: url)
        let engine = LibrarySearchEngine(cacheDirectory: fixture.cache, stampReuse: .zero)
        let hits = try #require(await engine.search(SearchQuery("water"), in: [url]).first?.hits)
        #expect(hits.count == 2)
        let place = OpenPlace(hit: hits[0], query: "water")
        #expect(place.page == hits[0].pageId)
        #expect(place.match?.findText == "wáter")
        #expect(place.match?.query == "water")
        #expect(place.match?.line == 3)
        #expect(place.match?.source == .text)
    }

    @Test func lineStartsCountTheIndexersLines() throws {
        // CRLF, CR and U+2028 each end a line, as `MarkdownIndexer` counts them (`String.enumerateLines`).
        let text = "one\r\ntwo\rthree\u{2028}four\n\nsix"
        var lines: [String] = []
        text.enumerateLines { line, _ in lines.append(line) }
        let ns = text as NSString
        for (i, line) in lines.enumerated() {
            let start = try #require(OpenPlace.lineStart(i + 1, in: text))
            #expect(ns.substring(with: NSRange(location: start, length: (line as NSString).length)) == line)
        }
        #expect(OpenPlace.lineStart(lines.count + 1, in: text) == nil)
        #expect(OpenPlace.lineStart(0, in: text) == nil)
        #expect(OpenPlace.lineStart(1, in: "") == nil)
    }

    @Test func firstMatchFromALine() {
        let text = "water one\nno\nWATER two\nwater three"
        let line3 = OpenPlace.lineStart(3, in: text)!
        #expect(OpenPlace.firstMatch(of: "water", in: text, from: line3) == line3..<(line3 + 5))
        // Past the last match: wraps to the first.
        #expect(OpenPlace.firstMatch(of: "one", in: text, from: line3) == 6..<9)
        #expect(OpenPlace.firstMatch(of: "absent", in: text, from: 0) == nil)
        #expect(OpenPlace.firstMatch(of: "", in: text, from: 0) == nil)
    }

    @Test func lineIsOnlyAPositiveNumber() {
        #expect(OpenPlace.Match(query: "a", findText: "a", itemId: "12").line == 12)
        #expect(OpenPlace.Match(query: "a", findText: "a", itemId: "block-1").line == nil)
        #expect(OpenPlace.Match(query: "a", findText: "a", itemId: "0").line == nil)
    }
}
