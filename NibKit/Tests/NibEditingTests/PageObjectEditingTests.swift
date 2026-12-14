import CoreGraphics
import Foundation
import NibFormat
import Testing
@testable import NibEditing

@Suite struct PageObjectEditingTests {
    let page = PageID("P1")

    func text(_ id: String, _ s: String = "Hi", frame: Rect = Rect(x: 10, y: 10, w: 100, h: 30)) -> PageItem {
        .text(TextObject(header: ObjectHeader(id: id, z: "a0", frame: frame), text: s, style: TextRuns.defaultStyle))
    }

    func image(_ id: String) -> PageItem {
        .image(ImageObject(header: ObjectHeader(id: id, z: "a0", frame: Rect(x: 0, y: 0, w: 50, h: 40)),
                           asset: "assets/x.png", pixelSize: Size(w: 100, h: 80)))
    }

    func order(_ o: PageObjects) -> [String] { o.layers[0].sortedItems.map(\.id) }

    /// A paste into another notebook rewrites image assets to the copies made
    /// there, and leaves out images whose asset could not be copied.
    @Test func rehomingAssetsRewritesOrDropsImages() {
        var other = ImageObject(header: ObjectHeader(id: "C", z: "a0", frame: Rect(x: 0, y: 0, w: 5, h: 5)),
                                asset: "assets/y.jpg", pixelSize: Size(w: 10, h: 10))
        other.alt = "kept"
        let items: [(item: PageItem, aboveInk: Bool)] = [(text("A"), false), (image("B"), true), (.image(other), false),
                                                         (image("D"), false)]
        #expect(PageObjectEditing.assets(of: items) == ["assets/x.png", "assets/y.jpg"])
        let r = PageObjectEditing.rehomingAssets(items, ["assets/x.png": "assets/x2.png"])
        #expect(r.dropped == 1)
        #expect(r.items.map(\.item.id) == ["A", "B", "D"])
        #expect(r.items.map(\.aboveInk) == [false, true, false])
        for entry in r.items {
            if case .image(let i) = entry.item { #expect(i.asset == "assets/x2.png") }
        }
    }

    /// A retried text commit replaces the box, or adds it back when it is gone.
    @Test func upsertReplacesOrAdds() throws {
        var o = PageObjects.empty(pageId: page)
        try PageObjectEditing.insert(text("A", "old"), into: &o)
        guard case .text(var edited)? = PageObjectEditing.item("A", in: o) else { Issue.record("A missing"); return }
        edited.text = "new"
        try PageObjectEditing.upsert(.text(edited), into: &o)
        #expect(order(o) == ["A", "ink-default"])
        guard case .text(let t)? = PageObjectEditing.item("A", in: o) else { Issue.record("A missing"); return }
        #expect(t.text == "new")
        try PageObjectEditing.upsert(text("B", "back"), into: &o)
        #expect(order(o) == ["A", "B", "ink-default"])
    }

    @Test func newObjectsGoBelowTheInkInOrder() throws {
        var o = PageObjects.empty(pageId: page)
        try PageObjectEditing.insert(text("A"), into: &o)
        try PageObjectEditing.insert(image("B"), into: &o)
        #expect(order(o) == ["A", "B", "ink-default"])
        #expect(PageObjectEditing.drawable(o).map(\.aboveInk) == [false, false])
        #expect(PageObjectEditing.lassoObjects(o).map(\.id) == ["A", "B"])
        try PageObjectEditing.insert(text("C"), into: &o, placement: .aboveInk)
        #expect(order(o) == ["A", "B", "ink-default", "C"])
        #expect(PageObjectEditing.hasObjects(o))
        #expect(!PageObjectEditing.hasObjects(.empty(pageId: page)))
    }

    @Test func frontAndBackCrossTheInk() throws {
        var o = PageObjects.empty(pageId: page)
        for id in ["A", "B", "C"] { try PageObjectEditing.insert(text(id), into: &o) }
        try PageObjectEditing.bringToFront(["A", "B"], in: &o)
        #expect(order(o) == ["C", "ink-default", "A", "B"])
        try PageObjectEditing.sendToBack(["B"], in: &o)
        #expect(order(o) == ["B", "C", "ink-default", "A"])
        #expect(PageObjectEditing.drawable(o).map(\.aboveInk) == [false, false, true])
    }

    /// Front keeps a filled ink shape's fill under the ink, on top of the objects there.
    @Test func frontKeepsBelowInkIDsUnderTheInk() throws {
        var o = PageObjects.empty(pageId: page)
        for id in ["A", "B", "C"] { try PageObjectEditing.insert(text(id), into: &o) }
        try PageObjectEditing.bringToFront(["A", "B"], in: &o, belowInk: ["A"])
        #expect(order(o) == ["C", "A", "ink-default", "B"])
    }

    @Test func duplicateGetsNewIDsOffsetAndSitsAboveItsSource() throws {
        var o = PageObjects.empty(pageId: page)
        try PageObjectEditing.insert(text("A"), into: &o)
        try PageObjectEditing.insert(image("B"), into: &o)
        let ids = try PageObjectEditing.duplicate(["A"], in: &o, offset: CGVector(dx: 20, dy: 20))
        #expect(ids.count == 1 && ids[0] != "A")
        #expect(order(o) == ["A", ids[0], "B", "ink-default"])
        let copy = try #require(PageObjectEditing.item(ids[0], in: o))
        #expect(PageObjectEditing.header(of: copy)?.frame == Rect(x: 30, y: 30, w: 100, h: 30))
    }

    @Test func pasteKeepsTheSideOfTheInk() throws {
        var o = PageObjects.empty(pageId: page)
        let ids = try PageObjectEditing.paste([(text("A"), false), (image("B"), true)], into: &o,
                                              offset: CGVector(dx: 5, dy: 0))
        #expect(ids.count == 2)
        #expect(PageObjectEditing.drawable(o).map(\.aboveInk) == [false, true])
        #expect(PageObjectEditing.header(of: PageObjectEditing.item(ids[0], in: o)!)?.frame.x == 15)
    }

    @Test func removeReplaceAndRecolor() throws {
        var o = PageObjects.empty(pageId: page)
        try PageObjectEditing.insert(text("A"), into: &o)
        try PageObjectEditing.insert(image("B"), into: &o)
        guard case .text(var a) = PageObjectEditing.item("A", in: o)! else { Issue.record("no text"); return }
        a.runs = [TextRun(start: 0, length: 1, bold: true, rgba: RGBA(hex: "#FF0000FF")!),
                  TextRun(start: 1, length: 1, rgba: RGBA(hex: "#00FF00FF")!)]
        PageObjectEditing.replace([.text(a)], in: &o)
        let blue = RGBA(hex: "#0000FFFF")!
        PageObjectEditing.recolor(["A", "B"], to: blue, in: &o)
        guard case .text(let r) = PageObjectEditing.item("A", in: o)! else { Issue.record("no text"); return }
        #expect(r.style.rgba == blue)
        // Colour gone from runs; the bold run stays, the colour-only run is dropped.
        #expect(r.runs == [TextRun(start: 0, length: 1, bold: true)])
        PageObjectEditing.remove(["A"], from: &o)
        #expect(order(o) == ["B", "ink-default"])
        // The ink item is never removed.
        PageObjectEditing.remove(["ink-default"], from: &o)
        #expect(order(o) == ["B", "ink-default"])
    }

    @Test func copyToAnotherPageRenamesEverything() throws {
        var o = PageObjects.empty(pageId: page)
        try PageObjectEditing.insert(text("A"), into: &o)
        let c = PageObjectEditing.copy(o, to: PageID("P2"))
        #expect(c.pageId == PageID("P2"))
        #expect(c.layers[0].inkItem?.src == Page.inkPath(for: PageID("P2")))
        #expect(!c.layers[0].items.contains { $0.id == "A" })
        #expect(c.layers[0].items.count == 2)
    }

    /// Undo of Delete Page brings the objects back under the new page id with the
    /// ink `src` pointing at the new page's ink, keeping object ids.
    @Test func movedToAnotherPageKeepsIdsAndRewritesInk() throws {
        var o = PageObjects.empty(pageId: page)
        try PageObjectEditing.insert(text("A"), into: &o)
        let m = PageObjectEditing.moved(o, to: PageID("P2"))
        #expect(m.pageId == PageID("P2"))
        #expect(m.layers[0].inkItem?.src == Page.inkPath(for: PageID("P2")))
        #expect(order(m) == ["A", "ink-default"])
    }

    // MARK: Text runs

    @Test func plainTextHasNoRuns() {
        let style = TextRuns.defaultStyle
        let t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 1, h: 1)), text: "Hello", style: style)
        let spans = TextRuns.spans(of: t)
        #expect(spans.count == 1)
        #expect(spans[0].length == 5 && spans[0].size == 22 && spans[0].font == "modern")
        #expect(TextRuns.runs(from: spans, style: style).isEmpty)
    }

    @Test func runsRoundTripWithEmojiAndCombiningMarks() {
        let style = TextRuns.defaultStyle
        // "e" + combining acute, a family emoji (several UTF-16 units), then plain text.
        let s = "Cafe\u{301} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} ok"
        let n = s.utf16.count
        #expect(n != s.count)
        let red = RGBA(hex: "#FF0000FF")!
        let spans = [
            TextSpan(start: 0, length: 5, bold: true, size: 22, rgba: style.rgba, font: "modern"),
            TextSpan(start: 5, length: 1, size: 22, rgba: style.rgba, font: "modern"),
            TextSpan(start: 6, length: 8, italic: true, size: 30, rgba: red, font: "classic"),
            TextSpan(start: 14, length: n - 14, size: 22, rgba: style.rgba, font: "modern"),
        ]
        let runs = TextRuns.runs(from: spans, style: style)
        #expect(runs == [TextRun(start: 0, length: 5, bold: true),
                         TextRun(start: 6, length: 8, italic: true, rgba: red, size: 30, font: "classic")])
        let t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 1, h: 1)), text: s,
                           style: style, runs: runs)
        #expect(TextRuns.spans(of: t) == spans)
        // Stored and read back through JSON.
        let back = try? NibJSON.decode(TextObject.self, from: NibJSON.encode(t))
        #expect(back?.runs == runs)
    }

    @Test func adjacentEqualSpansMerge() {
        let style = TextRuns.defaultStyle
        let spans = [TextSpan(start: 0, length: 2, bold: true, size: 22, rgba: style.rgba, font: "modern"),
                     TextSpan(start: 2, length: 3, bold: true, size: 22, rgba: style.rgba, font: "modern")]
        #expect(TextRuns.runs(from: spans, style: style) == [TextRun(start: 0, length: 5, bold: true)])
    }

    @Test func runsBeyondTheTextAreClamped() {
        let t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 1, h: 1)), text: "abc",
                           style: TextRuns.defaultStyle, runs: [TextRun(start: 2, length: 10, bold: true)])
        let spans = TextRuns.spans(of: t)
        #expect(spans.map(\.length) == [2, 1])
        #expect(spans[1].bold)
    }

    // MARK: Images and options

    @Test func imagePlacementRule() {
        let letter = CGSize(width: 612, height: 792)
        // Small image: natural size at 2 px per point, centred in the visible area.
        let small = ImagePlacement.frame(pixelSize: CGSize(width: 400, height: 200), pageSize: letter,
                                         visible: CGRect(x: 0, y: 400, width: 612, height: 200))
        #expect(small == CGRect(x: 206, y: 450, width: 200, height: 100))
        // Wide image: 60% of the page width.
        let wide = ImagePlacement.frame(pixelSize: CGSize(width: 4000, height: 1000), pageSize: letter, visible: nil)
        #expect(abs(wide.width - 367.2) < 0.001 && abs(wide.height - 91.8) < 0.001)
        // Tall image: capped at 60% of the page height.
        let tall = ImagePlacement.frame(pixelSize: CGSize(width: 1000, height: 4000), pageSize: letter, visible: nil)
        #expect(abs(tall.height - 475.2) < 0.001 && abs(tall.width - 118.8) < 0.001)
        // Visible area near the bottom edge: kept on the page.
        let edge = ImagePlacement.frame(pixelSize: CGSize(width: 400, height: 400), pageSize: letter,
                                        visible: CGRect(x: 0, y: 780, width: 612, height: 400))
        #expect(edge.maxY <= 792)
        #expect(ImagePlacement.needsDownscale(pixelSize: CGSize(width: 5000, height: 10), bytes: 10))
        #expect(ImagePlacement.needsDownscale(pixelSize: CGSize(width: 50, height: 10), bytes: 13_000_000))
        #expect(!ImagePlacement.needsDownscale(pixelSize: CGSize(width: 4096, height: 3000), bytes: 2_000_000))
    }

    @Test func lassoOptionsPersist() {
        let defaults = TestDefaults()
        #expect(LassoOptions.load(from: defaults) == LassoOptions())
        let o = LassoOptions(mode: .rectangular, filter: LassoFilter(handwriting: true, images: false, textBoxes: true))
        o.save(to: defaults)
        #expect(LassoOptions.load(from: defaults) == o)
    }
}
