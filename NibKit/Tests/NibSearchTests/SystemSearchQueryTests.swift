import Foundation
import NibFormat
@testable import NibSearch
import Testing

/// Shortcuts and Siri search (system search part 2): typed text becomes a Core Spotlight query that it can never
/// change the shape of, and results come back in a useful order.
@Suite struct SystemSearchQueryTests {
    @Test func wordsBecomePrefixMatchesOnEveryField() throws {
        let q = try #require(SystemSearch.queryString(for: "  Mito  cell\n"))
        #expect(q == #"(title == "Mito*"cdw || textContent == "Mito*"cdw || containerTitle == "Mito*"cdw)"#
            + " && " + #"(title == "cell*"cdw || textContent == "cell*"cdw || containerTitle == "cell*"cdw)"#)
        #expect(SystemSearch.queryString(for: "   ") == nil)
        #expect(SystemSearch.queryString(for: "\"*\\?") == nil)
    }

    @Test func typedTextCannotChangeTheQuery() throws {
        let q = try #require(SystemSearch.queryString(for: #"a" || title == "*"#))
        // Every quote in the query is one the builder wrote: 6 per word (3 fields, 2 each).
        let words = 4 // a, ||, title, ==
        #expect(q.filter { $0 == "\"" }.count == words * 6)
        #expect(!q.contains("\\"))
        let long = String(repeating: "x", count: 500)
        let cut = try #require(SystemSearch.queryString(for: Array(repeating: long, count: 20).joined(separator: " ")))
        #expect(cut.components(separatedBy: " && ").count == SystemSearch.maxQueryWords)
        #expect(!cut.contains(String(repeating: "x", count: SystemSearch.maxQueryWordLength + 1)))
    }

    static func hit(_ id: String, _ title: String, days: Double = 0, container: String? = nil) -> SystemSearch.Hit {
        SystemSearch.Hit(identifier: id, title: title, subtitle: "", container: container,
                         modified: Date(timeIntervalSinceReferenceDate: 1_000_000 + days * 86_400))
    }

    @Test func titleMatchesFirstThenNewestAndFewPagesPerItem() {
        let hits = [
            Self.hit("p:1:nb", "Page 1", days: 9, container: "Biology"),
            Self.hit("p:2:nb", "Page 2", days: 9, container: "Biology"),
            Self.hit("p:3:nb", "Page 3", days: 9, container: "Biology"),
            Self.hit("p:4:nb", "Page 4", days: 9, container: "Biology"),
            Self.hit("i:md:Cells.md", "Cells", days: 1),
            Self.hit("i:old", "Cell notes", days: 0),
            Self.hit("i:old", "Cell notes", days: 0),
            Self.hit("garbage:", "Broken"),
        ]
        let ranked = SystemSearch.ranked(hits, query: "cell", limit: 10, perItem: 3)
        #expect(ranked.map(\.identifier) == ["i:md:Cells.md", "i:old", "p:1:nb", "p:2:nb", "p:3:nb"])
        #expect(SystemSearch.ranked(hits, query: "cell", limit: 2).count == 2)
    }
}
