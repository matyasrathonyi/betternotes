import Testing
import NibEditing

@Suite struct InkExportNamingTests {
    @Test func pageAndFolderNames() {
        #expect(InkExportNaming.pageFile(title: "Physics", pageIndex: 2) == "Physics - Page 3.json")
        #expect(InkExportNaming.folder(title: "Physics") == "Physics (Nib Ink)")
    }

    @Test func folderFilesSortInPageOrder() {
        let three = InkExportNaming.folderFiles(pageCount: 3)
        #expect(three == ["Page 001.json", "Page 002.json", "Page 003.json"])
        let many = InkExportNaming.folderFiles(pageCount: 1200)
        #expect(many.first == "Page 0001.json" && many.last == "Page 1200.json")
        #expect(many.sorted() == many)
        #expect(InkExportNaming.folderFiles(pageCount: 0).isEmpty)
    }
}
