import Testing
import NibFormat
@testable import NibEditing

@Suite struct BookmarkConversionTests {
    @Test func addsAnItemPerBookmarkedPageNotYetInTheOutline() {
        var m = Manifest(title: "T")
        m.pages = (0..<5).map { i in Page(id: PageID(), size: .a4, paper: .blank, bookmarked: i == 1 || i == 3 || i == 4) }
        m.outline = [OutlineEntry(title: "Intro", pageId: m.pages[0].id,
                                  children: [OutlineEntry(title: "Four", pageId: m.pages[3].id)])]
        let (outline, added) = BookmarkConversion.converted(m)
        #expect(added == 2)
        #expect(outline.map(\.title) == ["Intro", "Page 2", "Page 5"])
        #expect(outline[1].pageId == m.pages[1].id)
        m.outline = outline
        #expect(BookmarkConversion.converted(m).added == 0)
    }
}
