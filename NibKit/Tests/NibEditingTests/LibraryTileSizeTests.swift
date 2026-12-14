import Testing
import NibEditing

@Suite struct LibraryTileSizeTests {
    @Test func defaultIsTodaysTiles() {
        #expect(LibraryTileSize.scale(LibraryTileSize.defaultStep) == 1)
        #expect(LibraryTileSize.step(stored: nil) == LibraryTileSize.defaultStep)
        #expect(LibraryTileSize.step(stored: -1) == LibraryTileSize.defaultStep)
        #expect(LibraryTileSize.step(stored: 99) == LibraryTileSize.defaultStep)
        #expect(LibraryTileSize.step(stored: 0) == 0)
    }

    @Test func stepsGrowAndStopAtTheEnds() {
        let s = LibraryTileSize.scales
        #expect(s == s.sorted() && Set(s).count == s.count)
        #expect(s.first! >= 0.5 && s.last! <= 2)
        var step = LibraryTileSize.defaultStep
        var seen = [LibraryTileSize.scale(step)]
        while let next = LibraryTileSize.step(after: .bigger, from: step) {
            step = next
            seen.append(LibraryTileSize.scale(step))
        }
        #expect(step == s.count - 1)
        #expect(seen == Array(s[LibraryTileSize.defaultStep...]))
        #expect(LibraryTileSize.step(after: .bigger, from: step) == nil)
        while let next = LibraryTileSize.step(after: .smaller, from: step) { step = next }
        #expect(step == 0)
        #expect(LibraryTileSize.step(after: .smaller, from: 0) == nil)
    }

    @Test func actualSizeGoesBackToTheDefault() {
        #expect(LibraryTileSize.step(after: .actualSize, from: 0) == LibraryTileSize.defaultStep)
        #expect(LibraryTileSize.step(after: .actualSize, from: LibraryTileSize.scales.count - 1) == LibraryTileSize.defaultStep)
        #expect(LibraryTileSize.step(after: .actualSize, from: LibraryTileSize.defaultStep) == nil)
    }
}
