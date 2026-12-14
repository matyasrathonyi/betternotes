import CoreGraphics
import Foundation
import Testing
import NibEditing
import NibInkFile
import NibStroke
@testable import NibInk

/// The lasso, the selection and its clipboard on Nib's own page model. The lasso picks
/// strokes by index from `NibDrawing` (`SelectionInk`), moves, rotations and resizes are transforms on the model,
/// Delete removes by index, and the clipboard carries the selection as a `.nibink` file.
@Suite struct SelectionInkTests {
    init() { _ = InkHost.ready }

    static func line(from a: CGPoint, to b: CGPoint, r: Double = 1.5, n: Int = 60) -> EngineStroke {
        let pts = (0..<n).map { i -> StrokePoint in
            let f = Double(i) / Double(n - 1)
            return StrokePoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f, t: Double(i) / 240, r: r, force: 0.8)
        }
        return InkGrid.snapped(EngineStroke(tool: .ballPen, color: .inkBlack, width: 2 * r, points: pts))
    }

    /// Three strokes as read from a page file: two short ones on the left, a long one on the right, the middle one
    /// partly erased.
    static func page() throws -> NibDrawing {
        var s = [line(from: CGPoint(x: 60, y: 100), to: CGPoint(x: 160, y: 100)),
                 line(from: CGPoint(x: 60, y: 160), to: CGPoint(x: 160, y: 170), r: 3),
                 line(from: CGPoint(x: 300, y: 100), to: CGPoint(x: 500, y: 300))]
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 110, y: 140), CGPoint(x: 110, y: 190)], radius: 6)
        if let m = StrokeErasing.mask(s[1], eraser: e)?.first { s[1] = m }
        let dates = s.indices.map { Date(timeIntervalSinceReferenceDate: 815_000_000 + Double($0) * 2.5) }
        return try NibDrawing(fileData: NibDrawing(strokes: s, dates: dates).fileData())
    }

    static func select(_ d: NibDrawing, in rect: CGRect) -> IndexSet {
        let poly = LassoPolygon(points: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                                         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)])
        let strokes = d.strokes
        return LassoGeometry.select(strokeCount: strokes.count, strokeBounds: { SelectionInk.visibleBounds(strokes[$0]) },
                                    strokeSamples: { SelectionInk.lassoSamples(of: strokes[$0]) },
                                    strokeRadius: { SelectionInk.inkRadius(of: strokes[$0]) },
                                    objects: [], polygon: poly).strokes
    }

    // MARK: Lasso

    @Test func samplesAreSpacedAndFollowAMove() {
        let s = Self.line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 300, y: 0))
        let samples = SelectionInk.lassoSamples(of: s, spacing: 3)
        #expect(samples.count >= 99 && samples.count <= 103)
        #expect(samples.allSatisfy { abs($0.y) < 0.01 })
        var moved = s
        moved.transform = CGAffineTransform(scaleX: 2, y: 2).concatenating(CGAffineTransform(translationX: 10, y: 20))
        let m = SelectionInk.lassoSamples(of: moved, spacing: 3)
        #expect(m.count >= 198 && m.count <= 205, "page length 600: \(m.count)")
        #expect(m.allSatisfy { abs($0.y - 20) < 0.02 && $0.x >= 9.9 && $0.x <= 610.1 })
        #expect(abs(SelectionInk.inkRadius(of: moved) - 3) < 0.02, "the radius scales with the stroke")
    }

    @Test func maskedStrokeSamplesOnlyWhatShows() throws {
        let d = try Self.page()
        let s = d.strokes[1]
        #expect(s.mask != nil)
        let samples = SelectionInk.lassoSamples(of: s)
        #expect(!samples.isEmpty)
        // The eraser took a 12 pt band round x = 110: no sample there.
        #expect(!samples.contains { abs($0.x - 110) < 4 }, "a sample in the erased gap")
        #expect(samples.contains { $0.x < 100 } && samples.contains { $0.x > 120 })
    }

    @Test func aStrokeErasedButForItsEdgeIsStillSelectable() {
        let s = Self.line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), r: 4)
        // The mask keeps only a sliver above the centre line: no centre-line sample shows.
        var m = s
        m.mask = InkMaskPath(CGPath(rect: CGRect(x: -10, y: -4, width: 120, height: 2), transform: nil))
        let samples = SelectionInk.lassoSamples(of: m)
        #expect(samples.count == 1)
        let box = SelectionInk.visibleBounds(m)
        #expect(abs(box.minY + 4) < 0.01 && abs(box.maxY + 2) < 0.01, "the box hugs what shows: \(box)")
        #expect(abs(samples[0].y - box.midY) < 0.01)
    }

    @Test func lassoPicksStrokesByIndexAndFollowsTheModel() throws {
        let d = try Self.page()
        #expect(Self.select(d, in: CGRect(x: 40, y: 80, width: 140, height: 110)) == IndexSet([0, 1]))
        #expect(Self.select(d, in: CGRect(x: 280, y: 80, width: 240, height: 240)) == IndexSet([2]))
        // Move the first two right by 400: the lasso finds them there, and only there.
        let moved = d.transformed(IndexSet([0, 1]), using: CGAffineTransform(translationX: 400, y: 0))
        #expect(Self.select(moved, in: CGRect(x: 40, y: 80, width: 140, height: 110)).isEmpty)
        #expect(Self.select(moved, in: CGRect(x: 440, y: 80, width: 140, height: 110)) == IndexSet([0, 1]))
    }

    // MARK: Move, rotate, resize, delete

    @Test func moveRotateAndResizeChangeOnlyTheSelectedStrokesAndSaveAsShown() throws {
        let d = try Self.page()
        let sel = IndexSet([0, 1])
        let c = CGPoint(x: 110, y: 135)
        let rotate = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: .pi / 6))
            .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        let scale = CGAffineTransform(translationX: -60, y: -100).concatenating(CGAffineTransform(scaleX: 1.5, y: 1.5))
            .concatenating(CGAffineTransform(translationX: 60, y: 100))
        for t in [CGAffineTransform(translationX: 25, y: -12), rotate, scale] {
            let after = d.transformed(sel, using: t)
            #expect(after.count == d.count && after.dates == d.dates)
            // The unselected stroke is the same value, its points not copied.
            #expect(after.strokes[2] == d.strokes[2])
            for i in sel {
                let want = d.strokes[i].pagePoints.map { CGPoint(x: $0.x, y: $0.y).applying(t) }
                let got = after.strokes[i].pagePoints
                #expect(zip(want, got).allSatisfy { abs($0.x - $1.x) < 0.011 && abs($0.y - $1.y) < 0.011 }, "stroke \(i)")
            }
            // The page saves what the selection shows: read back, the moved strokes draw in the same place.
            let back = try NibDrawing(fileData: after.fileData())
            for i in after.strokes.indices {
                #expect(abs(back.strokes[i].bounds.minX - after.strokes[i].bounds.minX) < 0.02, "stroke \(i)")
                #expect(abs(back.strokes[i].bounds.maxY - after.strokes[i].bounds.maxY) < 0.02, "stroke \(i)")
                #expect((back.strokes[i].mask == nil) == (after.strokes[i].mask == nil))
            }
            #expect(back.dates == after.dates)
        }
    }

    @Test func deleteRemovesByIndexAndKeepsDatesParallel() throws {
        var d = try Self.page()
        let before = d
        d.remove(IndexSet([1]))
        #expect(d.count == 2 && d.dates == [before.dates[0], before.dates[2]])
        #expect(d.strokes[0] == before.strokes[0] && d.strokes[1] == before.strokes[2])
    }

    // MARK: Clipboard

    /// A selection copied and pasted as Nib's pasteboard payload carries exactly what the page holds: a paste saves the
    /// same bytes as the strokes it copied (masks, dashes, shape flags, colours, dates). The payload is the `.nibink`
    /// file of the selection (`NibDrawing.fileData`).
    @Test func clipboardPayloadIsTheSelectionsInkFile() throws {
        let copied = try Self.clipboardSource()
        let payload = copied.fileData()
        let pasted = try NibDrawing(fileData: payload)
        #expect(pasted.count == copied.count)
        #expect(pasted.fileData() == copied.fileData())
        for i in copied.strokes.indices {
            #expect(abs(pasted.dates[i].timeIntervalSince(copied.dates[i])) < 0.001)
            #expect(pasted.strokes[i].dash == copied.strokes[i].dash && pasted.strokes[i].shape == copied.strokes[i].shape)
        }
        // Moved by the paste offset: the same strokes 20 pt further, nothing else changed.
        let placed = pasted.transformed(using: CGAffineTransform(translationX: 20, y: 20))
        let back = try NibDrawing(fileData: placed.fileData())
        #expect(abs(back.bounds.minX - (copied.bounds.minX + 20)) < 0.02 && abs(back.bounds.minY - (copied.bounds.minY + 20)) < 0.02)
    }

    /// The selection a lasso rotate leaves: every tool, one stroke partly erased then turned 30 degrees, one dashed
    /// shape stroke.
    static func clipboardSource() throws -> NibDrawing {
        var d = try PageInkRoundTripTests.samplePage()
        let b = d.strokes[1].bounds
        let c = CGPoint(x: b.midX, y: b.midY)
        let turn = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: .pi / 6))
            .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        d = d.transformed(IndexSet([1]), using: turn)
        #expect(d.strokes[1].mask != nil)
        return d
    }

    // MARK: Selection image

    @Test func selectionImageDrawsTheStrokesWhereTheyAre() throws {
        let d = try Self.page()
        let rect = CGRect(x: 40, y: 80, width: 140, height: 110)
        guard let img = SelectionInk.image(of: d.subset(IndexSet([0])).strokes, rect: rect, scale: 2) else {
            Issue.record("no image"); return
        }
        #expect(img.width == 280 && img.height == 220)
        guard let data = img.dataProvider?.data, let p = CFDataGetBytePtr(data) else { Issue.record("no pixels"); return }
        let row = img.bytesPerRow
        func alpha(_ x: Int, _ y: Int) -> UInt8 { p[y * row + x * 4 + 3] }
        // The first stroke runs along y = 100 (row 40 at 2x) from x = 60 to 160 (columns 40 to 240).
        #expect(alpha(140, 40) > 200, "no ink on the stroke")
        #expect(alpha(140, 160) == 0, "ink where the second stroke is (it was not selected)")
        #expect(alpha(10, 40) == 0)
    }
}
