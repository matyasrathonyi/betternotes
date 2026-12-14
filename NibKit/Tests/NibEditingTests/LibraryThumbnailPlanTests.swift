import Testing
import NibEditing
import NibFormat

/// Close renders only the library thumbnails that changed. A small notebook model (pages with a content
/// version, `thumbs/` files holding the version they were drawn from) runs the old and the new close rule
/// side by side.
@Suite struct LibraryThumbnailPlanTests {
    /// One notebook between sessions: page order, bookmarks, each page's content version and the version
    /// each thumbnail file was drawn from.
    struct Notebook {
        var order: [PageID]
        var bookmarked: [PageID]
        var content: [PageID: Int] = [:]
        var files: [PageID: Int] = [:]
        var nextID = 0

        init(pages: Int, bookmarks: [Int]) {
            let order = (0..<pages).map { PageID("p\($0)") }
            self.order = order
            nextID = pages
            bookmarked = bookmarks.map { order[$0] }
            for id in order { content[id] = 0 }
            // Every listed page has a file drawn from its content (the state a close leaves).
            for id in listed { files[id] = 0 }
        }

        var listed: [PageID] { LibraryThumbnailPlan.pages(first: order.first, bookmarked: bookmarked) }

        mutating func newPage(at index: Int) -> PageID {
            let id = PageID("p\(nextID)")
            nextID += 1
            order.insert(id, at: index)
            content[id] = 0
            return id
        }
    }

    /// One session: what the user did, then close with the given rule. Returns the pages rendered.
    struct Session {
        var notebook: Notebook
        let listedAtOpen: Set<PageID>
        var changed = Set<PageID>()
        var sessionEdited = false

        init(_ notebook: Notebook) {
            self.notebook = notebook
            listedAtOpen = Set(notebook.listed)
        }

        mutating func edit(_ index: Int) {
            let id = notebook.order[index]
            notebook.content[id, default: 0] += 1
            changed.insert(id)
            sessionEdited = true
        }

        /// Undo of the last edit: the content goes back, the page still counts as changed (the session
        /// cannot tell an undo back to the start from a new change).
        mutating func undoEdit(_ index: Int) {
            let id = notebook.order[index]
            notebook.content[id, default: 0] -= 1
            changed.insert(id)
            sessionEdited = true
        }

        /// Bookmarks go through the package directly: under the old rule they did not count as an edit.
        mutating func setBookmark(_ index: Int, _ on: Bool) {
            let id = notebook.order[index]
            notebook.bookmarked.removeAll { $0 == id }
            if on { notebook.bookmarked.append(id) }
        }

        mutating func move(_ from: Int, to: Int) {
            let id = notebook.order.remove(at: from)
            notebook.order.insert(id, at: to)
            sessionEdited = true
        }

        mutating func delete(_ index: Int) {
            let id = notebook.order.remove(at: index)
            notebook.bookmarked.removeAll { $0 == id }
            sessionEdited = true
        }

        mutating func insert(at index: Int) {
            let id = notebook.newPage(at: index)
            changed.insert(id)
            sessionEdited = true
        }

        mutating func deleteFile(_ index: Int) { notebook.files[notebook.order[index]] = nil }

        /// Closes with the new rule (`new`) or the old one. Rendered files take the page's current content.
        mutating func close(new: Bool) -> [PageID] {
            var rendered: [PageID] = []
            for id in notebook.listed {
                let exists = notebook.files[id] != nil
                let render = new
                    ? LibraryThumbnailPlan.needsRender(id, changed: changed, listedAtOpen: listedAtOpen, fileExists: exists)
                    : LibraryThumbnailPlan.neededUnderPreviousRule(sessionEdited: sessionEdited, fileExists: exists)
                if render {
                    notebook.files[id] = notebook.content[id]
                    rendered.append(id)
                }
            }
            return rendered
        }

        /// Listed pages whose file shows something other than the page now.
        var stale: [PageID] { notebook.listed.filter { notebook.files[$0] != notebook.content[$0] } }
    }

    /// 200 pages, 24 bookmarks (pages 2, 4, ..., 48): page 150 is not bookmarked, page 10 is.
    static func big() -> Notebook { Notebook(pages: 200, bookmarks: Array(stride(from: 2, through: 48, by: 2))) }

    typealias Case = (name: String, start: Notebook, steps: (inout Session) -> Void)

