import CoreGraphics
import Foundation
import Testing
@testable import NibInkFile
import NibStroke

@Suite struct CorruptionTests {
    static let small: Data = {
        var page = Fixture.page(4, seed: 30, maskEvery: 3)
        page[1].extensions = [Data([9, 8, 7])]
        // Copies moved along the line repeat their differences, so the body compresses (bit 0 set).
        for k in 1...2 {
            var s = page[0]
            s.stroke.transform = CGAffineTransform(translationX: 30 * Double(k), y: 0)
            page.append(s)
        }
        return NibInkFile.encode(page)
    }()

    /// A file the parser fully reads: decode never traps; it gives a Failure or a valid page.
    func survives(_ d: Data) -> Bool {
        do {
            let strokes = try NibInkFile.decode(d)
            _ = try NibInkFile.header(d)
            _ = try NibInkFile.decode(d, visibleIn: CGRect(x: 0, y: 0, width: 200, height: 200))
            for s in strokes { for p in s.stroke.points where !p.x.isFinite || !p.r.isFinite { return false } }
            return true
        } catch {
            return true
        }
    }

    @Test func crcCheckValue() {
        let v = Array("123456789".utf8).withUnsafeBytes { CRC32C.checksum($0) }
        #expect(v == 0xE306_9283)
        // The sliced loop and the byte loop agree for every length and alignment.
        var rng = SeededRNG(31)
        let bytes = (0..<300).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
        for start in 0..<9 {
            for len in stride(from: 0, to: 280, by: 7) {
                let slice = Array(bytes[start..<(start + len)])
                var crc: UInt32 = 0xFFFF_FFFF
                for b in slice { crc = (crc >> 8) ^ CRC32C.tables[Int((crc ^ UInt32(b)) & 0xFF)] }
                let want = len == 0 ? 0 : crc ^ 0xFFFF_FFFF
                #expect(slice.withUnsafeBytes { CRC32C.checksum($0) } == want)
            }
        }
    }

    @Test func wrongMagic() {
        var d = Self.small
        d[0] = 0x50
        #expect(throws: NibInkFile.Failure.notNibInk) { try NibInkFile.decode(d) }
        #expect(!NibInkFile.isNibInk(d))
        #expect(throws: NibInkFile.Failure.notNibInk) { try NibInkFile.decode(Data()) }
        #expect(throws: NibInkFile.Failure.notNibInk) { try NibInkFile.decode(Data([0x4E, 0x49])) }
    }

    @Test func everyTruncation() {
        let d = Self.small
        for n in 4..<d.count {
            #expect(throws: NibInkFile.Failure.truncated) { try NibInkFile.decode(d.prefix(n)) }
            #expect(throws: NibInkFile.Failure.truncated) { try NibInkFile.header(d.prefix(n)) }
        }
        for n in 0..<4 {
            #expect(throws: NibInkFile.Failure.notNibInk) { try NibInkFile.decode(d.prefix(n)) }
        }
    }

    @Test func newerReaderVersionRefused() {
        var d = Self.small
        d[5] = 2
        #expect(throws: NibInkFile.Failure.newerVersion(2)) { try NibInkFile.decode(d.withRecomputedCRC()) }
        #expect(throws: NibInkFile.Failure.newerVersion(2)) { try NibInkFile.decode(d) }
    }

    @Test func newerFormatVersionReadableByThisReader() throws {
        var d = Self.small
        d[4] = 7
        let back = try NibInkFile.decode(d.withRecomputedCRC())
        #expect(back == (try NibInkFile.decode(Self.small)))
        #expect(try NibInkFile.header(d.withRecomputedCRC()).formatVersion == 7)
    }

    @Test func unknownFileFlagRefused() {
        var d = Self.small
        d[6] |= 0x02
        #expect(throws: NibInkFile.Failure.corrupt("unknown file flags")) { try NibInkFile.decode(d.withRecomputedCRC()) }
    }

    @Test func trailingBytesRefused() {
        var d = Self.small
        d.append(contentsOf: [0, 0, 0])
        #expect(throws: (any Error).self) { try NibInkFile.decode(d.withRecomputedCRC()) }
    }

