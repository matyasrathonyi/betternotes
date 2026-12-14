import CoreGraphics
import Foundation
import Testing
import NibFormat
import NibInkFile
import NibStore
import NibStroke
@testable import NibInk

/// Page ink through the real save and load path (`PageInk` + `NotebookPackage`, as `NotebookSession` and its
/// `InkValidator.nibInk` use them): the editor's drawing is encoded to `ink/<pageID>.nibink`, staged, flushed,
/// closed, opened again and decoded by the package's validator. Every tool and stroke kind, erased strokes (masks and
/// cut pieces), empty pages, a very long stroke, a 500-stroke page, the shape bit, a moved selection, and undo and
/// redo across a save. On the PencilKit file (`dataRepresentation()`) these fail: the store refuses its bytes as page
/// ink (no `NIBI` magic) and the validator cannot decode them.
@Suite(.serialized) struct PageInkRoundTripTests {
    static let created = Date(timeIntervalSince1970: 1_790_000_123.456)

    /// One stroke of `tool` drawn through the stroke builder (the live path), `n` samples along `path`.
    static func drawn(_ tool: EngineTool, seed: UInt64, n: Int = 120, color: NibStroke.InkColor = .inkBlack,
                      path: @escaping (Double) -> (Double, Double)) -> EngineStroke {
        let style: StrokeStyle
        let tuning: StrokeBuilder.FilterTuning
        switch tool {
        case .ballPen:
            style = StrokeStyle(tool: tool, color: color, width: 1.2)
            tuning = .tunedBallPen(pageWidth: 612)
        case .fountainPen:
            style = StrokeStyle(tool: tool, color: color, width: SlotWidths.pressurePenWidth(.fountain, slotPoints: 4.5, pageWidth: 612),
                                feel: InkFeel(tipFlatness: 1.0 / 3), followsRoll: true)
            tuning = .tunedFountainPen(pageWidth: 612)
        case .brushPen:
            style = StrokeStyle(tool: tool, color: color, width: SlotWidths.pressurePenWidth(.brush, slotPoints: 4.5, pageWidth: 612))
            tuning = .tunedBrushPen(pageWidth: 612)
        case .highlighter:
            style = StrokeStyle(tool: tool, color: NibStroke.InkColor(r: 1, g: 0.9, b: 0.2), width: HighlighterInk.lineWidth(slot: 2))
            tuning = .standard
        case .pencil:
            style = StrokeStyle(tool: tool, color: color, width: PencilGrain.lineWidth(slot: 2))
            tuning = .standard
        }
        let s = SyntheticInk.stroke(name: "p", duration: Double(n) / 240, jitter: 0.04, seed: seed, path: path)
        var b = StrokeBuilder(style: style, tuning: tuning)
        for (j, var x) in s.samples.prefix(n).enumerated() {
            x.force = 0.3 + 1.1 * Double(j % 37) / 37
            x.altitude = 0.6 + 0.8 * Double(j % 23) / 23
            x.azimuth = -2 + 4 * Double(j % 29) / 29
            x.roll = Double(j) * 0.01
            b.add([x])
        }
        return b.finish()!
    }

    /// A page with every tool, one stroke partly erased (masked) and a dashed shape stroke, with distinct dates, read
    /// from its file as the editor gets it (on the grid).
    static func samplePage() throws -> NibDrawing {
        var strokes: [EngineStroke] = []
        for (k, tool) in EngineTool.allCases.enumerated() {
            strokes.append(drawn(tool, seed: UInt64(k + 3)) { u in (60 + 400 * u, 80 + Double(k) * 90 + 30 * sin(6 * u)) })
        }
        var dashed = drawn(.ballPen, seed: 21) { u in (60 + 400 * u, 600) }
        dashed.dash = StrokeDash.Pattern(.dashed, step: 40)
        dashed.shape = true
        strokes.append(dashed)
        let b = strokes[1].bounds
        let e = StrokeErasing.Eraser(points: [CGPoint(x: b.midX, y: b.minY - 4), CGPoint(x: b.midX, y: b.maxY + 4)], radius: 3)
        if let m = StrokeErasing.mask(strokes[1], eraser: e)?.first { strokes[1] = m }
        let dates = strokes.indices.map { Date(timeIntervalSinceReferenceDate: 815_000_000 + Double($0) * 1.25) }
        return try NibDrawing(fileData: NibDrawing(strokes: strokes, dates: dates).fileData())
    }

