import Testing
@testable import NibStore

@Suite struct LibraryOutlineTests {
    typealias Row = LibraryOutline.Row
    let folders = ["Work", "School", "School/Year 9", "School/Year 9/Essays", "School/Year 10", "Archive"]

    private func rows(_ expanded: Set<String>, vaults: Bool = false) -> [Row] {
        LibraryOutline.lines(folders: folders, expanded: expanded, showsVaults: vaults).map(\.row)
    }

    private func key(_ k: LibraryOutline.Key, _ from: Row, _ expanded: Set<String>) -> LibraryOutline.Move {
        LibraryOutline.key(k, from: from, folders: folders, expanded: expanded, showsVaults: false)
    }

    @Test func linesFollowTheOpenFolders() {
        #expect(rows([]) == [.documents, .favorites, .recents, .trash])
        #expect(rows([""], vaults: true) == [.documents, .folder("Archive"), .folder("School"), .folder("Work"),
                                             .favorites, .recents, .vaults, .trash])
        #expect(rows(["", "School"]) == [.documents, .folder("Archive"), .folder("School"), .folder("School/Year 9"),
                                         .folder("School/Year 10"), .folder("Work"), .favorites, .recents, .trash])
        // A folder open inside a closed one stays hidden, and comes back open with its parent.
        #expect(rows(["", "School/Year 9"]).contains(.folder("School/Year 9/Essays")) == false)
        let lines = LibraryOutline.lines(folders: folders, expanded: ["", "School", "School/Year 9"], showsVaults: false)
        let essays = lines.first { $0.row == .folder("School/Year 9/Essays") }
        #expect(essays?.depth == 3)
        #expect(lines.first { $0.row == .folder("School") }?.hasChildren == true)
        #expect(lines.first { $0.row == .folder("Work") }?.hasChildren == false)
        #expect(lines.first { $0.row == .documents }?.isExpanded == true)
    }

    @Test func upAndDownMoveAVisibleLine() {
        let open: Set<String> = ["", "School"]
        #expect(key(.down, .documents, open).select == .folder("Archive"))
        #expect(key(.down, .folder("School"), open).select == .folder("School/Year 9"))
        #expect(key(.up, .folder("Work"), open).select == .folder("School/Year 10"))
        #expect(key(.down, .folder("Work"), open).select == .favorites)
        #expect(key(.down, .favorites, open).select == .recents)
        #expect(key(.up, .trash, open).select == .recents)
        #expect(key(.down, .trash, open).select == nil)
        #expect(key(.up, .documents, open).select == nil)
        #expect(key(.up, .documents, open).expanded == open)
    }

    @Test func rightOpensThenGoesIn() {
        let first = key(.right, .folder("School"), [""])
        #expect(first.select == nil)
        #expect(first.expanded == ["", "School"])
        #expect(key(.right, .folder("School"), first.expanded).select == .folder("School/Year 9"))
        // A folder with no folders inside: nothing.
        #expect(key(.right, .folder("Work"), [""]) == LibraryOutline.Move(select: nil, expanded: [""]))
        #expect(key(.right, .favorites, [""]).select == nil)
    }

    @Test func leftClosesThenGoesOut() {
        let closed = key(.left, .folder("School"), ["", "School"])
        #expect(closed.select == nil)
        #expect(closed.expanded == [""])
        #expect(key(.left, .folder("School/Year 9"), ["", "School"]).select == .folder("School"))
        #expect(key(.left, .folder("School"), [""]).select == .documents)
        #expect(key(.left, .documents, [""]).expanded == [])
        #expect(key(.left, .documents, []).select == nil)
    }

    @Test func aHiddenFolderStartsFromTheRowThatShowsIt() {
        // School is closed while Year 9 shows on the right.
        #expect(LibraryOutline.visible(.folder("School/Year 9"), in: LibraryOutline.lines(folders: folders, expanded: [""], showsVaults: false)) == .folder("School"))
        #expect(key(.down, .folder("School/Year 9"), [""]).select == .folder("School"))
        #expect(key(.right, .folder("School/Year 9/Essays"), [""]).select == .folder("School"))
        #expect(key(.right, .folder("School/Year 9/Essays"), [""]).expanded == ["", "School"])
    }

    @Test func revealingOpensAncestorsOnly() {
        #expect(LibraryOutline.revealing("School/Year 9/Essays", in: ["Work"]) == ["", "Work", "School", "School/Year 9"])
        #expect(LibraryOutline.revealing("", in: []) == [])
    }

    @Test func renamedFoldersKeepTheirOpenInsides() {
        let open: Set<String> = ["", "School", "School/Year 9", "Schoolwork"]
        #expect(LibraryOutline.renamed(open, from: "School", to: "Uni") == ["", "Uni", "Uni/Year 9", "Schoolwork"])
        #expect(LibraryFolderTree.replacingPrefix("School", with: "Uni", in: "Schoolwork") == nil)
        #expect(LibraryFolderTree.parent(of: "School/Year 9") == "School")
        #expect(LibraryFolderTree.parent(of: "School") == "")
    }

    /// Tags come after Trash under their heading, each with its count; the arrows pass over the heading.
    @Test func tagsFollowTrashUnderTheirHeading() {
        let tags: [(name: String, count: Int)] = [(name: "school", count: 3), (name: "trip", count: 1)]
        let lines = LibraryOutline.lines(folders: [], expanded: [], showsVaults: false, tags: tags)
        #expect(lines.map(\.row) == [.documents, .favorites, .recents, .trash, .tagsHeader, .tag("school"), .tag("trip")])
        #expect(lines.last?.count == 1)
        #expect(lines.first { $0.row == .trash }?.count == nil)
        // No tags: no heading.
        #expect(!LibraryOutline.lines(folders: [], expanded: [], showsVaults: false).contains { $0.row == .tagsHeader })
        let down = LibraryOutline.key(.down, from: .trash, folders: [], expanded: [], showsVaults: false, tags: tags)
        #expect(down.select == .tag("school"))
        let up = LibraryOutline.key(.up, from: .tag("school"), folders: [], expanded: [], showsVaults: false, tags: tags)
        #expect(up.select == .trash)
        let last = LibraryOutline.key(.down, from: .tag("trip"), folders: [], expanded: [], showsVaults: false, tags: tags)
        #expect(last.select == nil)
    }
}
