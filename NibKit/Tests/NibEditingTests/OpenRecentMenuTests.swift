import Testing
import NibEditing

@Suite struct OpenRecentMenuTests {
    private func doc(_ id: String, _ title: String, _ folder: String = "") -> OpenRecentMenu.Document {
        OpenRecentMenu.Document(id: id, title: title, folder: folder)
    }

    @Test func newestFirstAndOnlyWhatTheLibraryStillHas() {
        let docs = [doc("a", "Alpha"), doc("b", "Beta"), doc("c", "Gamma")]
        let rows = OpenRecentMenu.rows(recentIDs: ["c", "gone", "a"], documents: docs)
        #expect(rows.map(\.id) == ["c", "a"])
        #expect(rows.map(\.title) == ["Gamma", "Alpha"])
    }

    @Test func atMostTheLimitAndEachOnce() {
        let docs = (0..<15).map { doc("\($0)", "Note \($0)") }
        let rows = OpenRecentMenu.rows(recentIDs: (0..<15).map(String.init) + ["3"], documents: docs)
        #expect(rows.count == OpenRecentMenu.limit)
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(OpenRecentMenu.rows(recentIDs: ["1", "1"], documents: docs).map(\.id) == ["1"])
    }

    @Test func sameTitlesGetTheirFolderNeverAPath() {
        let docs = [doc("a", "Plan", "Work/2026"), doc("b", "Plan"), doc("c", "Other", "Work")]
        let rows = OpenRecentMenu.rows(recentIDs: ["a", "b", "c"], documents: docs)
        #expect(rows.map(\.title) == ["Plan (2026)", "Plan (Documents)", "Other"])
        #expect(rows.allSatisfy { !$0.title.contains("/") })
    }

    @Test func emptyWithoutRecents() {
        #expect(OpenRecentMenu.rows(recentIDs: [], documents: [doc("a", "A")]).isEmpty)
    }
}