    /// A drawing as the editor holds it: Nib's own page model.
    static func drawing(_ strokes: [EngineStroke]) -> NibDrawing {
        NibDrawing(strokes: strokes, createdAt: created)
    }

    static let validator = InkValidator.decoding({ data in
        let page = try PageInk.decode(data)
        return (page.engine.count, page)
    })

    /// Saves `drawings` one after another through the package (each flushed), closes, reopens and returns the page as
    /// the validator decoded it, plus the file's bytes.
    static func saveAndReload(_ drawings: [NibDrawing]) async throws -> (page: PageInk.Decoded, bytes: Data) {
        let base = FileManager.default.temporaryDirectory.appending(path: "nib-pageink-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = StorageRoot.local(documents: base.appending(path: "Documents"), applicationSupport: base.appending(path: "Support"))
        try root.prepareLocalFolders()
        let pkg = try await NotebookPackage.create(in: root.documents, title: "Ink", root: root, inkValidator: validator,
                                                   attachPresenter: false)
        let id = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(id)
        for (g, d) in drawings.enumerated() {
            try await pkg.stage(page: id, contentVersion: PageInk.contentVersion, editGeneration: UInt64(g + 1)) {
                PageInk.encode(d).data
            }
            _ = try await pkg.flush()
        }
        let url = await pkg.url
        try await pkg.close()
        let again = try await NotebookPackage.open(url, root: root, inkValidator: validator, attachPresenter: false)
        let loaded = try await again.loadPageDecoded(id)
        guard case .ink(let bytes) = loaded.page, let page = loaded.decoded as? PageInk.Decoded else {
            Issue.record("page did not load as ink")
            throw CancellationError()
        }
        #expect(await again.pageState(id) == .loaded)
        try await again.close()
        return (page, bytes)
    }

    /// `b` is `a` as stored: same tool, colour, flags and point count; points within the grid's half step (0.005 pt,
    /// time 0.05 ms); masks with the same bounds within 0.02 pt.
    static func expectStored(_ a: EngineStroke, _ b: EngineStroke, _ label: String) {
        #expect(a.tool == b.tool, "\(label) tool")
        #expect(a.shape == b.shape && a.dash == b.dash, "\(label) shape and dash")
        #expect(abs(a.nibRatio - b.nibRatio) < 1e-4, "\(label) nib ratio")
        #expect(abs(a.color.r - b.color.r) < 0.003 && abs(a.color.a - b.color.a) < 0.003, "\(label) colour")
        let pa = a.pagePoints, pb = b.pagePoints
        #expect(pa.count == pb.count, "\(label) points")
        #expect(b.transform == .identity, "\(label) transform baked")
        var worst = 0.0, worstR = 0.0, worstT = 0.0
        for (p, q) in zip(pa, pb) {
            worst = max(worst, abs(p.x - q.x), abs(p.y - q.y))
            worstR = max(worstR, abs(p.r - q.r))
            worstT = max(worstT, abs(p.t - q.t))
        }
        #expect(worst <= 0.0051 && worstR <= 0.0051 && worstT <= 0.00006, "\(label) points \(worst) \(worstR) \(worstT)")
        #expect((a.mask == nil) == (b.mask == nil), "\(label) mask")
        if let ma = EngineInk.pageMaskPath(a), let mb = EngineInk.pageMaskPath(b) {
            let ra = ma.boundingBoxOfPath, rb = mb.boundingBoxOfPath
            #expect(abs(ra.minX - rb.minX) < 0.02 && abs(ra.maxY - rb.maxY) < 0.02 && abs(ra.width - rb.width) < 0.04,
                    "\(label) mask \(ra) \(rb)")
        }
    }

