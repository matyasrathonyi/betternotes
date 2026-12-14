import Compression
import CoreGraphics
import Foundation
import NibStroke

/// Reads `.nibink` files (docs/FORMAT.md section 15). Every read is bounds checked and every value range checked:
/// a damaged or hostile file throws a `NibInkFile.Failure`, never traps.
enum Decoder {
    typealias Failure = NibInkFile.Failure

    /// What the uncompressed part of a file holds.
    struct Parsed {
        var header: NibInkFile.Header
        var flags: UInt16
        var colours: [InkColor]
        var recordLengths: [Int]
        /// Offset of the stored body in the file.
        var bodyStart: Int
        /// The length the file says it has: everything up to the stored body's end plus the CRC.
        var total: Int
        var compressed: Bool { flags & Layout.compressedFlag != 0 }
    }

    // MARK: Header

    static func header(_ data: Data) throws(Failure) -> Parsed {
        try withBytes(data) { (p) throws(Failure) in try checkedHeader(p) }
    }

    /// Runs `body` over `data`'s bytes (never with a nil base: an empty buffer is refused first).
    static func withBytes<R>(_ data: Data,
                             _ body: (UnsafeBufferPointer<UInt8>) throws(Failure) -> R) throws(Failure) -> R {
        guard data.count >= NibInkFile.magic.count else { throw .notNibInk }
        let result: Result<R, Failure> = data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            return Result { () throws(Failure) in try body(p) }
        }
        return try result.get()
    }

    /// The magic, the reader version, the CRC, then the layout and its consistency.
    static func checkedHeader(_ p: UnsafeBufferPointer<UInt8>) throws(Failure) -> Parsed {
        let count = p.count
        guard count >= 4, let b = p.baseAddress, b[0] == 0x4E, b[1] == 0x49, b[2] == 0x42, b[3] == 0x49 else {
            throw .notNibInk
        }
        guard count >= 6 else { throw .truncated }
        let minReader = b[5]
        guard minReader <= Layout.readerVersion else { throw .newerVersion(minReader) }
        var crcOK = false
        if count >= Layout.minimumFile {
            let stored = UInt32(b[count - 4]) | UInt32(b[count - 3]) << 8 | UInt32(b[count - 2]) << 16
                | UInt32(b[count - 1]) << 24
            crcOK = CRC32C.checksum(UnsafeRawBufferPointer(start: b, count: count - 4)) == stored
        }
        guard crcOK else {
            // A file cut short says it is longer than it is; anything else is damage.
            let declared: Result<Parsed, Failure> = Result { () throws(Failure) in try scan(b, count) }
            switch declared {
            case .success(let s) where s.total > count: throw .truncated
            case .failure(.truncated): throw .truncated
            default: throw .checksum
            }
        }
        let s = try scan(b, count)
        guard s.total <= count else { throw .truncated }
        guard s.total == count else { throw .corrupt("bytes after the file") }
        let h = s.header
        guard h.minReaderVersion >= 1, h.formatVersion >= h.minReaderVersion else { throw .corrupt("versions") }
        guard s.flags & ~Layout.compressedFlag == 0 else { throw .corrupt("unknown file flags") }
        if s.compressed {
            guard h.bodyLength > 0 else { throw .corrupt("compressed empty body") }
        } else {
            guard h.storedLength == h.bodyLength else { throw .corrupt("stored length") }
        }
        var sum = 0
        for l in s.recordLengths {
            sum += l   // each is at most maximumBody, and the sum stops at bodyLength: no overflow
            guard sum <= h.bodyLength else { throw .corrupt("record lengths") }
        }
        guard sum == h.bodyLength else { throw .corrupt("record lengths") }
        return s
    }

    /// Reads the uncompressed part. Running past `count` throws `truncated`; impossible values throw `corrupt`.
    static func scan(_ b: UnsafePointer<UInt8>, _ count: Int) throws(Failure) -> Parsed {
        var r = ByteReader(b, from: 4, to: count, short: .truncated)
        let formatVersion = try r.u8()
        let minReader = try r.u8()
        let flags = try r.u16()
        let strokeCount = try r.uv()
        guard strokeCount <= UInt64(r.remaining / Layout.minimumDirectoryEntry) else { throw .truncated }
        let colourCount = try r.uv()
        guard colourCount <= UInt64(r.remaining / 4) else { throw .truncated }
        var colours: [InkColor] = []
        colours.reserveCapacity(Int(colourCount))
        for _ in 0..<Int(colourCount) {
            let c = try r.u32()
            colours.append(InkColor(r: InkGrid.colorValue(UInt8(truncatingIfNeeded: c)),
                                    g: InkGrid.colorValue(UInt8(truncatingIfNeeded: c >> 8)),
                                    b: InkGrid.colorValue(UInt8(truncatingIfNeeded: c >> 16)),
                                    a: InkGrid.colorValue(UInt8(truncatingIfNeeded: c >> 24))))
        }
        let n = Int(strokeCount)
        var lengths: [Int] = []
        lengths.reserveCapacity(n)
        var bounds: [CGRect] = []
        bounds.reserveCapacity(n)
        let boundLimit = 2 * InkGrid.limit / Int64(InkGrid.unitsPerPoint) + 1
        for _ in 0..<n {
            let len = try r.count(atMost: Layout.maximumBody, "record length")
            let minX = try r.sv(), minY = try r.sv(), maxX = try r.sv(), maxY = try r.sv()
            guard minX >= -boundLimit, minY >= -boundLimit, maxX <= boundLimit, maxY <= boundLimit, minX <= maxX,
                  minY <= maxY else { throw .corrupt("bounds") }
            lengths.append(len)
            bounds.append(CGRect(x: CGFloat(minX), y: CGFloat(minY), width: CGFloat(maxX - minX),
                                 height: CGFloat(maxY - minY)))
        }
        let bodyLength = try r.count(atMost: Layout.maximumBody, "body length")
        let storedLength = try r.count(atMost: Layout.maximumBody, "stored length")
        let bodyStart = r.pos
        let header = NibInkFile.Header(formatVersion: formatVersion, minReaderVersion: minReader, strokeCount: n,
                                       storedLength: storedLength, bodyLength: bodyLength, bounds: bounds)
        return Parsed(header: header, flags: flags, colours: colours, recordLengths: lengths, bodyStart: bodyStart,
                      total: bodyStart + storedLength + 4)
    }

    // MARK: Strokes

    /// How many points a file may make the reader allocate (`Layout.maximumStrokePoints`, `maximumFilePoints`).
    struct Limits {
        var strokePoints = Layout.maximumStrokePoints
        var filePoints = Layout.maximumFilePoints
    }

    static func decode(_ data: Data, visibleIn rect: CGRect?,
                       limits: Limits = Limits()) throws(Failure) -> [(index: Int, stroke: NibInkFile.Stroke)] {
        try withBytes(data) { (p) throws(Failure) in
            let s = try checkedHeader(p)
            guard let b = p.baseAddress else { throw .notNibInk }
            let h = s.header
            guard h.strokeCount > 0 else { return [] }
            if s.compressed {
                // One byte of room past the stated length: a stream that decodes to more than it is refused.
                let room = h.bodyLength + 1
                let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
                defer { dst.deallocate() }
                let n = compression_decode_buffer(dst, room, b + s.bodyStart, h.storedLength, nil, COMPRESSION_LZFSE)
                guard n == h.bodyLength else { throw .corrupt("compressed body") }
                return try records(UnsafePointer(dst), s, visibleIn: rect, limits: limits)
            }
            return try records(b + s.bodyStart, s, visibleIn: rect, limits: limits)
        }
    }

    static func records(_ body: UnsafePointer<UInt8>, _ s: Parsed, visibleIn rect: CGRect?,
                        limits: Limits = Limits()) throws(Failure) -> [(index: Int, stroke: NibInkFile.Stroke)] {
        let h = s.header
        var out: [(index: Int, stroke: NibInkFile.Stroke)] = []
        out.reserveCapacity(rect == nil ? h.strokeCount : 16)
        let scratch = Scratch()
        var offset = 0
        var ms: Int64 = 0
        // Points still allowed in this file; each stroke's count is checked against it before anything is allocated.
        var budget = limits.filePoints
        for i in 0..<h.strokeCount {
            let len = s.recordLengths[i]
            var r = ByteReader(body, from: offset, to: offset + len, short: .corrupt("record cut short"))
            offset += len
            let prefix = try readPrefix(&r, colourCount: s.colours.count, first: i == 0, ms: &ms)
            if let rect {
                let b = h.bounds[i]
                guard !rect.isNull, b.minX <= rect.maxX, b.maxX >= rect.minX, b.minY <= rect.maxY,
                      b.maxY >= rect.minY else { continue }
            }
            let stroke = try readStroke(&r, prefix, colour: s.colours[prefix.colour], ms: ms, scratch: scratch,
                                        maximumPoints: min(limits.strokePoints, budget))
            budget -= stroke.stroke.points.count
            out.append((i, stroke))
        }
        return out
    }

    struct Prefix {
        var tool: EngineTool
        var flags: UInt8
        var colour: Int
        var nibRatio: UInt16?
        var dash: StrokeDash.Pattern?
    }

    /// A record's fields up to and including its creation time (which accumulates over every record).
    @inline(__always)
    static func readPrefix(_ r: inout ByteReader, colourCount: Int, first: Bool,
                           ms: inout Int64) throws(Failure) -> Prefix {
        guard let tool = EngineTool(rawValue: try r.u8()) else { throw .corrupt("unknown tool") }
        let flags = try r.u8()
        let colourIndex = try r.uv()
        guard colourIndex < UInt64(colourCount) else { throw .corrupt("colour index") }
        let colour = Int(colourIndex)
        var nib: UInt16?
        if flags & Layout.nibRatioFlag != 0 { nib = try r.u16() }
        var dash: StrokeDash.Pattern?
        if flags & Layout.dashFlag != 0 {
            let step = try r.u8()
            guard step <= 127, let kind = StrokeDash(rawValue: try r.u8()) else { throw .corrupt("dash") }
            dash = StrokeDash.Pattern(kind, step: step)
        }
        let d = try r.sv()
        guard d >= -2 * Layout.maximumMs, d <= 2 * Layout.maximumMs else { throw .corrupt("creation time") }
        let v = first ? d : ms + d
        guard v >= -Layout.maximumMs, v <= Layout.maximumMs else { throw .corrupt("creation time") }
        ms = v
        return Prefix(tool: tool, flags: flags, colour: colour, nibRatio: nib, dash: dash)
    }

    /// Integer channels of one stroke, reused across strokes.
    final class Scratch {
        private(set) var capacity = 0
        private var storage: UnsafeMutablePointer<Int64>?
        var x: UnsafeMutablePointer<Int64> { storage! }
        var y: UnsafeMutablePointer<Int64> { storage! + capacity }
        var t: UnsafeMutablePointer<Int64> { storage! + 2 * capacity }
        var r: UnsafeMutablePointer<Int64> { storage! + 3 * capacity }
        var force: UnsafeMutablePointer<Int64> { storage! + 4 * capacity }
        var altitude: UnsafeMutablePointer<Int64> { storage! + 5 * capacity }
        var azimuth: UnsafeMutablePointer<Int64> { storage! + 6 * capacity }

        func ensure(_ n: Int) {
            guard n > capacity else { return }
            storage?.deallocate()
            capacity = max(n, 256, capacity * 2)
            storage = .allocate(capacity: 7 * capacity)
        }

        deinit { storage?.deallocate() }
    }

    static func readStroke(_ r: inout ByteReader, _ prefix: Prefix, colour: InkColor, ms: Int64,
                           scratch: Scratch, maximumPoints: Int = Layout.maximumStrokePoints) throws(Failure) -> NibInkFile.Stroke {
        let flags = prefix.flags
        let tool = prefix.tool
        let n64 = try r.uv()
        // x, y and t take at least a byte per point each.
        guard n64 >= 1, n64 <= UInt64(r.remaining / 3) else { throw .corrupt("point count") }
        guard n64 <= UInt64(max(0, maximumPoints)) else { throw .corrupt("too many points") }
        let n = Int(n64)
        let stores = flags & Layout.poseFlag != 0 ? InkGrid.Pose.all : Layout.impliedPose(tool)
        let storesPose = stores != .none
        let poseConstant = flags & Layout.poseConstantFlag != 0
        guard storesPose || !poseConstant else { throw .corrupt("pose flags") }
        scratch.ensure(n)
        let X = scratch.x, Y = scratch.y, T = scratch.t, R = scratch.r
        let F = scratch.force, A = scratch.altitude, Z = scratch.azimuth
        let limit = InkGrid.limit
        try secondDifferences(&r, X, n, limit: limit)
        try secondDifferences(&r, Y, n, limit: limit)
        try secondDifferences(&r, T, n, limit: limit)
        if flags & Layout.radiusConstantFlag != 0 {
            let v = try r.sv()
            guard v >= 0, v <= limit else { throw .corrupt("radius") }
            for i in 0..<n { R[i] = v }
        } else {
            try firstDifferences(&r, R, n, range: 0...limit)
        }
        if storesPose {
            let forces: ClosedRange<Int64> = 0...Layout.maximumForce
            let altitudes: ClosedRange<Int64> = 0...Layout.maximumAltitude
            let azimuths: ClosedRange<Int64> = 0...(Layout.azimuthTurn - 1)
            if poseConstant {
                func one(_ out: UnsafeMutablePointer<Int64>, _ range: ClosedRange<Int64>) throws(Failure) {
                    let v = try r.sv()
                    guard range.contains(v) else { throw .corrupt("pose") }
                    for i in 0..<n { out[i] = v }
                }
                if stores.force { try one(F, forces) }
                if stores.altitude { try one(A, altitudes) }
                if stores.azimuth { try one(Z, azimuths) }
            } else {
                if stores.force { try firstDifferences(&r, F, n, range: forces) }
                if stores.altitude { try firstDifferences(&r, A, n, range: altitudes) }
                if stores.azimuth { try azimuthDifferences(&r, Z, n) }
            }
        }
        var mask: InkMaskPath?
        if flags & Layout.maskFlag != 0 { mask = InkMaskPath(try readMask(&r)) }
        var extensions: [Data] = []
        if flags & Layout.extensionFlag != 0 {
            let k = try r.count(atMost: r.remaining, "extension count")
            guard k >= 1 else { throw .corrupt("extension count") }
            extensions.reserveCapacity(k)
            for _ in 0..<k {
                let len = try r.count(atMost: r.remaining, "extension length")
                extensions.append(Data(bytes: r.base + r.pos, count: len))
                r.pos += len
            }
        }
        guard r.remaining == 0 else { throw .corrupt("record longer than its fields") }

        let defaultForce = InkGrid.defaultForce, defaultAltitude = InkGrid.defaultAltitude
        let defaultAzimuth = InkGrid.defaultAzimuth
        var minR = Int64.max, maxR = Int64.min
        let points = [StrokePoint](unsafeUninitializedCapacity: n) { buf, count in
            for i in 0..<n {
                let rq = R[i]
                minR = min(minR, rq); maxR = max(maxR, rq)
                buf.initializeElement(at: i, to: StrokePoint(
                    x: InkGrid.positionValue(X[i]), y: InkGrid.positionValue(Y[i]), t: InkGrid.timeValue(T[i]),
                    r: InkGrid.positionValue(rq),
                    force: stores.force ? InkGrid.forceValue(F[i]) : defaultForce,
                    altitude: stores.altitude ? InkGrid.altitudeValue(A[i]) : defaultAltitude,
                    azimuth: stores.azimuth ? InkGrid.azimuthValue(Z[i]) : defaultAzimuth))
            }
            count = n
        }
        // The nominal width from the median radius, as `EngineInk.decode` derives it.
        let median = minR == maxR ? points[0].r : points.map(\.r).sorted()[n / 2]
        let width = 2 * median / BallPen.widthFactor
        let ratio = prefix.nibRatio.map { InkGrid.nibRatioValue($0) } ?? 1
        let stroke = EngineStroke(tool: tool, color: colour, width: width, points: points, transform: .identity,
                                  nibRatio: ratio, dash: prefix.dash, mask: mask,
                                  shape: flags & Layout.shapeFlag != 0)
        return NibInkFile.Stroke(stroke: stroke, createdAt: Layout.date(ms), extensions: extensions)
    }

    /// x0, x1 - x0, then second differences; every value within +-`limit`.
    @inline(__always)
    static func secondDifferences(_ r: inout ByteReader, _ out: UnsafeMutablePointer<Int64>, _ n: Int,
                                  limit: Int64) throws(Failure) {
        var v = try r.sv()
        guard v >= -limit, v <= limit else { throw .corrupt("value out of range") }
        out[0] = v
        guard n > 1 else { return }
        var d = try r.sv()
        guard d >= -2 * limit, d <= 2 * limit else { throw .corrupt("value out of range") }
        v &+= d
        guard v >= -limit, v <= limit else { throw .corrupt("value out of range") }
        out[1] = v
        // With both values within +-limit the running difference stays within +-2 limit, so nothing overflows.
        var i = 2
        while i < n {
            let dd = try r.sv()
            guard dd >= -4 * limit, dd <= 4 * limit else { throw .corrupt("value out of range") }
            d &+= dd
            v &+= d
            guard v >= -limit, v <= limit else { throw .corrupt("value out of range") }
            out[i] = v
            i += 1
        }
    }

    /// The first value, then first differences; every value within `range`.
    @inline(__always)
    static func firstDifferences(_ r: inout ByteReader, _ out: UnsafeMutablePointer<Int64>, _ n: Int,
                                 range: ClosedRange<Int64>) throws(Failure) {
        var v = try r.sv()
        guard range.contains(v) else { throw .corrupt("value out of range") }
        out[0] = v
        let span = range.upperBound - range.lowerBound
        var i = 1
        while i < n {
            let d = try r.sv()
            guard d >= -span, d <= span else { throw .corrupt("value out of range") }
            v &+= d
            guard range.contains(v) else { throw .corrupt("value out of range") }
            out[i] = v
            i += 1
        }
    }

    /// Azimuth step indices: the first in 0...65534, then differences in -32767...32767, wrapped around the turn.
    static func azimuthDifferences(_ r: inout ByteReader, _ out: UnsafeMutablePointer<Int64>,
                                   _ n: Int) throws(Failure) {
        var v = try r.sv()
        guard v >= 0, v < Layout.azimuthTurn else { throw .corrupt("azimuth") }
        out[0] = v
        var i = 1
        while i < n {
            let d = try r.sv()
            guard d >= -Layout.azimuthHalfTurn, d <= Layout.azimuthHalfTurn else { throw .corrupt("azimuth") }
            v += d
            if v < 0 { v += Layout.azimuthTurn }
            if v >= Layout.azimuthTurn { v -= Layout.azimuthTurn }
            out[i] = v
            i += 1
        }
    }

    /// A mask: ops, then their points as 0.01 pt differences. The first op is a move; an empty op list is an empty
    /// path (a mask that shows nothing).
    static func readMask(_ r: inout ByteReader) throws(Failure) -> CGPath {
        let count = try r.count(atMost: r.remaining, "mask op count")
        let ops = r.base + r.pos
        r.pos += count
        var pointCount = 0
        for k in 0..<count {
            switch ops[k] {
            case Layout.opMove, Layout.opLine: pointCount += 1
            case Layout.opQuad: pointCount += 2
            case Layout.opCubic: pointCount += 3
            case Layout.opClose: break
            default: throw .corrupt("mask op")
            }
        }
        guard count == 0 || ops[0] == Layout.opMove else { throw .corrupt("mask does not start with a move") }
        guard pointCount <= r.remaining / 2 else { throw .corrupt("mask point count") }
        let limit = InkGrid.limit
        var px: Int64 = 0, py: Int64 = 0
        func next() throws(Failure) -> CGPoint {
            let dx = try r.sv(), dy = try r.sv()
            guard dx >= -2 * limit, dx <= 2 * limit, dy >= -2 * limit, dy <= 2 * limit else {
                throw .corrupt("mask point")
            }
            px &+= dx; py &+= dy
            guard px >= -limit, px <= limit, py >= -limit, py <= limit else { throw .corrupt("mask point") }
            return CGPoint(x: InkGrid.positionValue(px), y: InkGrid.positionValue(py))
        }
        let path = CGMutablePath()
        for k in 0..<count {
            switch ops[k] {
            case Layout.opMove: path.move(to: try next())
            case Layout.opLine: path.addLine(to: try next())
            case Layout.opQuad:
                let c = try next()
                path.addQuadCurve(to: try next(), control: c)
            case Layout.opCubic:
                let c1 = try next(), c2 = try next()
                path.addCurve(to: try next(), control1: c1, control2: c2)
            default: path.closeSubpath()
            }
        }
        return path
    }
}