    @Test func everyByteFlipWithTheCRCLeftWrongIsChecksum() {
        let d = Self.small
        for i in 8..<(d.count - 4) {
            var x = d
            x[i] ^= 0x5A
            // A flip in the lengths can make the file say it is longer than it is: truncated. Anything else: checksum.
            do {
                _ = try NibInkFile.decode(x)
                Issue.record("flip at \(i) decoded")
            } catch let f {
                #expect(f == .checksum || f == .truncated, "flip at \(i): \(f)")
            }
        }
    }

    /// The CRC recomputed after the damage, so the parser itself is fuzzed (compressed and raw bodies).
    @Test(arguments: [true, false]) func fuzzedParserNeverTraps(_ compressed: Bool) {
        let d = compressed ? Self.small : Self.raw
        var rng = SeededRNG(compressed ? 32 : 33)
        var failures = 0, valid = 0
        for round in 0..<6000 {
            var x = d
            let flips = 1 + Int(rng.next() % 4)
            for _ in 0..<flips {
                let i = Int(rng.next() % UInt64(x.count - 4))
                if round % 3 == 0 { x[i] = UInt8(truncatingIfNeeded: rng.next()) } else { x[i] ^= 1 << (rng.next() % 8) }
            }
            if round % 11 == 0, x.count > 20 { x.removeSubrange((x.count - 4 - Int(rng.next() % 8))..<(x.count - 4)) }
            x = x.withRecomputedCRC()
            #expect(survives(x))
            if (try? NibInkFile.decode(x)) != nil { valid += 1 } else { failures += 1 }
        }
        #expect(failures > 0)
    }

    /// The small page stored raw (flag bit 0 clear), so flips reach the records directly.
    static let raw: Data = {
        let c = small
        guard let parsed = try? Decoder.header(c), let strokes = try? NibInkFile.decode(c) else { return c }
        _ = strokes
        // Rebuild with the decompressed body in place of the compressed one.
        var body = [UInt8](repeating: 0, count: parsed.header.bodyLength + 1)
        let n = c.withUnsafeBytes { p in
            body.withUnsafeMutableBytes { dst in
                compressionDecode(dst, p, from: parsed.bodyStart, count: parsed.header.storedLength)
            }
        }
        guard n == parsed.header.bodyLength else { return c }
        var out = Data(c.prefix(parsed.bodyStart))
        out[6] = 0
        // storedLength is the last varint before the body: rewrite the tail of the header.
        var head = HandMade()
        head.bytes = Array(out)
        // Strip the old storedLength varint and append the new one.
        var k = head.bytes.count - 1
        while k > 0, head.bytes[k - 1] & 0x80 != 0 { k -= 1 }
        head.bytes.removeSubrange(k...)
        head.uv(UInt64(n))
        head.bytes.append(contentsOf: body.prefix(n))
        head.bytes.append(contentsOf: [0, 0, 0, 0])
        return Data(head.bytes).withRecomputedCRC()
    }()

    @Test func rawBodyDecodesTheSame() throws {
        #expect(Self.small[6] == 1)
        #expect(Self.raw[6] == 0)
        #expect(try NibInkFile.decode(Self.raw) == (try NibInkFile.decode(Self.small)))
    }

    // MARK: Hand-made headers

