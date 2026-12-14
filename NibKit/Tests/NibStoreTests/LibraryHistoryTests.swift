import Testing
@testable import NibStore

@Suite struct LibraryHistoryTests {
    @Test func backAndForwardRetraceThePlacesShown() {
        var h = LibraryHistory<String>()
        h.arrived(at: "Documents")
        #expect(!h.canGoBack)
        h.arrived(at: "School")
        h.arrived(at: "School/Year 9")
        #expect(h.goBack() == "School")
        h.arrived(at: "School") // the window follows Back: not recorded again
        #expect(h.canGoForward)
        #expect(h.goBack() == "Documents")
        h.arrived(at: "Documents")
        #expect(h.goBack() == nil)
        #expect(h.goForward() == "School")
        h.arrived(at: "School")
        #expect(h.goForward() == "School/Year 9")
        h.arrived(at: "School/Year 9")
        #expect(!h.canGoForward)
    }

    @Test func aNewPlaceClearsForward() {
        var h = LibraryHistory<String>()
        for p in ["Documents", "School", "Work"] { h.arrived(at: p) }
        _ = h.goBack()
        h.arrived(at: "School")
        h.arrived(at: "Favorites")
        #expect(!h.canGoForward)
        #expect(h.back == ["Documents", "School"])
        // The same place again is no step.
        h.arrived(at: "Favorites")
        #expect(h.back == ["Documents", "School"])
    }

    @Test func goneAndLimitedPlaces() {
        var h = LibraryHistory<String>(limit: 3)
        for p in ["A", "B", "A", "C", "D", "E"] { h.arrived(at: p) }
        #expect(h.back == ["A", "C", "D"])
        h.removeAll { $0 == "C" }
        #expect(h.back == ["A", "D"])
        var g = LibraryHistory<String>()
        for p in ["A", "B", "A"] { g.arrived(at: p) }
        g.removeAll { $0 == "B" }
        // No Back step to where the window is.
        #expect(g.back.isEmpty)
    }

    @Test func theFolderShownGoesToo() {
        var h = LibraryHistory<String>()
        for p in ["Documents", "School", "School/Year 9"] { h.arrived(at: p) }
        // Year 9 goes to the Trash; the window falls back to School.
        h.removeAll { $0.hasPrefix("School/Year 9") }
        h.arrived(at: "School")
        #expect(h.back == ["Documents"])
        #expect(h.goBack() == "Documents")
        h.arrived(at: "Documents")
        #expect(h.goForward() == "School")
    }
}
