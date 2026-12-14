import Compression
import CoreGraphics
import Foundation
import NibStroke

/// Writes `.nibink` files (docs/FORMAT.md section 15).
enum Encoder {
    /// Integer channels of one stroke, reused across strokes (no allocation per point or per stroke).
    final class Scratch {
        private(set) var capacity = 0
        private var storage: UnsafeMutablePointer<Int64>?
        // Seven channels of `capacity` values each: x, y, t, r, force, altitude, azimuth.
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

    struct DirectoryEntry {
        var length: Int
        var minX: Int64, minY: Int64, maxX: Int64, maxY: Int64
    }

    static func encode(_ strokes: [NibInkFile.Stroke]) -> Data {
        var totalPoints = 0
        for s in strokes { totalPoints += s.stroke.points.count }
        let body = ByteSink(capacity: 64 + strokes.count * 32 + totalPoints * 6)
        let scratch = Scratch()
        var colours: [UInt32] = []
        var colourIndex: [UInt32: Int] = [:]
        var directory: [DirectoryEntry] = []
        directory.reserveCapacity(strokes.count)
        var previousMs: Int64?

        for s in strokes {
            let e = s.stroke
            let pts = e.pagePoints
            guard !pts.isEmpty else { continue }   // a stroke without points is not written
            let c = e.color
            let rgba = UInt32(InkGrid.colorUnits(c.r)) | UInt32(InkGrid.colorUnits(c.g)) << 8
                | UInt32(InkGrid.colorUnits(c.b)) << 16 | UInt32(InkGrid.colorUnits(c.a)) << 24
            let ci: Int
            if let k = colourIndex[rgba] {
                ci = k
            } else {
                ci = colours.count
                colourIndex[rgba] = ci
                colours.append(rgba)
            }
            let ms = Layout.ms(s.createdAt)
            let msDelta = previousMs.map { ms - $0 } ?? ms
            previousMs = ms
            let start = body.count
            var entry = record(e, points: pts, colour: ci, msDelta: msDelta, extensions: s.extensions,
                               into: body, scratch: scratch)
            entry.length = body.count - start
            directory.append(entry)
        }

        // Compress the body when that shrinks it.
        let bodyLength = body.count
        var stored: UnsafeRawBufferPointer = body.buffer
        var compressed: UnsafeMutablePointer<UInt8>?
        defer { compressed?.deallocate() }
        var isCompressed = false
        if bodyLength > 0 {
            let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: bodyLength)
            compressed = dst
            let n = compression_encode_buffer(dst, bodyLength, body.base, bodyLength, nil, COMPRESSION_LZFSE)
            if n > 0, n < bodyLength {
                stored = UnsafeRawBufferPointer(start: dst, count: n)
                isCompressed = true
            }
        }

        let out = ByteSink(capacity: Layout.minimumFile + colours.count * 4 + directory.count * 24 + 20 + stored.count)
        out.reserve(Layout.fixedHeader + 20 + colours.count * 4)
        for b in NibInkFile.magic { out.u8(b) }
        out.u8(NibInkFile.formatVersion)
        out.u8(Layout.readerVersion)
        out.u16(isCompressed ? Layout.compressedFlag : 0)
        out.uv(UInt64(directory.count))
        out.uv(UInt64(colours.count))
        for c in colours { out.u32(c) }
        out.reserve(directory.count * 50)
        for d in directory {
            out.uv(UInt64(d.length))
            out.sv(Layout.floorPoints(d.minX)); out.sv(Layout.floorPoints(d.minY))
            out.sv(Layout.ceilPoints(d.maxX)); out.sv(Layout.ceilPoints(d.maxY))
        }
        out.reserve(20)
        out.uv(UInt64(bodyLength))
        out.uv(UInt64(stored.count))
        out.bytes(stored)
        let crc = CRC32C.checksum(out.buffer)
        out.reserve(4)
        out.u32(crc)
        return Data(bytes: out.base, count: out.count)
    }