    @Test func hugeCountsAndLengths() {
        // Stroke count far beyond the bytes.
        var h = HandMade.header()
        h.uv(UInt64.max >> 1)
        h.finish()
        #expect(throws: (any Error).self) { try NibInkFile.decode(h.data) }

        // Varint overflow (11 continuation bytes).
        h = HandMade.header()
        h.bytes.append(contentsOf: [UInt8](repeating: 0xFF, count: 10) + [0x7F])
        h.finish()
        #expect(throws: (any Error).self) { try NibInkFile.decode(h.data) }

        // One stroke whose body length is over the cap.
        h = HandMade.header()
        h.uv(1); h.uv(1); h.u32(0xFF00_00FF)
        h.uv(5); h.sv(0); h.sv(0); h.sv(1); h.sv(1)
        h.uv(UInt64(Layout.maximumBody) + 1); h.uv(5)
        h.bytes.append(contentsOf: [1, 0, 0, 0, 1])
        h.finish()
        #expect(throws: NibInkFile.Failure.corrupt("body length")) { try NibInkFile.decode(h.data) }

        // A point count larger than the record could hold.
        h = HandMade.header()
        var rec = HandMade()
        rec.bytes = [1, 0]; rec.uv(0); rec.sv(0); rec.uv(1_000_000); rec.sv(0)
        h.page([rec.bytes])
        #expect(throws: NibInkFile.Failure.corrupt("point count")) { try NibInkFile.decode(h.data) }

        // Unknown tool code.
        h = HandMade.header()
        rec = HandMade()
        rec.bytes = [9, 0]; rec.uv(0); rec.sv(0); rec.uv(1); rec.sv(0); rec.sv(0); rec.sv(0); rec.sv(0)
        h.page([rec.bytes])
        #expect(throws: NibInkFile.Failure.corrupt("unknown tool")) { try NibInkFile.decode(h.data) }

        // A valid minimal record decodes (the hand-made writer is right).
        h = HandMade.header()
        rec = HandMade()
        rec.bytes = [1, Layout.radiusConstantFlag]; rec.uv(0); rec.sv(0); rec.uv(1)
        rec.sv(100); rec.sv(200); rec.sv(0); rec.sv(50)
        h.page([rec.bytes])
        #expect((try? NibInkFile.decode(h.data))?.first?.stroke.points == [StrokePoint(x: 1, y: 2, t: 0, r: 0.5)])

        // Record longer than its fields.
        h = HandMade.header()
        rec.bytes.append(0)
        h.page([rec.bytes])
        #expect(throws: NibInkFile.Failure.corrupt("record longer than its fields")) { try NibInkFile.decode(h.data) }

        // Position out of the grid's range.
        h = HandMade.header()
        rec = HandMade()
        rec.bytes = [1, Layout.radiusConstantFlag]; rec.uv(0); rec.sv(0); rec.uv(1)
        rec.sv(InkGrid.limit + 1); rec.sv(0); rec.sv(0); rec.sv(0)
        h.page([rec.bytes])
        #expect(throws: NibInkFile.Failure.corrupt("value out of range")) { try NibInkFile.decode(h.data) }

        // Colour index past the table.
        h = HandMade.header()
        rec = HandMade()
        rec.bytes = [1, Layout.radiusConstantFlag]; rec.uv(3); rec.sv(0); rec.uv(1)
        rec.sv(0); rec.sv(0); rec.sv(0); rec.sv(0)
        h.page([rec.bytes])
        #expect(throws: NibInkFile.Failure.corrupt("colour index")) { try NibInkFile.decode(h.data) }

        // A compressed body that decodes to a different length.
        var good = Self.small
        let parsed = try? Decoder.header(good)
        #expect(parsed?.compressed == true)
        if let parsed {
            good[parsed.bodyStart + 3] ^= 0xFF
            #expect(throws: (any Error).self) { try NibInkFile.decode(good.withRecomputedCRC()) }
        }
    }
}

/// Writes hand-made files for the corruption tests.
struct HandMade {
    var bytes: [UInt8] = []
    mutating func u32(_ v: UInt32) { for k in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: v >> (8 * UInt32(k)))) } }
    mutating func uv(_ v: UInt64) {
        var v = v
        while v >= 0x80 { bytes.append(UInt8(truncatingIfNeeded: v) | 0x80); v >>= 7 }
        bytes.append(UInt8(v))
    }
    mutating func sv(_ v: Int64) { uv(UInt64(bitPattern: (v &<< 1) ^ (v >> 63))) }

    static func header() -> HandMade {
        var h = HandMade()
        h.bytes = NibInkFile.magic + [1, 1, 0, 0]
        return h
    }

    /// A raw page of these records with one colour; bounds are a whole-point box.
    mutating func page(_ records: [[UInt8]]) {
        uv(UInt64(records.count)); uv(1); u32(0xFF00_0000)
        for r in records { uv(UInt64(r.count)); sv(0); sv(0); sv(10); sv(10) }
        let total = records.reduce(0) { $0 + $1.count }
        uv(UInt64(total)); uv(UInt64(total))
        for r in records { bytes += r }
        finish()
    }

    mutating func finish() {
        let crc = bytes.withUnsafeBytes { CRC32C.checksum($0) }
        u32(crc)
    }

    var data: Data { Data(bytes) }
}
