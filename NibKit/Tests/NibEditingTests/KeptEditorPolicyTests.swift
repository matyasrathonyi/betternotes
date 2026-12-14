import Testing
import NibEditing

@Suite struct KeptEditorPolicyTests {
    private func entry(_ id: String, kind: String = "notebook", path: String? = nil, notebookID: String? = nil)
        -> KeptEditorPolicy.Entry {
        .init(tabID: id, path: path ?? "\(id).nib", notebookID: notebookID ?? "nb-\(id)", kind: kind,
              weight: KeptEditorPolicy.weight(kind: kind))
    }

    private func tab(_ e: KeptEditorPolicy.Entry) -> KeptEditorPolicy.Tab {
        .init(id: e.tabID, path: e.path, notebookID: e.notebookID, kind: e.kind)
    }

    @Test func limits() {
        #expect(KeptEditorPolicy.limit(isPhone: false) == 3)
        #expect(KeptEditorPolicy.limit(isPhone: true) == 2)
        #expect(KeptEditorPolicy.weight(kind: "whiteboard") == 2)
        #expect(KeptEditorPolicy.weight(kind: "notebook") == 1)
        #expect(KeptEditorPolicy.weight(kind: "markdown") == 1)
    }

    @Test func threeFitAFourthEvictsTheOldest() {
        let e = ["d", "c", "b", "a"].map { entry($0) } // most recent first
        #expect(KeptEditorPolicy.overLimit(Array(e.prefix(3)), limit: 3).isEmpty)
        #expect(KeptEditorPolicy.overLimit(e, limit: 3) == ["a"])
    }

    @Test func whiteboardCountsDouble() {
        let e = [entry("w", kind: "whiteboard"), entry("b"), entry("a")]
        #expect(KeptEditorPolicy.overLimit(e, limit: 3) == ["a"])
        // On iPhone a whiteboard fills the window's place alone.
        #expect(KeptEditorPolicy.overLimit(e, limit: 2) == ["b", "a"])
        // An older whiteboard goes, a newer notebook after it may stay.
        let f = [entry("b"), entry("w", kind: "whiteboard"), entry("a")]
        #expect(KeptEditorPolicy.overLimit(f, limit: 3) == ["a"])
        #expect(KeptEditorPolicy.overLimit(f, limit: 2) == ["w"])
    }

    @Test func closedTabEvicts() {
        let e = [entry("a"), entry("b")]
        #expect(KeptEditorPolicy.stale(e, tabs: [tab(e[0])]) == ["b"])
    }

    @Test func renamedMovedOrReplacedEvicts() {
        let a = entry("a")
        var moved = tab(a)
        moved.path = "Folder/a.nib"
        #expect(KeptEditorPolicy.stale([a], tabs: [moved]) == ["a"])
        var otherNotebook = tab(a)
        otherNotebook.notebookID = "nb-other"
        #expect(KeptEditorPolicy.stale([a], tabs: [otherNotebook]) == ["a"])
        // Rich text switched to Markdown under the same tab.
        var otherKind = tab(a)
        otherKind.kind = "markdown"
        #expect(KeptEditorPolicy.stale([a], tabs: [otherKind]) == ["a"])
        #expect(KeptEditorPolicy.stale([a], tabs: [tab(a)]).isEmpty)
    }

    @Test func kindUnknownOnTabChangesMatches() {
        let a = entry("a")
        var t = tab(a)
        t.kind = nil
        #expect(KeptEditorPolicy.stale([a], tabs: [t]).isEmpty)
    }

    @Test func unknownNotebookIDStillMatches() {
        // A tab made before its notebook id was read keeps its editor.
        let a = entry("a")
        var t = tab(a)
        t.notebookID = nil
        #expect(KeptEditorPolicy.matches(a, t))
    }

    @Test func itemAndFolderMatch() {
        #expect(KeptEditorPolicy.isInside("/Docs/School/Bio.nibnote", item: "/Docs/School/Bio.nibnote"))
        #expect(KeptEditorPolicy.isInside("/Docs/School/Bio.nibnote", item: "/Docs/School"))
        #expect(KeptEditorPolicy.isInside("/Docs/School/Bio.nibnote", item: "/Docs/School/"))
        #expect(!KeptEditorPolicy.isInside("/Docs/School2/Bio.nibnote", item: "/Docs/School"))
        #expect(!KeptEditorPolicy.isInside("/Docs/School/Bio.nibnote", item: "/Docs/School/Bio"))
        #expect(!KeptEditorPolicy.isInside("/Docs/a.md", item: ""))
    }

    @Test func globalCapAcrossWindows() {
        // Two windows' entries merged, most recently left first: the oldest go past the cap.
        let all = [entry("w2b"), entry("w1a"), entry("w2a", kind: "whiteboard"), entry("w1b"), entry("w1c")]
        #expect(KeptEditorPolicy.overLimit(all, limit: KeptEditorPolicy.globalLimit(isPhone: false)) == ["w1c"])
        #expect(KeptEditorPolicy.globalLimit(isPhone: true) == 2)
    }

    @Test func lowMemory() {
        #expect(!KeptEditorPolicy.isLow(available: 0)) // unknown (the Mac)
        #expect(KeptEditorPolicy.isLow(available: 100 << 20))
        #expect(!KeptEditorPolicy.isLow(available: 2 << 30))
    }
}
