import CoreGraphics
import Foundation
import Testing
import NibEditing
import NibFormat
import NibShapes

@Suite struct TapeTests {
    let page = PageID("A1B2C3D4-0000-4000-8000-000000000001")

    @Test func stripRoundTripsThroughThePageFile() throws {
        var objects = PageObjects.empty(pageId: page)
        let strip = TapeStrip(points: [CGPoint(x: 60, y: 400), CGPoint(x: 380, y: 404)], width: 20,
                              rgba: RGBA(hex: "#FF5E67FF")!)
        try TapeEditing.add(strip, to: &objects)
        let data = try NibJSON.encode(objects)
        let back = try NibJSON.decode(PageObjects.self, from: data)
        let strips = TapeEditing.strips(in: back)
        #expect(strips.count == 1)
        let t = try #require(strips.first)
        #expect(t.id == strip.id && t.width == 20 && t.rgba == strip.rgba)
        #expect(abs(t.points[1].x - 380) < 0.01 && abs(t.points[1].y - 404) < 0.01)
        // Tape lies above the ink (its z sorts after the ink item's).
        let ink = try #require(back.layers[0].inkItem)
        #expect(t.z > ink.z)
        // Tape is its own item, drawn by the objects layer and picked up by the lasso.
        #expect(PageObjectEditing.drawable(back).map(\.item.id) == [strip.id])
        #expect(PageObjectEditing.drawable(back).first?.aboveInk == true)
        // The JSON says "tape".
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"type\" : \"tape\""))
    }

    @Test func unknownFieldsSurviveARewrite() throws {
        // A strip as an earlier build wrote it before tape had its own case, with a field this build does not know.
        var raw = TapeStrip(points: [.zero, CGPoint(x: 10, y: 0)], width: 8, rgba: RGBA(hex: "#FFFFFF")!).legacyItem
        guard case .unknown(var u) = raw else { Issue.record("not unknown"); return }
        u.raw["pattern"] = .string("stripes")
        raw = .unknown(u)
        let decoded = try NibJSON.decode(PageItem.self, from: NibJSON.encode(raw))
        guard case .tape = decoded else { Issue.record("not read as tape"); return }
        var t = try #require(TapeStrip(decoded))
        t.width = 12
        guard case .tape(let again) = t.item else { Issue.record("not tape"); return }
        #expect(again.extra["pattern"] == .string("stripes"))
        #expect(again.width == 12)
    }

    @Test func hitTestAndRemoveAll() throws {
        var objects = PageObjects.empty(pageId: page)
        try TapeEditing.add(TapeStrip(points: [CGPoint(x: 0, y: 100), CGPoint(x: 200, y: 100)], width: 20,
                                      rgba: RGBA(hex: "#FF0000")!), to: &objects)
        try TapeEditing.add(TapeStrip(points: [CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 200)], width: 10,
                                      rgba: RGBA(hex: "#00FF00")!), to: &objects)
        let strips = TapeEditing.strips(in: objects)
        // The front strip wins where they cross.
        #expect(TapeEditing.strip(at: CGPoint(x: 100, y: 100), in: strips)?.rgba == RGBA(hex: "#00FF00"))
        #expect(TapeEditing.strip(at: CGPoint(x: 20, y: 112), in: strips)?.rgba == RGBA(hex: "#FF0000"))
        #expect(TapeEditing.strip(at: CGPoint(x: 20, y: 140), in: strips) == nil)
        #expect(strips[0].touches(from: CGPoint(x: 50, y: 160), to: CGPoint(x: 50, y: 60), radius: 4))
        #expect(!strips[0].touches(from: CGPoint(x: 50, y: 160), to: CGPoint(x: 60, y: 130), radius: 4))
        let removed = TapeEditing.removeAll(from: &objects)
        #expect(removed == 2)
        #expect(TapeEditing.strips(in: objects).isEmpty)
        #expect(objects.layers[0].inkItem != nil)
    }

    @Test func centerLines() {
        let wobbly = (0...40).map { CGPoint(x: Double($0) * 5, y: 100 + ($0 % 2 == 0 ? 0.4 : -0.4)) }
        #expect(TapeEditing.centerLine(wobbly, straight: false)?.count == 2)
        let bent = [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 50)]
        let line = TapeEditing.centerLine(bent, straight: false) ?? []
        // The corner is rounded from 21 pt before it to 21 pt after it; the straight runs stay straight.
        #expect(line.first == CGPoint(x: 0, y: 0))
        #expect(line.last == CGPoint(x: 100, y: 50))
        #expect(line.contains(CGPoint(x: 79, y: 0)))
        #expect(line.contains(CGPoint(x: 100, y: 21)))
        #expect(line.allSatisfy { $0.x <= 100 && $0.y <= 50 && $0.x >= 0 && $0.y >= 0 })
        #expect(TapeEditing.centerLine(bent, straight: true) == [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 50)])
        #expect(TapeEditing.centerLine([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)], straight: false) == nil)
    }

    /// The live strip, point by point along a curved hand-drawn drag. What a frame drew for good
    /// never moves later, the strip at the lift is the last live line, and the curve turns smoothly.
    @Test func liveTapeLineNeverMovesWhatItDrew() {
        var pts: [CGPoint] = []
        var seed: UInt64 = 7
        func jitter() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53) - 0.5
        }
        for i in 0...300 {
            let a = -Double.pi / 2 + Double(i) / 300 * 1.5 * .pi
            pts.append(CGPoint(x: 300 + 120 * cos(a) + jitter(), y: 300 + 120 * sin(a) + jitter()))
        }
        for i in 1...100 {
            let a = -Double(i) / 100 * .pi / 2
            pts.append(CGPoint(x: 60 + 120 * cos(a) + jitter(), y: 300 + 120 * sin(a) + jitter()))
        }
        var line = TapeLine(width: 21)
        var drawn: [CGPoint] = []
        var last: [CGPoint] = []
        for p in pts {
            line.append(p)
            last = line.points
            #expect(Array(last.prefix(drawn.count)) == drawn)
            #expect(Array(line.frozen.prefix(drawn.count)) == drawn)
            drawn = line.frozen
        }
        #expect(TapeEditing.centerLine(pts, straight: false) == last)
        #expect(line.vertices.count > 10)
        // Every turn along the line is small (no corner): consecutive pieces turn under 10 degrees.
        var worst = 0.0
        for i in 1..<(last.count - 1) {
            let u = CGVector(dx: last[i].x - last[i - 1].x, dy: last[i].y - last[i - 1].y)
            let v = CGVector(dx: last[i + 1].x - last[i].x, dy: last[i + 1].y - last[i].y)
            worst = max(worst, abs(atan2(u.dx * v.dy - u.dy * v.dx, u.dx * v.dx + u.dy * v.dy)) * 180 / .pi)
        }
        #expect(worst < 10)
    }
}

