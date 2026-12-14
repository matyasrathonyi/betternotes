import Foundation
import Testing
import NibEditing
import NibFormat

/// Document tabs per window and the Read Only choice per notebook.
@Suite struct DocumentTabsTests {
    func tab(_ name: String, id: String? = nil, folder: String = "") -> DocumentTab {
        DocumentTab(id: "tab-\(name)", notebookID: id ?? "nb-\(name)",
                    path: (folder.isEmpty ? "" : folder + "/") + name + ".nibnote", title: name)
    }

    func three() -> DocumentTabs {
        var t = DocumentTabs()
        t.open(tab("A"))
        t.open(tab("B"))
        t.open(tab("C"))
        return t
    }

    /// Faster tab switch: a tab remembers its zoom and scroll on the page it was left on; moving to
    /// another page forgets them; tab lists saved before (no spot) still load.
    @Test func spotFollowsItsPage() throws {
        var t = three()
        let spot = DocumentTab.Spot(zoom: 2.5, x: 120, y: -40)
        t.setPlace(page: PageID("p2"), spot: spot, for: "tab-B")
        #expect(t.tab("tab-B")?.spot == spot)
        t.setPage(PageID("p2"), for: "tab-B")
        #expect(t.tab("tab-B")?.spot == spot)
        let saved = try JSONDecoder().decode(DocumentTabs.self, from: JSONEncoder().encode(t))
        #expect(saved.tab("tab-B")?.spot == spot)
        t.setPage(PageID("p3"), for: "tab-B")
        #expect(t.tab("tab-B")?.spot == nil)
        // Opened again at a page (search hit, bookmark): the spot of the page before does not apply.
        t.setPlace(page: PageID("p3"), spot: spot, for: "tab-B")
        var hit = tab("B")
        hit.page = PageID("p7")
        t.open(hit)
        #expect(t.tab("tab-B")?.spot == nil && t.tab("tab-B")?.page == PageID("p7"))
        let old = #"{"id":"x","path":"X.nibnote","title":"X","page":"p1"}"#
        let tab = try JSONDecoder().decode(DocumentTab.self, from: Data(old.utf8))
        #expect(tab.spot == nil && tab.page == PageID("p1"))
    }

    @Test func openAppendsAndActivates() {
        let t = three()
        #expect(t.tabs.map(\.title) == ["A", "B", "C"])
        #expect(t.active?.title == "C")
        #expect(t.activeIndex == 2)
    }

    /// Switching between tabs and opening a notebook that already has a tab (from the library,
    /// with a new tab id) select that tab where it is: no move, no duplicate. A new notebook goes at
    /// the end, also after the user switched to an earlier tab.
    @Test func switchingAndReopeningKeepOrder() {
        var t = three()
        for id in ["tab-A", "tab-C", "tab-B", "tab-A"] {
            let found = t.activate(id)
            #expect(found)
            #expect(t.tabs.map(\.title) == ["A", "B", "C"])
        }
        var again = tab("B")
        again.id = "tab-B-reopened"
        let reopened = t.open(again)
        #expect(reopened == "tab-B")
        #expect(t.tabs.map(\.id) == ["tab-A", "tab-B", "tab-C"])
        #expect(t.activeIndex == 1)
        t.activate("tab-A")
        t.open(tab("D"))
        #expect(t.tabs.map(\.title) == ["A", "B", "C", "D"])
        #expect(t.activeIndex == 3)
        // Close and reopen: the reopened notebook goes at the end.
        t.close("tab-B")
        t.open(tab("B"))
        #expect(t.tabs.map(\.title) == ["A", "C", "D", "B"])
    }

    @Test func openDedupesByNotebookID() {
        var t = three()
        // Same notebook, renamed and moved since: no second tab, the old tab takes the new path.
        let again = DocumentTab(id: "other", notebookID: "nb-A", path: "School/A2.nibnote", title: "A2",
                                page: PageID("p3"))
        let id = t.open(again)
        #expect(id == "tab-A")
        #expect(t.count == 3)
        #expect(t.active?.path == "School/A2.nibnote")
        #expect(t.active?.title == "A2")
        #expect(t.active?.page == PageID("p3"))
    }

    @Test func openDedupesByPathWithoutID() {
        var t = DocumentTabs()
        t.open(DocumentTab(id: "1", notebookID: nil, path: "X.nibnote", title: "X"))
        t.open(DocumentTab(id: "2", notebookID: nil, path: "x.NIBNOTE", title: "X"))
        #expect(t.count == 1)
        // A later open that knows the id fills it in.
        t.open(DocumentTab(id: "3", notebookID: "nb-x", path: "X.nibnote", title: "X"))
        #expect(t.count == 1)
        #expect(t.tabs[0].notebookID == "nb-x")
    }

    @Test func openKeepsRememberedPageWhenNoneAsked() {
        var t = three()
        t.setPage(PageID("p7"), for: "tab-A")
        t.open(tab("A"))
        #expect(t.active?.page == PageID("p7"))
    }

