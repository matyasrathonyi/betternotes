import CoreGraphics
import Foundation
import Testing
import NibEditing
import NibFormat

@Suite struct ToolStateTests {
    @Test func defaultsMatchTheSlots() {
        let s = ToolState()
        #expect(s.tool == .pen)
        #expect(s.penType == .fountain)
        #expect(s.fingerDraws)
        #expect(s.pen.widths.count == 3 && s.pen.colors.count == 3)
        #expect(s.pen.color == RGBA(hex: "#1E1B1BFF"))
        #expect(s.activePreset == s.pen)
    }

    @Test func selectionFollowsTheActiveTool() {
        var s = ToolState()
        s.selectWidth(2)
        s.selectColor(0)
        #expect(s.pen.widthIndex == 2 && s.pen.colorIndex == 0)
        s.tool = .highlighter
        s.selectWidth(0)
        s.selectColor(1)
        #expect(s.highlighter.widthIndex == 0 && s.highlighter.colorIndex == 1)
        #expect(s.pen.widthIndex == 2)
        s.tool = .eraser
        s.selectWidth(2)
        s.selectColor(2)
        #expect(s.eraserSizeIndex == 2)
        #expect(s.eraserSize == ToolState.defaultEraserSizes[2])
        #expect(s.activePreset == nil)
        s.selectWidth(7)
        #expect(s.eraserSizeIndex == 2)
    }

    @Test func customColorReplacesTheSelectedSlotOnly() {
        var s = ToolState()
        s.selectColor(1)
        s.setSelectedColor(RGBA(hex: "#00FF00FF")!)
        #expect(s.pen.colors[1] == RGBA(hex: "#00FF00FF"))
        #expect(s.pen.colors[0] == ToolState.defaultPen.colors[0])
        #expect(s.highlighter == ToolState.defaultHighlighter)
    }

    @Test func storeRoundTripsAndRepairsBadData() throws {
        let test = TestDefaults()
        let defaults = test.defaults
        defer { test.cleanUp() }
        let store = ToolStateStore(key: "tools")
        #expect(store.load(from: defaults) == ToolState())

        var s = ToolState(tool: .eraser, penType: .brush, eraserMode: .stroke, fingerDraws: false)
        s.pen.colorIndex = 1
        store.save(s, to: defaults)
        #expect(store.load(from: defaults) == s)

        let broken = ##"{"tool":"pen","penType":"ball","pen":{"widths":[2],"colors":[],"widthIndex":9,"colorIndex":-3},"highlighter":{"widths":[1,2,3,4],"colors":["#FFFFFFFF","#000000FF","#FF0000FF"],"widthIndex":0,"colorIndex":0},"eraserMode":"standard","eraserSizes":[],"eraserSizeIndex":5,"fingerDraws":true}"##
        defaults.set(Data(broken.utf8), forKey: "tools")
        let repaired = store.load(from: defaults)
        #expect(repaired.penType == .ball)
        #expect(repaired.pen.widths == [2, ToolState.defaultPen.widths[1], ToolState.defaultPen.widths[2]])
        #expect(repaired.pen.colors == ToolState.defaultPen.colors)
        #expect(repaired.pen.widthIndex == 2 && repaired.pen.colorIndex == 0)
        // Widths are clamped to the highlighter's range (7.5 to 60).
        #expect(repaired.highlighter.widths == [7.5, 7.5, 7.5])
        #expect(repaired.eraserSizes == ToolState.defaultEraserSizes)
        #expect(repaired.eraserSizeIndex == 2)

        defaults.set(Data("garbage".utf8), forKey: "tools")
        #expect(store.load(from: defaults) == ToolState())
    }
}

@Suite struct PageLayoutTests {
    let letter = CGSize(width: 612, height: 792)

    @Test func stacksPagesWithGapsAndCentresNarrowPages() {
        let l = PageLayout(sizes: [letter, CGSize(width: 400, height: 300), letter], gap: 20)
        #expect(l.size == CGSize(width: 612, height: 792 + 20 + 300 + 20 + 792))
        #expect(l.rects[0] == CGRect(x: 0, y: 0, width: 612, height: 792))
        #expect(l.rects[1] == CGRect(x: 106, y: 812, width: 400, height: 300))
        #expect(l.rects[2].minY == 1132)
        #expect(PageLayout(sizes: []).size == .zero)
    }

    @Test func fitScaleFitsTheFirstPage() {
        let l = PageLayout(sizes: [letter, letter])
        // Landscape iPad: height limits.
        #expect(abs(l.fitScale(viewport: CGSize(width: 1300, height: 634)) - 634.0 / 792) < 1e-9)
        // Portrait: width limits.
        #expect(abs(l.fitScale(viewport: CGSize(width: 800, height: 2000)) - 800.0 / 612) < 1e-9)
        #expect(PageLayout(sizes: []).fitScale(viewport: CGSize(width: 10, height: 10)) == 1)
    }

    @Test func visibleRangeAddsOnePageEachSide() {
        let l = PageLayout(sizes: Array(repeating: letter, count: 10), gap: 16)
        #expect(l.visibleRange(top: 0, bottom: 500) == 0...1)
        #expect(l.visibleRange(top: 900, bottom: 1500) == 0...2)
        #expect(l.visibleRange(top: 900, bottom: 1500, extra: 0) == 1...1)
        #expect(l.visibleRange(top: 99_999, bottom: 100_500) == 8...9)
        #expect(l.visibleRange(top: -500, bottom: -10) == 0...1)
        #expect(PageLayout(sizes: []).visibleRange(top: 0, bottom: 10) == nil)
    }

    @Test func defaultGapIsStandard() {
        #expect(PageLayout(sizes: [letter, letter]).rects[1].minY == 792 + PageLayout.standardGap)
    }

    /// The binary searches agree with a plain scan on a long notebook of mixed sizes.
    @Test func lookupsMatchALinearScan() {
        let sizes = (0..<900).map { i in i % 7 == 0 ? CGSize(width: 792, height: 612) : letter }
        let l = PageLayout(sizes: sizes)
        for y in stride(from: CGFloat(-100), through: l.size.height + 100, by: 97) {
            let linear = l.rects.firstIndex { y < $0.maxY + l.gap } ?? l.rects.count - 1
            #expect(l.pageIndex(atY: y) == linear)
            let bottom = y + 700
            let first = l.rects.firstIndex { $0.maxY >= y }
            let expected: ClosedRange<Int>
            if let first {
                let last = l.rects.lastIndex { $0.minY <= bottom } ?? first
                expected = max(0, min(first, last) - 1)...min(l.count - 1, max(first, last) + 1)
            } else {
                expected = (l.count - 2)...(l.count - 1)
            }
            #expect(l.visibleRange(top: y, bottom: bottom) == expected)
        }
    }

    @Test func pageIndexAtY() {
        let l = PageLayout(sizes: Array(repeating: letter, count: 3), gap: 16)
        #expect(l.pageIndex(atY: -5) == 0)
        #expect(l.pageIndex(atY: 800) == 0)
        #expect(l.pageIndex(atY: 809) == 1)
        #expect(l.pageIndex(atY: 10_000) == 2)
    }
}