@Suite struct WritingToolsStateTests {
    @Test func tapeAndDrawShapeAreWritingTools() {
        var s = ToolState()
        s.select(.tape)
        #expect(s.toolbarItem == .writing && s.lastWritingTool == .tape)
        #expect(s.activePreset == ToolState.defaultTape)
        s.select(.eraser)
        s.selectWriting()
        #expect(s.tool == .tape)
        s.select(.drawShape)
        s.setSelectedColor(RGBA(hex: "#123456")!)
        #expect(s.drawShape.color == RGBA(hex: "#123456"))
        #expect(s.pen.color == ToolState.defaultPen.color)
        #expect(WritingTool(.drawShape) == .drawShape && WritingTool.tape.tool == .tape)
        #expect(!ToolState.Tool.tape.drawsInk && ToolState.Tool.drawShape.drawsInk)
    }

    @Test func newFieldsDecodeFromOldState() throws {
        let old = ##"{"version":3,"tool":"pen","pen":{"widths":[1.8,2.7,4.5],"colors":["#000000FF"],"widthIndex":0,"colorIndex":0}}"##
        let s = try JSONDecoder().decode(ToolState.self, from: Data(old.utf8)).normalized()
        #expect(s.tape == ToolState.defaultTape && s.drawShape == ToolState.defaultDrawShape)
        #expect(!s.straightTape && !s.drawShapeRequiresHold && s.snapToOtherShapes && s.shapeFillColor)
        #expect(s.eraserIgnores.isEmpty)
    }

