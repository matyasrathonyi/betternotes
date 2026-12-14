import Testing
@testable import NibStore

@Suite struct LibraryFolderTreeTests {
    let folders = ["Work", "School", "School/Maths", "School/Art", "School/Maths/Year 10", "School/Maths/Year 9",
                   "work notes"]

    @Test func childrenAreDirectAndSortedLikeFinder() {
        #expect(LibraryFolderTree.children(of: "", in: folders) == ["School", "Work", "work notes"])
        #expect(LibraryFolderTree.children(of: "School", in: folders) == ["School/Art", "School/Maths"])
        #expect(LibraryFolderTree.children(of: "School/Maths", in: folders)
                == ["School/Maths/Year 9", "School/Maths/Year 10"])
        #expect(LibraryFolderTree.children(of: "Work", in: folders).isEmpty)
    }

    @Test func chainIsTheNavigationStack() {
        #expect(LibraryFolderTree.chain(to: "").isEmpty)
        #expect(LibraryFolderTree.chain(to: "School") == ["School"])
        #expect(LibraryFolderTree.chain(to: "School/Maths/Year 9") == ["School", "School/Maths", "School/Maths/Year 9"])
        #expect(LibraryFolderTree.ancestors(of: "School/Maths/Year 9") == ["School", "School/Maths"])
        #expect(LibraryFolderTree.name("School/Maths") == "Maths")
    }
}