    static var cases: [Case] { [
        ("edit page 150 (not bookmarked), 24 bookmarks", big(), { $0.edit(150) }),
        ("edit page 150 when it is bookmarked, 24 bookmarks",
         Notebook(pages: 200, bookmarks: Array(stride(from: 2, through: 46, by: 2)) + [150]), { $0.edit(150) }),
        ("edit the cover page (page 1)", big(), { $0.edit(0) }),
        ("edit a bookmarked page", big(), { $0.edit(10) }),
        ("add a bookmark (page edited in an earlier session)", Notebook(pages: 200, bookmarks: [2, 4]), {
            $0.setBookmark(7, true)
        }),
        ("remove a bookmark", big(), { $0.setBookmark(10, false) }),
        ("move page 6 to the front (new cover)", big(), { $0.move(5, to: 0) }),
        ("move a bookmarked page to the front", big(), { $0.move(2, to: 0) }),
        ("delete the cover page", big(), { $0.delete(0) }),
        ("insert a page at the front", big(), { $0.insert(at: 0) }),
        ("edit the cover, then undo back", big(), { $0.edit(0); $0.undoEdit(0) }),
        ("open and close without edits", big(), { _ in }),
        ("cover thumbnail file missing, no edits", big(), { $0.deleteFile(0) }),
        ("bookmark file missing, edit page 150", big(), { $0.deleteFile(10); $0.edit(150) }),
    ] }

    @Test func rendersOnlyWhatChangedAndNeverLeavesAStaleThumbnail() {
        var rows = ["| Case | Renders, previous rule | Renders | Stale |", "|---|---|---|---|"]
        var totalOld = 0, totalNew = 0
        for c in Self.cases {
            var start = c.start
            // "add a bookmark": page 8 was edited in an earlier session while it was not listed, so its
            // old file is stale (the case the open-list rule exists for).
            if c.name.hasPrefix("add a bookmark") {
                start.files[start.order[7]] = 0
                start.content[start.order[7]] = 1
            }
            var old = Session(start), new = Session(start)
            c.steps(&old)
            c.steps(&new)
            let before = old.close(new: false), after = new.close(new: true)
            totalOld += before.count
            totalNew += after.count
            rows.append("| \(c.name) | \(before.count) | \(after.count) | \(new.stale.count) |")
            #expect(new.stale.isEmpty, "\(c.name): stale \(new.stale)")
            // Every page the new rule renders, the old one rendered too or left stale.
            #expect(Set(after).isSubset(of: Set(before).union(Set(old.stale))), "\(c.name)")
        }
        rows.append("| total | \(totalOld) | \(totalNew) | |")
        print(rows.joined(separator: "\n"))
        let counts = Dictionary(uniqueKeysWithValues: Self.cases.map { c -> (String, Int) in
            var s = Session(c.start)
            c.steps(&s)
            return (c.name, s.close(new: true).count)
        })
        #expect(counts["edit page 150 (not bookmarked), 24 bookmarks"] == 0)
        #expect(counts["edit page 150 when it is bookmarked, 24 bookmarks"] == 1)
        #expect(counts["edit the cover page (page 1)"] == 1)
        #expect(counts["edit a bookmarked page"] == 1)
        #expect(counts["remove a bookmark"] == 0)
        #expect(counts["move page 6 to the front (new cover)"] == 1)
        #expect(counts["move a bookmarked page to the front"] == 0)
        #expect(counts["delete the cover page"] == 1)
        #expect(counts["insert a page at the front"] == 1)
        #expect(counts["edit the cover, then undo back"] == 1)
        #expect(counts["open and close without edits"] == 0)
        #expect(counts["cover thumbnail file missing, no edits"] == 1)
        #expect(counts["bookmark file missing, edit page 150"] == 1)
    }

    /// Many sessions in a row on one notebook, random steps, the new rule only: after every close each
    /// listed page's file shows the page as it is (seeded, so a failure repeats).
    @Test func randomSessionsKeepEveryListedThumbnailCurrent() {
        var rng = SplitMix(seed: 0x5EED_0058)
        var notebook = Notebook(pages: 40, bookmarks: [3, 9, 17])
        for session in 0..<400 {
            var s = Session(notebook)
            for _ in 0..<Int(rng.next() % 6) {
                let count = s.notebook.order.count
                let i = Int(rng.next() % UInt64(count))
                switch rng.next() % 7 {
                case 0, 1: s.edit(i)
                case 2: s.setBookmark(i, !s.notebook.bookmarked.contains(s.notebook.order[i]))
                case 3: s.move(i, to: Int(rng.next() % UInt64(count)))
                case 4: if count > 2 { s.delete(i) }
                case 5: s.insert(at: Int(rng.next() % UInt64(count + 1)))
                default: s.deleteFile(i)
                }
            }
            _ = s.close(new: true)
            #expect(s.stale.isEmpty, "session \(session): stale \(s.stale)")
            notebook = s.notebook
        }
    }

    @Test func listIsFirstPageThenTwentyFourBookmarksWithoutRepeats() {
        let ids = (0..<30).map { PageID("b\($0)") }
        #expect(LibraryThumbnailPlan.pages(first: ids[0], bookmarked: ids) == Array(ids.prefix(24)))
        #expect(LibraryThumbnailPlan.pages(first: PageID("c"), bookmarked: ids).count == 25)
        #expect(LibraryThumbnailPlan.pages(first: nil, bookmarked: []) == [])
    }

    struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E9B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