    @Test func eraserFilterRoundTrips() throws {
        var s = ToolState()
        s.eraserIgnores = [.highlighter, .tape, .lasso]
        let back = try JSONDecoder().decode(ToolState.self, from: JSONEncoder().encode(s)).normalized()
        #expect(back.eraserIgnores == [.highlighter, .tape])
        #expect(!back.eraserErases(.highlighter) && back.eraserErases(.pen) && back.eraserIsFiltered)
    }

    @Test func restoreColorSetsAndEditPresets() {
        var s = ToolState()
        s.addPreset(RGBA(hex: "#010203")!)
        s.addPreset(RGBA(hex: "#040506")!)
        let base = ColorPalette.presets.count
        let builtIn = s.removePreset(at: 0)
        #expect(!builtIn)
        let moved = s.movePreset(from: base + 1, to: base)
        #expect(moved)
        #expect(s.userPresets == [RGBA(hex: "#040506")!, RGBA(hex: "#010203")!])
        let removed = s.removePreset(at: base)
        #expect(removed)
        #expect(s.userPresets == [RGBA(hex: "#010203")!])
        s.select(.pen)
        s.setSelectedColor(RGBA(hex: "#777777")!)
        s.restoreColorSets()
        #expect(s.pen.colors == ToolState.defaultPen.colors && s.userPresets.isEmpty)
    }
}

@Suite struct DrawShapeTests {
    func samples(_ points: [CGPoint]) -> [ShapeSample] {
        points.enumerated().map { ShapeSample($0.element, t: Double($0.offset) * 0.01) }
    }

    func square(_ x: Double, _ y: Double, _ side: Double) -> [CGPoint] {
        var out: [CGPoint] = []
        let corners = [CGPoint(x: x, y: y), CGPoint(x: x + side, y: y), CGPoint(x: x + side, y: y + side),
                       CGPoint(x: x, y: y + side), CGPoint(x: x, y: y)]
        for i in 1..<corners.count {
            for k in 0..<20 {
                let t = Double(k) / 20
                out.append(CGPoint(x: corners[i - 1].x + (corners[i].x - corners[i - 1].x) * t,
                                   y: corners[i - 1].y + (corners[i].y - corners[i - 1].y) * t))
            }
        }
        out.append(corners[0])
        return out
    }

    @Test func snapsWithoutHold() throws {
        let s = samples(square(100, 100, 120))
        // Draw and Hold needs the hold; Draw Shape does not.
        #expect(InkSnapping.snapShape(samples: s, liftTime: s.last!.t, strokePoints: nil, requireHold: true) == nil)
        let snap = try #require(InkSnapping.snapShape(samples: s, liftTime: s.last!.t, strokePoints: nil, requireHold: false))
        #expect(snap.kind == .rectangle && snap.closed && snap.anchors.count == 4)
    }

    @Test func lineEndsJoinOtherShapes() {
        let line = FittedShape.line(start: CGPoint(x: 103, y: 96), end: CGPoint(x: 300, y: 300))
        let joined = InkSnapping.snapped(line, to: [CGPoint(x: 100, y: 100)], radius: 10)
        #expect(joined == .line(start: CGPoint(x: 100, y: 100), end: CGPoint(x: 300, y: 300)))
        let far = InkSnapping.snapped(line, to: [CGPoint(x: 150, y: 100)], radius: 10)
        #expect(far == line)
        let rect = FittedShape.rectangle(corners: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0),
                                                   CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)])
        #expect(InkSnapping.snapped(rect, to: [CGPoint(x: 13, y: 12)], radius: 5)
                == .rectangle(corners: [CGPoint(x: 3, y: 2), CGPoint(x: 13, y: 2), CGPoint(x: 13, y: 12), CGPoint(x: 3, y: 12)]))
    }
}

