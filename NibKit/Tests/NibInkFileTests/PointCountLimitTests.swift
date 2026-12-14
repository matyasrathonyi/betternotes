import Compression
import CoreGraphics
import Foundation
import Testing
@testable import NibInkFile
import NibStroke

/// A `.nibink` file says how many points each stroke has, and a point takes as little as 3 bytes of a body that
/// LZFSE packs tightly, so a file of a few kilobytes could ask the reader for about 2.5 GB. The reader refuses
/// a stroke above `Layout.maximumStrokePoints` and a file above `Layout.maximumFilePoints` before allocating.
@Suite struct PointCountLimitTests {
    /// A file of ball pen strokes with `points[i]` points each, every point at the same place (all channels zero
    /// bytes), written by hand so a test can ask for more points than it could build as `StrokePoint`s.
    static func handMadeFile(points: [Int]) -> Data {
        var records: [Data] = []
        for n in points {
            let record = ByteSink(capacity: 32 + 3 * n)
            record.u8(EngineTool.ballPen.rawValue)
            record.u8(Layout.radiusConstantFlag)
            record.uv(0)            // colour index
            record.sv(0)            // creation time
            record.uv(UInt64(n))
            record.reserve(3 * n)
            for _ in 0..<(3 * n) { record.u8(0) }   // x, y and t: a start value and zero differences
            record.reserve(8)
            record.sv(50)           // the constant radius
            records.append(Data(bytes: record.base, count: record.count))
        }
        let body = records.reduce(Data(), +)
        let stored = body.withUnsafeBytes { src -> Data in
            let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: body.count)
            defer { dst.deallocate() }
            let n = compression_encode_buffer(dst, body.count, src.bindMemory(to: UInt8.self).baseAddress!, body.count,
                                              nil, COMPRESSION_LZFSE)
            return Data(bytes: dst, count: n)
        }
        // Stored as is when compression would not shrink it (a tiny body), as the writer does.
        let compressed = !stored.isEmpty && stored.count < body.count
        let payload = compressed ? stored : body
        let out = ByteSink(capacity: 64 + 16 * records.count + payload.count)
        for b in NibInkFile.magic { out.u8(b) }
        out.u8(NibInkFile.formatVersion)
        out.u8(Layout.readerVersion)
        out.u16(compressed ? Layout.compressedFlag : 0)
        out.uv(UInt64(records.count))
        out.uv(1)
        out.u32(0xFF00_0000)
        out.reserve(16 * records.count)
        for r in records {
            out.uv(UInt64(r.count))
            out.sv(0); out.sv(0); out.sv(1); out.sv(1)
        }
        out.reserve(20 + payload.count)
        out.uv(UInt64(body.count))
        out.uv(UInt64(payload.count))
        payload.withUnsafeBytes { out.bytes($0) }
        let crc = CRC32C.checksum(out.buffer)
        out.reserve(4)
        out.u32(crc)
        return Data(bytes: out.base, count: out.count)
    }

    @Test func aHandMadeFileDecodes() throws {
        let strokes = try NibInkFile.decode(Self.handMadeFile(points: [5, 7]))
        #expect(strokes.map(\.stroke.points.count) == [5, 7])
    }

    /// About 21 million points in one stroke from a file of a few kilobytes: refused before anything is allocated.
    @Test func aSmallFileCannotAskForBillionsOfBytes() throws {
        let n = (Layout.maximumBody - 64) / 3
        let data = Self.handMadeFile(points: [n])
        #expect(data.count < 64 * 1024)
        #expect(throws: NibInkFile.Failure.corrupt("too many points")) { try NibInkFile.decode(data) }
        #expect(throws: NibInkFile.Failure.corrupt("too many points")) {
            try NibInkFile.decode(data, visibleIn: CGRect(x: 0, y: 0, width: 10, height: 10))
        }
    }

    @Test func oneStrokePastTheLimitIsRefused() throws {
        let data = Self.handMadeFile(points: [Layout.maximumStrokePoints + 1])
        #expect(throws: NibInkFile.Failure.corrupt("too many points")) { try NibInkFile.decode(data) }
    }

    @Test func aStrokeAtTheLimitDecodes() throws {
        let strokes = try NibInkFile.decode(Self.handMadeFile(points: [Layout.maximumStrokePoints]))
        #expect(strokes.first?.stroke.points.count == Layout.maximumStrokePoints)
    }

    /// The file total counts every stroke decoded so far (small limits, so the test stays light).
    @Test func theFileTotalIsCapped() throws {
        let data = Self.handMadeFile(points: [100, 100, 100])
        let limits = Decoder.Limits(strokePoints: 100, filePoints: 250)
        #expect(throws: NibInkFile.Failure.corrupt("too many points")) {
            try Decoder.decode(data, visibleIn: nil, limits: limits)
        }
        let fits = Decoder.Limits(strokePoints: 100, filePoints: 300)
        #expect(try Decoder.decode(data, visibleIn: nil, limits: fits).count == 3)
    }

    /// A long real stroke and a dense real page are far inside the limits and still read back exactly.
    @Test func realInkIsUnaffected() throws {
        var rng = SeededRNG(7)
        let long = NibInkFile.Stroke(stroke: Fixture.stroke(.fountainPen, n: 200_000, rng: &rng), createdAt: Fixture.epoch)
        let page = Fixture.page(500, seed: 11)
        let data = NibInkFile.encode([long] + page)
        let back = try NibInkFile.decode(data)
        #expect(back.count == 501)
        #expect(back[0].stroke.points.count == 200_000)
        #expect(back.dropFirst().map(\.stroke.points.count) == page.map(\.stroke.points.count))
    }
}

/// A board's tiles share one file's point budget, so many small hand-made tiles cannot add up past it.
@Suite struct BoardPointBudgetTests {
    @Test func tilesPastTheSharedBudgetAreUnreadable() throws {
        let tile = PointCountLimitTests.handMadeFile(points: [50, 50])
        let joined = BoardInkTiles.read([tile, tile, tile], budget: .init(points: 200))
        #expect(joined.failed == [2])
        #expect(joined.drawing.strokes.count == 4)
        #expect(BoardInkTiles.read([tile, tile, tile]).failed.isEmpty)
        // One budget across separate decodes (the editor's per-tile check) refuses the same tile.
        let budget = BoardInkTiles.Budget(points: 200)
        _ = try budget.decode(tile)
        _ = try budget.decode(tile)
        #expect(throws: (any Error).self) { try budget.decode(tile) }
    }
}