    @Test func everyToolSurvivesSaveAndReloadAndReSavesBitForBit() async throws {
        var strokes: [EngineStroke] = []
        for (k, tool) in EngineTool.allCases.enumerated() {
            strokes.append(Self.drawn(tool, seed: UInt64(k + 1)) { u in (60 + 400 * u, 80 + Double(k) * 90 + 30 * sin(6 * u)) })
        }
        var dashed = Self.drawn(.ballPen, seed: 9) { u in (60 + 400 * u, 600) }
        dashed.dash = StrokeDash.Pattern(.dashed, step: 40)
        strokes.append(dashed)
        let d = Self.drawing(strokes)
        let (page, bytes) = try await Self.saveAndReload([d])
        #expect(page.engine.count == strokes.count && page.model.count == strokes.count)
        for (i, (a, b)) in zip(strokes, page.engine).enumerated() { Self.expectStored(a, b, "stroke \(i) \(a.tool)") }
        // The model the editor gets holds the strokes with their creation dates (to the ms).
        for date in page.model.dates { #expect(abs(date.timeIntervalSince(Self.created)) < 0.001) }
        // Saving the page as read back writes the same bytes: the stored strokes are on the grid already.
        #expect(NibInkFile.encode(page.engine.map { NibInkFile.Stroke(stroke: $0, createdAt: Self.created) }) == bytes)
        // The page as the editor holds it writes the file it was read from, pose included.
        #expect(PageInk.encode(page.model).data == bytes)
    }

    /// A reopened page saved again and again through the editor's drawing stays byte for byte the file it was (no
    /// pose drift per save), for the pencil (force, altitude, azimuth) and the fountain pen (azimuth,
    /// a flat nib), and the search cache key (`PageInk.encode(drawing).data`, NotebookSearchController) is the file.
    @Test func reopenedPagesReSaveToTheSameBytesTenTimes() async throws {
        var strokes: [EngineStroke] = []
        for k in 0..<6 {
            let tool: EngineTool = k % 2 == 0 ? .pencil : .fountainPen
            strokes.append(Self.drawn(tool, seed: UInt64(40 + k)) { u in (60 + 400 * u, 80 + Double(k) * 70 + 25 * sin(5 * u)) })
        }
        let (first, bytes) = try await Self.saveAndReload([Self.drawing(strokes)])
        var page = first, file = bytes
        for i in 0..<10 {
            let again = PageInk.encode(page.model).data
            #expect(again == bytes, "save \(i + 1) changed the file")
            file = again
            page = try PageInk.decode(file)
        }
        #expect(page.engine == first.engine)
    }

    /// A stored stroke whose mask leaves nothing visible shows nowhere (FORMAT.md section 15): the page decode leaves
    /// it out instead of handing the editor an empty mask (which the renderers do not expect).
    @Test func aStrokeWithAnEmptyMaskIsLeftOut() throws {
        let kept = Self.drawn(.ballPen, seed: 61) { u in (60 + 300 * u, 100) }
        var hidden = Self.drawn(.ballPen, seed: 62) { u in (60 + 300 * u, 200) }
        hidden.mask = InkMaskPath(CGMutablePath())
        let data = NibInkFile.encode([NibInkFile.Stroke(stroke: kept, createdAt: Self.created),
                                      NibInkFile.Stroke(stroke: hidden, createdAt: Self.created)])
        let stored = try NibInkFile.decode(data)
        #expect(stored.count == 2 && stored[1].stroke.mask?.path.isEmpty == true)
        let page = try PageInk.decode(data)
        #expect(page.engine.count == 1 && page.model.count == 1 && page.hiddenStrokes == 1)
    }

    /// A stroke with extension blocks is counted, so the store can keep the page read-only (the editor's drawing
    /// cannot carry them through a save).
    @Test func extensionBlocksAreCounted() throws {
        let a = Self.drawn(.ballPen, seed: 63) { u in (60 + 300 * u, 100) }
        let data = NibInkFile.encode([NibInkFile.Stroke(stroke: a, createdAt: Self.created, extensions: [Data([1, 2, 3])])])
        #expect(try PageInk.decode(data).extensionStrokes == 1)
        let plain = NibInkFile.encode([NibInkFile.Stroke(stroke: a, createdAt: Self.created)])
        #expect(try PageInk.decode(plain).extensionStrokes == 0)
    }

    @Test func erasedStrokesKeepTheirMasksAndCutPieces() async throws {
        let line = Self.drawn(.ballPen, seed: 3) { u in (60 + 400 * u, 200) }
        let fountain = Self.drawn(.fountainPen, seed: 4) { u in (60 + 400 * u, 300) }
        let eraser = StrokeErasing.Eraser(points: [CGPoint(x: 260, y: 150), CGPoint(x: 262, y: 350)], radius: 6)
        let masked = try #require(StrokeErasing.mask(line, eraser: eraser))
        let pieces = try #require(StrokeErasing.removeSegments(fountain, eraser: eraser))
        #expect(masked.allSatisfy { $0.mask != nil } && pieces.count >= 2)
        let strokes = masked + pieces
        let (page, _) = try await Self.saveAndReload([Self.drawing(strokes)])
        #expect(page.engine.count == strokes.count)
        for (i, (a, b)) in zip(strokes, page.engine).enumerated() { Self.expectStored(a, b, "erased \(i)") }
    }

    @Test func emptyPageIsASmallValidFile() async throws {
        let (page, bytes) = try await Self.saveAndReload([Self.drawing([Self.drawn(.ballPen, seed: 1) { u in (u * 100, 10) }]),
                                                          NibDrawing()])
        #expect(page.engine.isEmpty && page.model.isEmpty)
        #expect(bytes.count < 64 && NibInkFile.isNibInk(bytes))
    }

    @Test func veryLongStrokeAndADensePage() async throws {
        let long = Self.drawn(.pencil, seed: 7, n: 12_000) { u in (40 + 520 * u, 400 + 300 * sin(80 * u)) }
        #expect(long.points.count > 5_000)
        let (one, _) = try await Self.saveAndReload([Self.drawing([long])])
        Self.expectStored(long, one.engine[0], "long")

        var dense: [EngineStroke] = []
        let tools = EngineTool.allCases
        for i in 0..<500 {
            let row = Double(i / 10), col = Double(i % 10)
            dense.append(Self.drawn(tools[i % tools.count], seed: UInt64(100 + i), n: 40) { u in
                (20 + col * 58 + 50 * u, 20 + row * 15 + 4 * sin(9 * u))
            })
        }
        let d = Self.drawing(dense)
        let encodeStart = ContinuousClock.now
        let file = PageInk.encode(d)
        let encodeMs = Double((ContinuousClock.now - encodeStart).components.attoseconds) / 1e15
        let (page, bytes) = try await Self.saveAndReload([d])
        #expect(file.data == bytes && file.strokes == 500)
        #expect(page.engine.count == 500)
        for (i, (a, b)) in zip(dense, page.engine).enumerated() where i % 25 == 0 { Self.expectStored(a, b, "dense \(i)") }
        print("[PageInk] dense 500 strokes \(file.points) points: nibink \(bytes.count) B, encode \(encodeMs) ms")
    }

    @Test func shapeBitAndAMovedSelectionAreStored() async throws {
        var shape = Self.drawn(.ballPen, seed: 11) { u in (100 + 200 * cos(2 * .pi * u), 300 + 200 * sin(2 * .pi * u)) }
        shape.shape = true
        let moved = Self.drawn(.fountainPen, seed: 12) { u in (80 + 300 * u, 500) }
        // The lasso sets the stroke's transform (a move snapped to the grid, then a resize).
        var expected = moved
        expected.transform = CGAffineTransform(translationX: 12.34, y: -56.78).scaledBy(x: 1.25, y: 1.25)
        let (page, _) = try await Self.saveAndReload([Self.drawing([shape, expected])])
        #expect(page.engine[0].shape && !page.engine[1].shape)
        // Baked: the stored points are the moved page points; the transform is the identity.
        Self.expectStored(expected, page.engine[1], "moved")
        #expect(page.engine[1].transform == CGAffineTransform.identity)
    }

    /// The store side of undo and redo: the session keeps `NibDrawing` values and stages whichever is current, so a
    /// staged sequence (drawn, undone to the first drawing, redone) must read back as the last one staged. This does
    /// not run an undo; the session's own undo across a save and reopen is `NibInkWiringUITests.testUndoAndRedoSurviveLeavingTheNotebook`.
    @Test func stagedUndoAndRedoStatesReadBackAsStaged() async throws {
        let first = [Self.drawn(.ballPen, seed: 21) { u in (60 + 300 * u, 100) }]
        let second = first + [Self.drawn(.highlighter, seed: 22) { u in (60 + 300 * u, 140) }]
        let a = Self.drawing(first), b = Self.drawing(second)
        let afterEdit = try await Self.saveAndReload([a, b])
        #expect(afterEdit.page.engine.map(\.tool) == [EngineTool.ballPen, .highlighter])
        let afterUndo = try await Self.saveAndReload([a, b, a])
        #expect(afterUndo.page.engine.map(\.tool) == [EngineTool.ballPen])
        #expect(afterUndo.bytes == PageInk.encode(a).data)
        let afterRedo = try await Self.saveAndReload([a, b, a, b])
        #expect(afterRedo.bytes == afterEdit.bytes)
    }

}
