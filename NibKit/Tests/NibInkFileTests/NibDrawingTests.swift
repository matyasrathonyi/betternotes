import CoreGraphics
import Foundation
import Testing
import NibStroke
@testable import NibInkFile

/// Nib's own page model (`NibDrawing`): the file decodes straight into it and encodes
/// straight from it, re-saving is byte-identical, every change keeps strokes and dates parallel, and copies share
/// storage until changed (cheap undo steps).
@Suite struct NibDrawingTests {
    static func page(_ n: Int = 60, seed: UInt64 = 7) -> NibDrawing {
        NibDrawing(stored: Fixture.page(n, seed: seed))
    }

    @Test func fileRoundTripIsTheCodecAndReSavesByteForByte() throws {
        let stored = Fixture.page(80, seed: 3)
        let d = NibDrawing(stored: stored)
        let bytes = d.fileData()
        #expect(bytes == NibInkFile.encode(stored))
        let back = try NibDrawing(fileData: bytes)
        #expect(back.count == stored.count)
        for (i, s) in stored.enumerated() {
            #expect(expectSnapped(back.strokes[i], of: s.stroke).isEmpty, "stroke \(i)")
            #expect(Fixture.ms(back.dates[i]) == Fixture.ms(s.createdAt), "date \(i)")
        }
        // Read back, the values are on the grid: writing them again gives the same bytes.
        #expect(back.fileData() == bytes)
        #expect(try NibDrawing(fileData: back.fileData()) == back)
    }

    @Test func emptyPageIsAValidFile() throws {
        let bytes = NibDrawing().fileData()
        #expect(NibInkFile.isNibInk(bytes))
        #expect(try NibDrawing(fileData: bytes).isEmpty)
    }

    @Test func strokesWithoutPointsAreNotWritten() throws {
        var d = Self.page(3)
        d.append(EngineStroke(tool: .ballPen, color: .inkBlack, width: 1, points: []))
        #expect(d.count == 4 && d.stored.count == 3)
        #expect(try NibDrawing(fileData: d.fileData()).count == 3)
    }

    @Test func fullyHiddenAndExtensionStrokesAreCounted() throws {
        var stored = Fixture.page(4, seed: 11, maskEvery: 0)
        stored[1].stroke.mask = InkMaskPath(CGMutablePath())
        stored[2].extensions = [Data([1, 2, 3])]
        let r = try NibDrawing.read(NibInkFile.encode(stored))
        #expect(r.hidden == 1 && r.extensions == 1)
        #expect(r.drawing.count == 3)
    }

    @Test func refusesWhatTheCodecRefuses() {
        #expect(throws: NibInkFile.Failure.notNibInk) { try NibDrawing(fileData: Data([1, 2, 3, 4, 5, 6, 7, 8])) }
        var bytes = Self.page(5).fileData()
        bytes[bytes.count - 1] ^= 0xFF
        #expect(throws: NibInkFile.Failure.checksum) { try NibDrawing(fileData: bytes) }
    }

    @Test func changesKeepStrokesAndDatesParallel() {
        var d = Self.page(10)
        let dates = d.dates
        let extra = d.strokes[0]
        let when = Date(timeIntervalSinceReferenceDate: 900_000_000)
        d.append(extra, createdAt: when)
        #expect(d.count == 11 && d.dates.count == 11 && d.dates[10] == when)
        // An eraser cut: the pieces keep the cut stroke's date, in its place.
        let a = d.strokes[3], b = d.strokes[4]
        d.splice(3, with: [a, b, a])
        #expect(d.count == 13 && d.dates.count == 13)
        #expect(d.dates[3] == dates[3] && d.dates[4] == dates[3] && d.dates[5] == dates[3] && d.dates[6] == dates[4])
        d.splice(0, with: [])
        #expect(d.count == 12 && d.dates[0] == dates[1])
        d.remove(IndexSet([0, 2, 11]))
        #expect(d.count == 9 && d.strokes.count == d.dates.count)
        d.removeLast()
        d.remove(at: 0)
        #expect(d.count == 7 && d.strokes.count == d.dates.count)
        let sub = d.subset(IndexSet([1, 3]))
        #expect(sub.strokes == [d.strokes[1], d.strokes[3]] && sub.dates == [d.dates[1], d.dates[3]])
    }

    @Test func copiesShareStorageUntilChanged() {
        let d = Self.page(30)
        var copy = d
        #expect(copy.sharesStorage(with: d) && copy == d)
        copy.append(d.strokes[0])
        #expect(!copy.sharesStorage(with: d) && copy != d)
        // The original is untouched (value semantics: an undo step keeps the page as it was).
        #expect(d.count == 30)
        // Equal values in different storage are equal.
        let rebuilt = NibDrawing(strokes: d.strokes.map { $0 }, dates: d.dates.map { $0 })
        #expect(rebuilt == d)
    }

    @Test func transformMovesEveryStrokeOrTheChosenOnes() throws {
        let d = Self.page(12, seed: 5)
        let t = CGAffineTransform(translationX: 30, y: -12)
        let moved = d.transformed(using: t)
        for (a, b) in zip(d.strokes, moved.strokes) {
            #expect(abs(b.bounds.minX - a.bounds.minX - 30) < 0.02 && abs(b.bounds.minY - a.bounds.minY + 12) < 0.02)
        }
        let some = d.transformed(IndexSet([2, 5]), using: t)
        #expect(some.strokes[0] == d.strokes[0] && some.strokes[2] != d.strokes[2])
        #expect(some.strokes[2].transform == t)
        // Saved, the transform is baked into the points, where the moved stroke is drawn.
        let back = try NibDrawing(fileData: moved.fileData())
        for (a, b) in zip(moved.strokes, back.strokes) {
            #expect(b.transform == .identity)
            #expect(abs(a.bounds.minX - b.bounds.minX) < 0.02 && abs(a.bounds.maxY - b.bounds.maxY) < 0.02)
        }
    }

    @Test func boundsAndPointCount() {
        let d = Self.page(20)
        #expect(d.pointCount == d.strokes.reduce(0) { $0 + $1.points.count })
        // Bounds are origin plus size, so an edge can differ in the last bit: compare with a hair of slack.
        let box = d.bounds.insetBy(dx: -1e-9, dy: -1e-9)
        #expect(!d.bounds.isNull && d.strokes.allSatisfy { box.contains($0.bounds) })
        #expect(d.strokes.contains { abs($0.bounds.minX - d.bounds.minX) < 1e-9 })
        #expect(NibDrawing().bounds.isNull)
    }
}
