import CoreGraphics
import Testing
@testable import NibPerf

@Suite struct PaperGapTests {
    let page = CGRect(x: 0, y: 0, width: 800, height: 1100)

    @Test func fullyCoveredHasNoGap() {
        let g = PaperGap.blank(visible: page, covers: [.init(page, .tiles)])
        #expect(g.share == 0)
        #expect(g.covering == .tiles)
    }

    @Test func nothingIsAllGap() {
        let g = PaperGap.blank(visible: page, covers: [])
        #expect(g.share == 1)
        #expect(g.covering.isEmpty)
    }

    @Test func halfCoveredByTwoLayers() {
        let top = CGRect(x: 0, y: 0, width: 800, height: 550)
        let g = PaperGap.blank(visible: page, covers: [.init(top, .backdrop), .init(top.insetBy(dx: 100, dy: 100), .live)])
        #expect(abs(g.share - 0.5) < 0.0001)
        #expect(g.covering == [.backdrop, .live])
    }

    @Test func emptyVisibleHasNoGap() {
        #expect(PaperGap.blank(visible: .null, covers: []).share == 0)
        #expect(PaperGap.blank(visible: CGRect(x: 0, y: 0, width: 0.5, height: 100), covers: []).share == 0)
    }

    @Test func runWithoutGapSendsNothing() {
        var r = PaperGap.Run(from: 3)
        for _ in 0..<10 { r.sample(page: 5, kind: "pdf", share: 0.01, covering: .tiles, phase: "pinch", zoom: 2, liveBytes: 0) }
        #expect(r.frames == 10)
        #expect(r.fields(to: 1, liveCapBytes: 64 << 20) == nil)
    }

    /// The forced case: a zoom out to the fit whose bake loses the old tiles' snapshot while the fresh tiles draw nothing
    /// for two frames on one page.
    @Test func bakeThatDropsThePaperFires() throws {
        var r = PaperGap.Run(from: 3)
        r.sample(page: 5, kind: "pdf", share: 0, covering: [.tiles, .live], phase: "pinch", zoom: 1.5, liveBytes: 8 << 20)
        r.sample(page: 6, kind: "pdf", share: 0, covering: .tiles, phase: "settle", zoom: 1, liveBytes: 8 << 20)
        r.sample(page: 5, kind: "pdf", share: 0, covering: .tiles, phase: "settle", zoom: 1, liveBytes: 0)
        r.sample(page: 5, kind: "pdf", share: 1, covering: [], phase: "bake", zoom: 1, liveBytes: 0)
        r.sample(page: 6, kind: "pdf", share: 0, covering: .backdrop, phase: "bake", zoom: 1, liveBytes: 0)
        r.sample(page: 5, kind: "pdf", share: 0.4, covering: .tiles, phase: "after", zoom: 1, liveBytes: 0)
        r.sample(page: 5, kind: "pdf", share: 0, covering: .tiles, phase: "after", zoom: 1, liveBytes: 0)
        let f = try #require(r.fields(to: 1, liveCapBytes: 64 << 20))
        #expect(f["kind"] as? String == "pdf")
        #expect(f["phase"] as? String == "bake")
        #expect(f["went"] as? String == "tiles")
        #expect(f["had"] as? String == "tiles")
        #expect(f["left"] as? String == "none")
        #expect(f["dir"] as? String == "out")
        #expect(f["from"] as? Double == 3)
        #expect(f["to"] as? Double == 1)
        #expect(f["gapFrames"] as? Int == 2)
        #expect(f["longest"] as? Int == 2)
        #expect(f["episodes"] as? Int == 1)
        #expect(f["pages"] as? Int == 1)
        #expect(f["maxPct"] as? Double == 100)
        #expect(f["liveCapMB"] as? Double == 64)
    }

    @Test func layerNames() {
        #expect(PaperGap.Layers([]).name == "none")
        #expect(PaperGap.Layers([.tiles, .picture]).name == "tiles+picture")
    }
}