    @Test func closeActivePicksRightNeighbourThenLeft() {
        var t = three()
        t.activate("tab-B")
        #expect(t.close("tab-B") == "tab-C")
        #expect(t.close("tab-C") == "tab-A")
        #expect(t.close("tab-A") == nil)
        #expect(t.isEmpty)
    }

    @Test func closeInactiveKeepsActive() {
        var t = three()
        #expect(t.close("tab-A") == "tab-C")
        #expect(t.tabs.map(\.title) == ["B", "C"])
        #expect(t.close("missing") == "tab-C")
    }

    @Test func closingLastTabLeavesEditor() {
        var t = DocumentTabs()
        t.open(tab("A"))
        t.showsEditor = true
        t.close("tab-A")
        #expect(!t.showsEditor)
    }

    @Test func closeOthers() {
        var t = three()
        t.closeOthers(keeping: "tab-B")
        #expect(t.tabs.map(\.title) == ["B"])
        #expect(t.activeID == "tab-B")
        t.closeOthers(keeping: "missing")
        #expect(t.tabs.map(\.title) == ["B"])
    }

    @Test func reorderKeepsActive() {
        var t = three()
        t.move(from: 2, to: 0)
        #expect(t.tabs.map(\.title) == ["C", "A", "B"])
        #expect(t.active?.title == "C")
        t.move(from: 0, to: 99)
        #expect(t.tabs.map(\.title) == ["A", "B", "C"])
        t.move(from: 5, to: 0)
        #expect(t.tabs.map(\.title) == ["A", "B", "C"])
    }

    @Test func dragDropIndex() {
        let w = [226.0, 300, 226, 226]
        // Not moved far: stays where it was.
        #expect(DocumentTabs.dropIndex(widths: w, dragging: 1, midX: 376) == 1)
        // Past the middle of the third tab (226 + 300 + 113 = 639): one to the right.
        #expect(DocumentTabs.dropIndex(widths: w, dragging: 1, midX: 650) == 2)
        #expect(DocumentTabs.dropIndex(widths: w, dragging: 1, midX: 5000) == 3)
        #expect(DocumentTabs.dropIndex(widths: w, dragging: 1, midX: -50) == 0)
        #expect(DocumentTabs.dropIndex(widths: w, dragging: 3, midX: 100) == 0)
        #expect(DocumentTabs.dropIndex(widths: w, dragging: 9, midX: 100) == 0)
        // The index feeds move(from:to:) directly.
        var t = three()
        t.move(from: 0, to: DocumentTabs.dropIndex(widths: [226, 226, 226], dragging: 0, midX: 400))
        #expect(t.tabs.map(\.title) == ["B", "A", "C"])
    }

    @Test func dragShiftMakesRoom() {
        // Dragging tab 3 to 1: tabs 1 and 2 slide right.
        #expect(DocumentTabs.dragShift(of: 1, dragging: 3, to: 1, width: 200) == 200)
        #expect(DocumentTabs.dragShift(of: 2, dragging: 3, to: 1, width: 200) == 200)
        #expect(DocumentTabs.dragShift(of: 0, dragging: 3, to: 1, width: 200) == 0)
        // Dragging tab 0 to 2: tabs 1 and 2 slide left, 3 stays.
        #expect(DocumentTabs.dragShift(of: 1, dragging: 0, to: 2, width: 200) == -200)
        #expect(DocumentTabs.dragShift(of: 2, dragging: 0, to: 2, width: 200) == -200)
        #expect(DocumentTabs.dragShift(of: 3, dragging: 0, to: 2, width: 200) == 0)
        #expect(DocumentTabs.dragShift(of: 0, dragging: 0, to: 2, width: 200) == 0)
    }

    @Test func activateUnknownFails() {
        var t = three()
        let missing = t.activate("nope")
        #expect(!missing)
        let found = t.activate("tab-A")
        #expect(found)
        #expect(t.active?.title == "A")
    }

    @Test func reconcileFollowsRenamesAndDropsGoneNotebooks() {
        var t = three()
        t.activate("tab-B")
        let library: [String: (String, String)] = ["nb-A": ("Work/A.nibnote", "A renamed"), "nb-C": ("C.nibnote", "C")]
        let changed = t.reconcile { library[$0.notebookID ?? ""].map { (path: $0.0, title: $0.1) } }
        #expect(changed)
        #expect(t.tabs.map(\.title) == ["A renamed", "C"])
        #expect(t.tabs[0].path == "Work/A.nibnote")
        // B was active and is gone: its right neighbour (C) takes over.
        #expect(t.active?.title == "C")
        #expect(!t.reconcile { ($0.path, $0.title) })
    }

    @Test func reconcileProtectsTheLiveTab() {
        var t = three()
        t.showsEditor = true
        t.reconcile(protecting: "tab-C") { _ in nil }
        #expect(t.tabs.map(\.title) == ["C"])
        #expect(t.showsEditor)
    }

    @Test func removeAllWhere() {
        var t = three()
        t.removeAll { $0.title == "C" }
        #expect(t.tabs.map(\.title) == ["A", "B"])
        #expect(t.active?.title == "B")
    }