    /// Writes one stroke record; returns its directory entry (bounds in 0.01 pt units; the length is set by the
    /// caller).
    static func record(_ e: EngineStroke, points pts: [StrokePoint], colour: Int, msDelta: Int64,
                       extensions: [Data], into out: ByteSink, scratch: Scratch) -> DirectoryEntry {
        let n = pts.count
        let tool = e.tool
        // A flat nib's azimuth holds its angle, whatever the tool (a brush with Tip Flatness, a converted brush).
        let keep = InkGrid.pose(for: tool, nibRatio: InkGrid.nibRatioValue(InkGrid.nibRatioUnits(e.nibRatio)))
        let implied = Layout.impliedPose(tool)
        // The pose flag stores all three channels; it is set when the tool keeps more than its implied channels.
        let poseFlag = keep != implied && keep != .none
        let stores = poseFlag ? InkGrid.Pose.all : implied
        let storesPose = stores != .none
        scratch.ensure(n)
        let X = scratch.x, Y = scratch.y, T = scratch.t, R = scratch.r
        let F = scratch.force, A = scratch.altitude, Z = scratch.azimuth
        let defaultForce = InkGrid.forceUnits(InkGrid.defaultForce)
        let defaultAltitude = InkGrid.altitudeUnits(InkGrid.defaultAltitude)
        let defaultAzimuth = InkGrid.azimuthUnits(InkGrid.defaultAzimuth)
        var minX = Int64.max, minY = Int64.max, maxX = Int64.min, maxY = Int64.min
        var radiusConstant = true, poseConstant = true
        pts.withUnsafeBufferPointer { p in
            for i in 0..<n {
                let q = p[i]
                let x = InkGrid.positionUnits(q.x), y = InkGrid.positionUnits(q.y), r = InkGrid.radiusUnits(q.r)
                X[i] = x; Y[i] = y; R[i] = r
                T[i] = InkGrid.timeUnits(q.t)
                minX = min(minX, x - r); maxX = max(maxX, x + r)
                minY = min(minY, y - r); maxY = max(maxY, y + r)
                if r != R[0] { radiusConstant = false }
                if storesPose {
                    if stores.force { F[i] = keep.force ? InkGrid.forceUnits(q.force) : defaultForce }
                    if stores.altitude { A[i] = keep.altitude ? InkGrid.altitudeUnits(q.altitude) : defaultAltitude }
                    if stores.azimuth { Z[i] = keep.azimuth ? InkGrid.azimuthUnits(q.azimuth) : defaultAzimuth }
                    if (stores.force && F[i] != F[0]) || (stores.altitude && A[i] != A[0])
                        || (stores.azimuth && Z[i] != Z[0]) { poseConstant = false }
                }
            }
        }

        let nib = InkGrid.nibRatioUnits(e.nibRatio)
        let dash = storedDash(e)
        let mask = pageMaskPath(e)
        var flags: UInt8 = 0
        if mask != nil { flags |= Layout.maskFlag }
        if e.shape { flags |= Layout.shapeFlag }
        if dash != nil { flags |= Layout.dashFlag }
        if radiusConstant { flags |= Layout.radiusConstantFlag }
        if storesPose && poseConstant { flags |= Layout.poseConstantFlag }
        if nib < UInt16.max { flags |= Layout.nibRatioFlag }
        if poseFlag { flags |= Layout.poseFlag }
        if !extensions.isEmpty { flags |= Layout.extensionFlag }

        // Header, then x, y, t (10 bytes per varint at most), r and pose.
        let channels = 4 + (stores.force ? 1 : 0) + (stores.altitude ? 1 : 0) + (stores.azimuth ? 1 : 0)
        out.reserve(48 + 10 * n * channels)
        out.u8(tool.rawValue)
        out.u8(flags)
        out.uv(UInt64(colour))
        if flags & Layout.nibRatioFlag != 0 { out.u16(nib) }
        if let dash { out.u8(dash.step); out.u8(dash.kind.rawValue) }
        out.sv(msDelta)
        out.uv(UInt64(n))
        secondDifferences(X, n, out)
        secondDifferences(Y, n, out)
        secondDifferences(T, n, out)
        if radiusConstant { out.sv(R[0]) } else { firstDifferences(R, n, out) }
        if storesPose {
            if poseConstant {
                if stores.force { out.sv(F[0]) }
                if stores.altitude { out.sv(A[0]) }
                if stores.azimuth { out.sv(Z[0]) }
            } else {
                if stores.force { firstDifferences(F, n, out) }
                if stores.altitude { firstDifferences(A, n, out) }
                if stores.azimuth { azimuthDifferences(Z, n, out) }
            }
        }
        if let mask { writeMask(mask, into: out) }
        if !extensions.isEmpty {
            out.reserve(10)
            out.uv(UInt64(extensions.count))
            for x in extensions {
                out.reserve(10)
                out.uv(UInt64(x.count))
                x.withUnsafeBytes { out.bytes($0) }
            }
        }
        return DirectoryEntry(length: 0, minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    // Values are within +-2^40 (`InkGrid.limit`), so these differences cannot overflow.
    @inline(__always) static func secondDifferences(_ v: UnsafeMutablePointer<Int64>, _ n: Int, _ out: ByteSink) {
        out.sv(v[0])
        guard n > 1 else { return }
        out.sv(v[1] &- v[0])
        var i = 2
        while i < n {
            out.sv(v[i] &- 2 &* v[i - 1] &+ v[i - 2])
            i += 1
        }
    }

    @inline(__always) static func firstDifferences(_ v: UnsafeMutablePointer<Int64>, _ n: Int, _ out: ByteSink) {
        out.sv(v[0])
        var i = 1
        while i < n {
            out.sv(v[i] &- v[i - 1])
            i += 1
        }
    }

    /// Azimuth step indices (0...65534) as the first value, then differences wrapped into -32767...32767.
    static func azimuthDifferences(_ v: UnsafeMutablePointer<Int64>, _ n: Int, _ out: ByteSink) {
        out.sv(v[0])
        var i = 1
        while i < n {
            var d = v[i] - v[i - 1]
            if d > Layout.azimuthHalfTurn { d -= Layout.azimuthTurn }
            if d < -Layout.azimuthHalfTurn { d += Layout.azimuthTurn }
            out.sv(d)
            i += 1
        }
    }

    /// The mask's ops, then every point of every op as 0.01 pt differences from the point before (the first from 0, 0).
    /// An empty path is written as it is (no ops): it reads back as an empty mask, the stroke shown nowhere.
    static func writeMask(_ path: CGPath, into out: ByteSink) {
        var ops: [UInt8] = []
        var coords: [Int64] = []
        path.applyWithBlock { el in
            let e = el.pointee
            func add(_ k: Int) {
                coords.append(InkGrid.positionUnits(Double(e.points[k].x)))
                coords.append(InkGrid.positionUnits(Double(e.points[k].y)))
            }
            switch e.type {
            case .moveToPoint: ops.append(Layout.opMove); add(0)
            case .addLineToPoint: ops.append(Layout.opLine); add(0)
            case .addQuadCurveToPoint: ops.append(Layout.opQuad); add(0); add(1)
            case .addCurveToPoint: ops.append(Layout.opCubic); add(0); add(1); add(2)
            case .closeSubpath: ops.append(Layout.opClose)
            @unknown default: break
            }
        }
        out.reserve(10 + ops.count + coords.count * 10)
        out.uv(UInt64(ops.count))
        for op in ops { out.u8(op) }
        var px: Int64 = 0, py: Int64 = 0
        var i = 0
        while i < coords.count {
            out.sv(coords[i] - px); out.sv(coords[i + 1] - py)
            px = coords[i]; py = coords[i + 1]
            i += 2
        }
    }

    /// `e`'s mask in page space (its transform applied), nil without one (`EngineInk.pageMaskPath`).
    static func pageMaskPath(_ e: EngineStroke) -> CGPath? {
        guard let m = e.mask?.path else { return nil }
        guard e.transform != .identity else { return m }
        var t = e.transform
        return m.copy(using: &t) ?? m
    }

    /// The dash as stored: the points are stored in page space, so a lasso resize's scale goes into the pattern's
    /// size, rounded to its step (`EngineInk.storedDash`).
    static func storedDash(_ e: EngineStroke) -> StrokeDash.Pattern? {
        guard let d = e.dash else { return nil }
        let k = e.transform == .identity ? 1 : e.transform.meanScale
        if d.scale == 1, k == 1 { return d }
        return StrokeDash.Pattern(d.kind, width: d.unit * k)
    }
}
