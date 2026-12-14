import Foundation

/// A growable byte buffer the encoder writes into. Callers reserve the most a run of writes can take (`reserve`), then
/// write without further capacity checks; varints and the record bytes never allocate per value.
final class ByteSink {
    private(set) var base: UnsafeMutablePointer<UInt8>
    private(set) var capacity: Int
    private(set) var count = 0

    init(capacity: Int) {
        self.capacity = max(capacity, 64)
        base = .allocate(capacity: self.capacity)
    }

    deinit { base.deallocate() }

    /// Room for `extra` more bytes.
    @inline(__always) func reserve(_ extra: Int) {
        if count + extra > capacity { grow(count + extra) }
    }

    private func grow(_ needed: Int) {
        var c = capacity
        while c < needed { c *= 2 }
        let b = UnsafeMutablePointer<UInt8>.allocate(capacity: c)
        b.update(from: base, count: count)
        base.deallocate()
        base = b
        capacity = c
    }

    // Unchecked writes: the caller reserved room.
    @inline(__always) func u8(_ v: UInt8) { base[count] = v; count += 1 }

    @inline(__always) func u16(_ v: UInt16) {
        base[count] = UInt8(truncatingIfNeeded: v); base[count + 1] = UInt8(truncatingIfNeeded: v >> 8); count += 2
    }

    @inline(__always) func u32(_ v: UInt32) {
        for k in 0..<4 { base[count + k] = UInt8(truncatingIfNeeded: v >> (8 * UInt32(k))) }
        count += 4
    }

    /// Unsigned LEB128, at most 10 bytes.
    @inline(__always) func uv(_ v: UInt64) {
        var v = v
        while v >= 0x80 { base[count] = UInt8(truncatingIfNeeded: v) | 0x80; count += 1; v >>= 7 }
        base[count] = UInt8(truncatingIfNeeded: v); count += 1
    }

    /// Zigzag then LEB128, at most 10 bytes.
    @inline(__always) func sv(_ v: Int64) { uv(UInt64(bitPattern: (v &<< 1) ^ (v >> 63))) }

    func bytes(_ p: UnsafeRawBufferPointer) {
        guard let src = p.baseAddress, p.count > 0 else { return }
        reserve(p.count)
        (base + count).update(from: src.assumingMemoryBound(to: UInt8.self), count: p.count)
        count += p.count
    }

    var buffer: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: base, count: count) }
}

/// A bounds-checked cursor over file bytes. Every read checks the end and throws `truncated` (in the file layout) or
/// the failure the caller gives (inside a record, where running out of bytes means a damaged record).
struct ByteReader {
    let base: UnsafePointer<UInt8>
    var pos: Int
    let end: Int
    let short: NibInkFile.Failure

    init(_ base: UnsafePointer<UInt8>, from pos: Int, to end: Int, short: NibInkFile.Failure) {
        self.base = base; self.pos = pos; self.end = end; self.short = short
    }

    var remaining: Int { end - pos }

    @inline(__always) mutating func u8() throws(NibInkFile.Failure) -> UInt8 {
        guard pos < end else { throw short }
        defer { pos += 1 }
        return base[pos]
    }

    @inline(__always) mutating func u16() throws(NibInkFile.Failure) -> UInt16 {
        guard end - pos >= 2 else { throw short }
        defer { pos += 2 }
        return UInt16(base[pos]) | UInt16(base[pos + 1]) << 8
    }

    @inline(__always) mutating func u32() throws(NibInkFile.Failure) -> UInt32 {
        guard end - pos >= 4 else { throw short }
        var v: UInt32 = 0
        for k in 0..<4 { v |= UInt32(base[pos + k]) << (8 * UInt32(k)) }
        pos += 4
        return v
    }

    /// Unsigned LEB128: at most 10 bytes, the 10th at most 1 (no overflow past 64 bits).
    @inline(__always) mutating func uv() throws(NibInkFile.Failure) -> UInt64 {
        guard pos < end else { throw short }
        let b0 = base[pos]
        if b0 < 0x80 { pos += 1; return UInt64(b0) }
        var out: UInt64 = 0, shift: UInt64 = 0
        while true {
            guard pos < end else { throw short }
            let b = base[pos]; pos += 1
            if shift == 63 {
                guard b <= 1 else { throw .corrupt("varint overflow") }
                return out | UInt64(b) << 63
            }
            out |= UInt64(b & 0x7F) << shift
            if b < 0x80 { return out }
            shift += 7
        }
    }

    @inline(__always) mutating func sv() throws(NibInkFile.Failure) -> Int64 {
        let z = try uv()
        return Int64(bitPattern: z >> 1) ^ -Int64(bitPattern: z & 1)
    }

    /// A count or length: an unsigned varint no larger than `limit`.
    @inline(__always) mutating func count(atMost limit: Int, _ what: String) throws(NibInkFile.Failure) -> Int {
        let v = try uv()
        guard v <= UInt64(max(limit, 0)) else { throw .corrupt(what) }
        return Int(v)
    }
}
