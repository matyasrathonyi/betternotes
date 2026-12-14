import Foundation
import Testing
@testable import NibWidgetData

/// The Favorites summary shared with the Home Screen widget.
@Suite struct WidgetFavoritesTests {
    private func candidate(_ id: String, _ title: String, day: Double?, locked: Bool = false,
                           cover: String? = "#3366CCFF") -> WidgetFavorites.Candidate {
        .init(id: id, title: title, cover: cover,
              modified: day.map { Date(timeIntervalSinceReferenceDate: $0 * 86_400) }, locked: locked)
    }

    @Test func lockedNotebooksNeverAppear() {
        let summary = WidgetFavorites.make(from: [
            candidate("a", "Physics", day: 1),
            candidate("secret", "Diary", day: 9, locked: true),
            candidate("b", "Chemistry", day: 2),
        ])
        #expect(summary.items.map(\.id) == ["b", "a"])
        let json = String(decoding: summary.encoded(), as: UTF8.self)
        #expect(!json.contains("Diary"))
        #expect(!json.contains("secret"))
    }

    @Test func newestFirstAtMostFour() {
        let summary = WidgetFavorites.make(from: [
            candidate("old", "Old", day: 1),
            candidate("none", "No date", day: nil),
            candidate("n5", "Five", day: 5),
            candidate("n3", "Three", day: 3),
            candidate("n4b", "B four", day: 4),
            candidate("n4a", "A four", day: 4),
        ])
        #expect(summary.items.map(\.id) == ["n5", "n4a", "n4b", "n3"])
    }

    @Test func kindIsLookedUpForChosenItemsOnly() {
        var asked: [String] = []
        let summary = WidgetFavorites.make(from: (0..<10).map { candidate("id\($0)", "T\($0)", day: Double($0)) }) { id in
            asked.append(id)
            return id == "id9" ? "whiteboard" : "notebook"
        }
        #expect(asked.count == 4)
        #expect(summary.items.first?.kind == "whiteboard")
    }

    @Test func sizeIsCapped() {
        let long = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\"\\", count: 500)
        let summary = WidgetFavorites.make(from: (0..<4).map { candidate("id\($0)", long, day: Double($0)) })
        #expect(summary.encoded().count <= WidgetFavorites.maxBytes)
        #expect(summary.items.allSatisfy { $0.title.count <= WidgetFavorites.maxTitleLength })

        // A tighter cap drops the oldest items first.
        let tight = WidgetFavorites.make(from: (0..<4).map { candidate("id\($0)", long, day: Double($0)) }, maxBytes: 900)
        #expect(tight.encoded().count <= 900)
        #expect(tight.items.count < 4)
        #expect(tight.items.first?.id == "id3")
    }

    @Test func roundTripsAndSkipsUnchangedWrites() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "WidgetFavoritesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: WidgetFavorites.fileName)
        #expect(WidgetFavorites.load(from: url).items.isEmpty)

        let summary = WidgetFavorites.make(from: [candidate("a", "  Physics  ", day: 1, cover: nil)])
        #expect(try summary.save(to: url))
        #expect(try !summary.save(to: url))
        let loaded = WidgetFavorites.load(from: url)
        #expect(loaded == summary)
        #expect(loaded.items.first?.title == "Physics")
        #expect(loaded.items.first?.cover == nil)
    }
}