    @Test func folderPath() {
        #expect(tab("A").folderPath == "")
        #expect(tab("A", folder: "School/Bio").folderPath == "School/Bio")
        #expect(TabInfo.location(folderPath: "") == "Documents")
        #expect(TabInfo.location(folderPath: "School/Bio") == "Documents \u{203A} School \u{203A} Bio")
        #expect(TabInfo.pages(current: 2, count: 4) == "3 of 4")
        #expect(TabInfo.pages(current: 9, count: 4) == "4 of 4")
        #expect(TabInfo.pages(current: 0, count: 0) == "0")
    }

    // MARK: Persistence (temp directories only, never ~/Library)

    func tempFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "nib-tabs-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: name)
    }

    @Test func fileRoundTrip() throws {
        var t = three()
        t.setPage(PageID("p2"), for: "tab-A")
        t.showsEditor = true
        var file = WindowTabsFile()
        file.set(t, for: "w1", now: Date(timeIntervalSince1970: 1_800_000_000))
        let url = tempFile("window-tabs.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try file.save(to: url)
        let back = WindowTabsFile.load(from: url)
        #expect(back == file)
        var copy = back
        let restored = copy.restore(for: "w1", inUse: [])
        #expect(restored == t)
        #expect(restored.tabs[0].page == PageID("p2"))
        #expect(restored.showsEditor)
    }

    @Test func missingOrBrokenFileIsEmpty() throws {
        let url = tempFile("window-tabs.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(WindowTabsFile.load(from: url).windows.isEmpty)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: url)
        #expect(WindowTabsFile.load(from: url).windows.isEmpty)
    }

    @Test func newWindowAdoptsNewestUnusedList() {
        var file = WindowTabsFile()
        var a = DocumentTabs(); a.open(tab("A"))
        var b = DocumentTabs(); b.open(tab("B"))
        file.set(a, for: "old", now: Date(timeIntervalSince1970: 100))
        file.set(b, for: "newer", now: Date(timeIntervalSince1970: 200))
        // "newer" is open in another window: the new window gets "old".
        let got = file.restore(for: "fresh", inUse: ["newer"])
        #expect(got.active?.title == "A")
        #expect(file.windows["old"] == nil)
        #expect(file.windows["fresh"]?.tabs == a)
        // Nothing left to adopt.
        #expect(file.restore(for: "another", inUse: ["newer", "fresh"]).isEmpty)
    }

    @Test func emptyListRemovesWindowAndOldWindowsArePruned() {
        var file = WindowTabsFile()
        var t = DocumentTabs(); t.open(tab("A"))
        for i in 0..<(WindowTabsFile.maxWindows + 3) {
            file.set(t, for: "w\(i)", now: Date(timeIntervalSince1970: Double(i)))
        }
        #expect(file.windows.count == WindowTabsFile.maxWindows)
        #expect(file.windows["w0"] == nil)
        #expect(file.windows["w10"] != nil)
        file.set(DocumentTabs(), for: "w10")
        #expect(file.windows["w10"] == nil)
    }

    @Test func readOnlyNotebooksRoundTrip() throws {
        var r = ReadOnlyNotebooks()
        r.set("nb-1", readOnly: true)
        r.set("nb-2", readOnly: true)
        r.set("nb-2", readOnly: false)
        let url = tempFile("read-only-notebooks.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try r.save(to: url)
        let back = ReadOnlyNotebooks.load(from: url)
        #expect(back == r)
        #expect(back.contains("nb-1"))
        #expect(!back.contains("nb-2"))
        #expect(ReadOnlyNotebooks.load(from: tempFile("none.json")).ids.isEmpty)
    }

    @Test func notebookPlacesRoundTripAndPruneOldest() throws {
        var p = NotebookPlaces()
        let spot = DocumentTab.Spot(zoom: 1.5, x: 10, y: 220)
        p.set(.init(page: PageID("p7"), index: 6, spot: spot, savedAt: Date(timeIntervalSince1970: 1)), for: "nb-1")
        let url = tempFile("notebook-places.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try p.save(to: url)
        let back = NotebookPlaces.load(from: url)
        #expect(back == p)
        #expect(back.place(for: "nb-1")?.page == PageID("p7"))
        #expect(back.place(for: "nb-1")?.spot == spot)
        #expect(back.place(for: nil) == nil)
        #expect(NotebookPlaces.load(from: tempFile("none.json")).places.isEmpty)
        for i in 0..<(NotebookPlaces.maxPlaces + 2) {
            p.set(.init(page: PageID("p"), index: 0, spot: nil, savedAt: Date(timeIntervalSince1970: Double(10 + i))), for: "n\(i)")
        }
        #expect(p.places.count == NotebookPlaces.maxPlaces)
        #expect(p.place(for: "nb-1") == nil)
        #expect(p.place(for: "n0") == nil)
        #expect(p.place(for: "n\(NotebookPlaces.maxPlaces + 1)") != nil)
    }
}