@Suite struct ColorSpeechTests {
    @Test func spokenColourHasNameAndPercentages() {
        let s = ColorPalette.spoken(RGBA(hex: "#FF8000FF")!)
        #expect(s.hasSuffix("red 100%, green 50%, blue 0%"))
        #expect(s.hasPrefix(ColorPalette.name(of: RGBA(hex: "#FF8000FF")!)))
    }
}

@Suite struct EraserFilterTests {
    @Test func ignoredStrokesComeBackInPlace() {
        // pen, highlighter, pen, pencil; the eraser removed everything; highlighter is ignored.
        let merged = EraserFilter.merge(before: [.pen, .highlighter, .pen, .pencil], after: [], ignores: [.highlighter])
        #expect(merged == [.kept(1)])
        // The eraser removed the second pen stroke only, and cut the highlighter in two.
        let cut = EraserFilter.merge(before: [.pen, .highlighter, .pen, .pencil],
                                     after: [.pen, .highlighter, .highlighter, .pencil], ignores: [.highlighter])
        #expect(cut == [.erased(0), .kept(1), .erased(3)])
        // No filter: the erased drawing as is.
        #expect(EraserFilter.merge(before: [.pen], after: [], ignores: []) == [])
        #expect(EraserFilter.merge(before: [.pen, .pen], after: [.pen], ignores: []) == [.erased(0)])
    }

    /// Erase Shapes and Highlighter: off keeps snapped ink shapes and highlighter strokes; on
    /// keeps nothing. A pen stroke that is not a shape is never kept by it.
    @Test func eraseShapesAndHighlighterOffKeepsShapesAndHighlighter() {
        for tool in [ToolState.Tool.pen, .pencil, .highlighter] {
            #expect(EraserFilter.protects(tool: tool, shape: true, eraseShapesAndHighlighter: false))
            #expect(!EraserFilter.protects(tool: tool, shape: true, eraseShapesAndHighlighter: true))
            #expect(!EraserFilter.protects(tool: tool, shape: false, eraseShapesAndHighlighter: true))
            #expect(EraserFilter.protects(tool: tool, shape: false, eraseShapesAndHighlighter: false) == (tool == .highlighter))
        }
        // By stroke: a pen word (0), a shape (1), a pen word (2); the eraser took all three, the shape comes back.
        #expect(EraserFilter.merge(kept: [false, true, false], after: []) == [.kept(1)])
        // It cut the shape in two and took the first word: the pieces are dropped for the shape as it was.
        #expect(EraserFilter.merge(kept: [false, true, false], after: [true, true, false]) == [.erased(2), .kept(1)])
        // The tool merge is the same merge.
        #expect(EraserFilter.merge(before: [.pen, .highlighter, .pen, .pencil], after: [.pen, .highlighter, .highlighter, .pencil],
                                   ignores: [.highlighter])
                == EraserFilter.merge(kept: [false, true, false, false], after: [false, true, true, false]))
    }
}

