import CoreGraphics
import Foundation
@testable import NibInkFile
import NibStroke

/// SplitMix64: deterministic, seeded.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
}

enum Fixture {
    static let palette: [InkColor] = [
        InkColor.inkBlack, InkColor(r: 0, g: 0.48, b: 1), InkColor(r: 0.9, g: 0.1, b: 0.2),
        InkColor(r: 1, g: 0.85, b: 0.1, a: 0.5), InkColor(r: 0.123456, g: 0.654321, b: 0.333333, a: 0.77),
    ]

    /// A handwriting-like stroke: a wobbly line with varying speed, force, tilt and (for the variable tools) radius.
    static func points(_ n: Int, tool: EngineTool, origin: CGPoint = CGPoint(x: 72, y: 100),
                       rng: inout SeededRNG) -> [StrokePoint] {
        var out: [StrokePoint] = []
        out.reserveCapacity(n)
        var x = Double(origin.x), y = Double(origin.y), t = rng.range(0, 0.002)
        var heading = rng.range(-0.5, 0.5)
        let baseR = rng.range(0.4, 2.5)
        var force = rng.range(0.1, 1.5), altitude = rng.range(0.6, 1.4), azimuth = rng.range(-3.1, 3.1)
        let nibAngle = rng.range(-1.5, 1.5)
        for i in 0..<n {
            let speed = rng.range(0.2, 2.5)
            heading += rng.range(-0.35, 0.35)
            x += cos(heading) * speed
            y += sin(heading) * speed
            t += rng.range(1.0 / 250, 1.0 / 90)
            force = min(max(force + rng.range(-0.08, 0.08), 0), 4.2)
            altitude = min(max(altitude + rng.range(-0.02, 0.02), 0.2), .pi / 2)
            azimuth += rng.range(-0.05, 0.05)
            if azimuth > .pi { azimuth -= 2 * .pi }
            if azimuth < -.pi { azimuth += 2 * .pi }
            let r: Double
            switch tool {
            case .ballPen, .highlighter: r = baseR
            case .fountainPen, .brushPen: r = baseR * (0.5 + 0.5 * min(force, 2)) + 0.001 * Double(i % 7)
            case .pencil: r = baseR
            }
            out.append(StrokePoint(x: x, y: y, t: t, r: r, force: force, altitude: altitude,
                                   azimuth: tool == .fountainPen ? nibAngle : azimuth))
        }
        return out
    }

    static func stroke(_ tool: EngineTool, n: Int = 60, origin: CGPoint = CGPoint(x: 72, y: 100),
                       rng: inout SeededRNG) -> EngineStroke {
        let pts = points(n, tool: tool, origin: origin, rng: &rng)
        let color = palette[Int(rng.next() % UInt64(palette.count))]
        return EngineStroke(tool: tool, color: color, width: 2 * pts[0].r, points: pts,
                            nibRatio: tool == .fountainPen ? rng.range(0.05, 0.6) : 1)
    }

    static let epoch = Date(timeIntervalSinceReferenceDate: 815_000_000.123_456)

    /// A page of `count` strokes laid out like lines of writing, every tool mixed in, some masked.
    static func page(_ count: Int, seed: UInt64, maskEvery: Int = 12) -> [NibInkFile.Stroke] {
        var rng = SeededRNG(seed)
        var out: [NibInkFile.Stroke] = []
        var created = epoch
        for i in 0..<count {
            let tool = EngineTool.allCases[Int(rng.next() % 5)]
            let origin = CGPoint(x: 40 + Double(i % 12) * 45, y: 60 + Double(i / 12 % 30) * 24)
            var s = stroke(tool, n: 40 + Int(rng.next() % 140), origin: origin, rng: &rng)
            if maskEvery > 0, i % maskEvery == 5 {
                let b = s.bounds
                let e = StrokeErasing.Eraser(points: [CGPoint(x: b.midX, y: b.minY - 4), CGPoint(x: b.midX, y: b.maxY + 4)],
                                             radius: 2)
                if let m = StrokeErasing.mask(s, eraser: e)?.first { s = m }
            }
            created = created.addingTimeInterval(rng.range(0.1, 3))
            out.append(NibInkFile.Stroke(stroke: s, createdAt: created))
        }
        return out
    }

    /// The milliseconds the file keeps of a date.
    static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSinceReferenceDate * 1000).rounded()) }
}

/// What the file must give back for `s`: page points snapped per tool, colour snapped, mask in page space on the grid.
func expectSnapped(_ decoded: EngineStroke, of s: EngineStroke) -> [String] {
    var problems: [String] = []
    if decoded.tool != s.tool { problems.append("tool") }
    if decoded.transform != .identity { problems.append("transform") }
    if decoded.color != InkGrid.snapped(s.color) { problems.append("colour") }
    let nib = InkGrid.nibRatioUnits(s.nibRatio)
    let ratio = nib < 65535 ? InkGrid.snappedNibRatio(s.nibRatio) : 1
    // A flat nib keeps its azimuth (its angle) whatever the tool (`InkGrid.pose(for:nibRatio:)`).
    let want = InkGrid.snapped(s.pagePoints, tool: s.tool, nibRatio: ratio)
    if decoded.points != want {
        problems.append("points")
    }
    if decoded.nibRatio != ratio { problems.append("nib ratio") }
    if decoded.shape != s.shape { problems.append("shape") }
    if decoded.dash != Encoder.storedDash(s) { problems.append("dash") }
    let mask = Encoder.pageMaskPath(s).map { InkGrid.snapped($0) }
    if decoded.mask?.path != mask { problems.append("mask") }
    let rs = want.map(\.r)
    let median = rs.min() == rs.max() ? rs[0] : rs.sorted()[rs.count / 2]
    if decoded.width != 2 * median / BallPen.widthFactor { problems.append("width") }
    return problems
}

extension Data {
    /// `self` with its last four bytes replaced by the CRC32C of the rest (a damaged file that passes the check).
    func withRecomputedCRC() -> Data {
        guard count >= 4 else { return self }
        var d = self
        let crc = d.prefix(count - 4).withUnsafeBytes { CRC32C.checksum($0) }
        let n = count
        for k in 0..<4 { d[d.startIndex + n - 4 + k] = UInt8(truncatingIfNeeded: crc >> (8 * UInt32(k))) }
        return d
    }
}