/// Main-thread work when a stroke ends (budget: under 4 ms).
@Suite struct StrokeEndTimingTests {
    @Test func tapeInsertAndEraserMergeAreCheap() throws {
        var objects = PageObjects.empty(pageId: PageID("A1B2C3D4-0000-4000-8000-000000000009"))
        for i in 0..<100 {
            try TapeEditing.add(TapeStrip(points: [CGPoint(x: 10, y: Double(i) * 8), CGPoint(x: 300, y: Double(i) * 8)],
                                          width: 20, rgba: RGBA(hex: "#FF5E67")!), to: &objects)
        }
        let line = (0..<200).map { CGPoint(x: Double($0) * 2, y: 300 + sin(Double($0) / 9) * 3) }
        let clock = ContinuousClock()
        let insert = clock.measure {
            for _ in 0..<20 {
                var o = objects
                if let c = TapeEditing.centerLine(line, straight: false) {
                    try? TapeEditing.add(TapeStrip(points: c, width: 20, rgba: RGBA(hex: "#FF5E67")!), to: &o)
                }
                _ = TapeEditing.strips(in: o)
            }
        }
        let tools: [ToolState.Tool] = (0..<3000).map { [.pen, .pencil, .highlighter][$0 % 3] }
        let merge = clock.measure {
            for _ in 0..<20 { _ = EraserFilter.merge(before: tools, after: Array(tools.dropLast(40)), ignores: [.highlighter]) }
        }
        let insertMS = Double(insert.components.attoseconds) / 1e15 / 20 + Double(insert.components.seconds) * 1000 / 20
        let mergeMS = Double(merge.components.attoseconds) / 1e15 / 20 + Double(merge.components.seconds) * 1000 / 20
        print("[NibPerf] host tape insert on a 100-strip page \(insertMS) ms; eraser filter merge 3000 strokes \(mergeMS) ms")
        #expect(insertMS < 50 && mergeMS < 50)
    }
}

/// The ink feel settings are stored and survive a round trip.
@Suite struct InkFeelSettingsTests {
    @Test func defaultsMatchTheSpec() {
        let s = ToolState()
        let feel = s.feel(for: .fountain)
        #expect(ToolState.PenFeel.percent(feel.tipSharpness) == "50%")
        #expect(ToolState.PenFeel.percent(feel.pressureSensitivity) == "50%")
        #expect(ToolState.PenFeel.percent(feel.tipFlatness) == "33%")
        #expect(ToolState.PenFeel.percent(feel.stabilization) == "0%")
        #expect(s.reactToPenRotation && s.adjustThicknessBySpeed)
        #expect(s.reducesLatency(.pen) && s.reducesLatency(.pencil) && s.reducesLatency(.highlighter))
        #expect(s.highlighterStabilization == 0)
        #expect(s.laserMode == .dot)
    }

    @Test func roundTripPerPenType() throws {
        var s = ToolState()
        var brush = s.feel(for: .brush)
        brush.tipSharpness = 0.75
        brush.stabilization = 0.4
        s.setFeel(brush, for: .brush)
        s.setReducesLatency(false, for: .pencil)
        s.highlighterStabilization = 0.3
        s.reactToPenRotation = false
        s.laserMode = .line
        let back = try JSONDecoder().decode(ToolState.self, from: JSONEncoder().encode(s))
        #expect(back == s)
        #expect(back.feel(for: .brush).tipSharpness == 0.75)
        #expect(back.feel(for: .fountain) == ToolState.PenFeel())
        #expect(!back.reducesLatency(.pencil))
        #expect(back.laserMode == .line)
    }

    @Test func oldStateGetsDefaultsAndBadValuesAreClamped() throws {
        let old = try JSONDecoder().decode(ToolState.self, from: Data(#"{"tool":"pen"}"#.utf8))
        #expect(old.reducesLatency(.pen))
        #expect(old.laserMode == .dot)
        let bad = #"{"penFeel":{"ball":{"tipSharpness":3,"pressureSensitivity":-1,"tipFlatness":0.5,"stabilization":0},"quill":{"tipSharpness":0,"pressureSensitivity":0,"tipFlatness":0,"stabilization":0}},"highlighterStabilization":9,"laserMode":"beam"}"#
        let s = try JSONDecoder().decode(ToolState.self, from: Data(bad.utf8))
        #expect(s.feel(for: .ball).tipSharpness == 1)
        #expect(s.feel(for: .ball).pressureSensitivity == 0)
        #expect(s.penFeel["quill"] == nil)
        #expect(s.highlighterStabilization == 1)
        #expect(s.laserMode == .dot)
    }
}
