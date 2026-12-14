import Foundation
import CoreGraphics

/// The tools that cast a shadow while the Apple Pencil hovers, each with its own precise shadow (the Stroke eraser
/// included).
public enum ToolShadowTool: String, CaseIterable, Sendable {
    case ballPen, fountainPen, brushPen, pencil, highlighter, tape
    /// Standard and Stroke eraser share the round rubber; Precision's is a thin round rod.
    case eraser, eraserPrecision, eraserStroke
    case laser
    /// The plain pointer for tools that only point: lasso, text, shapes, sticky note.
    case stylus

    /// Whether the Pencil Pro's barrel roll changes the outline (a flat nib, a chisel, a clip, a flat body). The tape
    /// ignores the roll: its shadow keeps the roll-0 pose, the applicator's wide face flat on the page.
    public var turnsWithRoll: Bool {
        switch self {
        case .brushPen, .tape, .stylus, .eraser, .eraserPrecision, .eraserStroke: false
        default: true
        }
    }
}

/// Nib's tool shadow as a physical projection: each tool is a 3D model in millimetres, life size, built after Nib's own
/// tool icons (ball pen conical tip and clip, fountain pen flared nib with slit and breather
/// hole, brush pen teardrop bristles and ferrule, pencil graphite cone and hexagonal barrel, highlighter chisel and
/// collar on a wide body, eraser a round rubber with a flat end, laser round nose and button). It is lit from straight above, so the
/// shadow starts at the tip under the hover point and runs along the azimuth, foreshortened by the altitude, with the
/// roll turning the flat parts. Every point is softer the higher it is above the page (its height at the tip plus the
/// barrel's rise), and the shadow is faint (PencilKit's own `toolShadowMaxOpacityNormal` 0.05), fades out toward the
/// far end of the barrel, as the Pencil rises and as it stands up.
///
/// Behaviour follows the system's Apple Pencil hover shadow as PencilKit's renderer draws it.
public enum ToolShadowModel {
    /// Screen points per millimetre on an iPad (264 ppi at 2x).
    public static let pointsPerMM = 132.0 / 25.4
    /// Darkest the shadow gets, at the glass (PencilKit's `toolShadowMaxOpacityNormal`).
    public static let maxOpacity = 0.05
    /// Blur (Gaussian sigma, mm) of a point at height z (mm): sigma0 + k z^2, at most `sigmaMax`. (A ceiling of 1.9 was
    /// tried: softer far edges like Apple's, but the barrel's middle then sat a level under the
    /// tip, and Apple's barrel is evenly dark.)
    static let sigma0 = 0.10, sigmaK = 0.0045, sigmaMax = 1.45
    /// The tip's height at the top of the hover range, in the blur's terms (mm).
    static let hoverMM = 6.0
    /// The far end fades from `fadeIn` before the visible length to `fadeOut` past it (mm): a longer tail than lead, as
    /// Apple's faint end runs about 5 mm further than a symmetric fade.
    public static let fadeIn = 9.5, fadeOut = 15.0
    /// Visible length (mm, to half strength) at the glass, and how much shorter it is at the top of the hover range,
    /// per altitude (degrees): PencilKit's renderer measured.
    static let lengthAltitudes: [Double] = [10, 30, 45, 60, 70, 80, 90]
    static let lengthAtGlass: [Double] = [55.8, 55.4, 47.2, 36.2, 30.6, 26.3, 24.0]
    static let lengthLostHigh: [Double] = [4.0, 5.1, 10.5, 9.3, 7.9, 6.9, 6.0]
    /// The whole shadow fades as the Pencil stands up (altitude degrees to strength).
    static let uprightAltitudes: [Double] = [72, 74, 76, 78, 80, 82, 85, 88]
    static let uprightStrength: [Double] = [1, 0.75, 0.44, 0.24, 0.11, 0.047, 0.008, 0]

    // MARK: Fades and blur

    /// Strength (0 to `maxOpacity`): full in the lower half of the hover range, fading to nothing at its top
    /// (PencilKit: `toolShadowFadeInDistance` 10 of `maxZDistance` 20), and fading as the Pencil stands up.
    public static func opacity(altitude: Double, zOffset: Double) -> Double {
        let height = min(max((1 - zOffset) / 0.5, 0), 1)
        return maxOpacity * height * interpolate(degrees(altitude), uprightAltitudes, uprightStrength)
    }

    /// Length (points along the shadow from the tip) where the far-end fade is half way.
    public static func visibleLength(altitude: Double, zOffset: Double) -> Double {
        let a = degrees(altitude), z = min(max(zOffset, 0), 1)
        return (interpolate(a, lengthAltitudes, lengthAtGlass) - z * interpolate(a, lengthAltitudes, lengthLostHigh)) * pointsPerMM
    }

    /// The far-end fade at `s` points along the shadow (1 near the tip, one half at `length`, 0 past the tail): a cubic
    /// on each side of the half point, flat at the outer ends and joined at the half point with one slope (1.5 over the
    /// whole fade's length), so no grey level lingers there (two smoothsteps would both be flat at the half point).
    public static func fade(at s: Double, length: Double) -> Double {
        let a = fadeIn * pointsPerMM, b = fadeOut * pointsPerMM, m = 1.5 / (a + b)
        if s <= length - a { return 1 }
        if s >= length + b { return 0 }
        if s < length {
            let t = (s - (length - a)) / a
            return (2 * t * t * t - 3 * t * t + 1) + (-2 * t * t * t + 3 * t * t) * 0.5 + (t * t * t - t * t) * a * -m
        }
        let t = (s - length) / b
        return (2 * t * t * t - 3 * t * t + 1) * 0.5 + (t * t * t - 2 * t * t + t) * b * -m
    }

    /// Blur bands along the shadow: centres (points from the tip) and the blur there (Gaussian sigma, points). Each band
    /// is the outline at full strength under a ramp mask (`mask`); joined by "over" they make the shadow, so its softness
    /// grows smoothly from the tip and the inside stays even.
    public static func bands(altitude: Double, zOffset: Double, count: Int = 6) -> (centres: [Double], sigmas: [Double]) {
        let top = visibleLength(altitude: altitude, zOffset: zOffset) + fadeOut * pointsPerMM
        let rise = tan(min(max(altitude, 0), 1.5))
        let tipHeight = min(max(zOffset, 0), 1) * hoverMM
        var centres: [Double] = [], sigmas: [Double] = []
        for i in 0..<count {
            let s = top * pow(Double(i) / Double(max(count - 1, 1)), 1.6)
            let z = tipHeight + s / pointsPerMM * rise
            centres.append(s)
            sigmas.append(min(sigmaMax, sigma0 + sigmaK * z * z) * pointsPerMM)
        }
        return (centres, sigmas)
    }

    /// Each band's full alpha; the strength is applied once, as the container's opacity (`opacity / bandScale`).
    public static let bandScale = 0.25

    /// Band `index`'s alpha at `s` (0 to `bandScale`). Bands are drawn at these alphas and joined by "over" (1 - product of
    /// (1 - alpha x coverage)) inside one rasterised container, then faded and scaled to the strength once, so the faint
    /// result is quantised once (no speckle). Between centres c[j] and c[j+1] (t from 0 to 1) the crisper band has
    /// `bandScale` (1 - t) and the softer one the alpha that makes the two exactly `bandScale` inside the shadow,
    /// `bandScale` t / (1 - `bandScale` (1 - t)): no ripple inside, edges within about 4 percent of a linear blend. Each
    /// band is alone at its centre; the first alone before it, the last alone past it.
    public static func mask(_ index: Int, at s: Double, centres c: [Double]) -> Double {
        guard c.indices.contains(index) else { return 0 }
        let k = bandScale
        if index == 0 && s <= c[0] { return k }
        if index == c.count - 1 && s >= c[c.count - 1] { return k }
        if index < c.count - 1, s >= c[index], s < c[index + 1] {
            return k * (1 - (s - c[index]) / max(c[index + 1] - c[index], 1e-9))
        }
        if index > 0, s >= c[index - 1], s < c[index] {
            let t = (s - c[index - 1]) / max(c[index] - c[index - 1], 1e-9)
            return k * t / (1 - k * (1 - t))
        }
        return 0
    }

    // MARK: Outline

    /// The shadow's outline in points: the tip at the origin, +x along the barrel's direction on the page, +y a quarter
    /// turn clockwise from it. Filled with the non-zero rule (the fountain nib's slit and breather hole wind the other way).
    /// `roll` in radians (0 without a Pencil Pro).
    public static func outline(_ tool: ToolShadowTool, altitude: Double, roll: Double) -> CGPath {
        let path = CGMutablePath()
        for p in polygons(tool, altitude: altitude, roll: roll) {
            guard p.points.count >= 3 else { continue }
            var pts = p.points.map { CGPoint(x: $0.x * pointsPerMM, y: $0.y * pointsPerMM) }
            if (signedArea(pts) < 0) == (p.sign > 0) { pts.reverse() }
            path.addLines(between: pts)
            path.closeSubpath()
        }
        return path
    }

    struct Polygon { var sign: Int; var points: [(x: Double, y: Double)] }

    /// Signed polygons in millimetres (shadow-local): hulls of each chain's neighbouring sections, the nib plate in strips,
    /// its holes negative.
    static func polygons(_ tool: ToolShadowTool, altitude: Double, roll: Double) -> [Polygon] {
        let model = ToolModel.model(tool)
        let a = min(max(altitude, 0), .pi / 2)
        let c = cos(a), s = sin(a), cr = cos(roll), sr = sin(roll)
        func project(_ u: Double, _ v: Double, _ w: Double) -> (x: Double, y: Double) {
            let k = v * sr + w * cr
            return (u * c - s * k, v * cr - w * sr)
        }
        // Nothing past the longest visible shadow at this altitude is drawn.
        let cut = (interpolate(degrees(a), lengthAltitudes, lengthAtGlass) + fadeOut + 8) / max(c, 0.05)
        var out: [Polygon] = []
        for chain in model.chains {
            var prev: [(x: Double, y: Double)]?
            for (i, st) in chain.enumerated() {
                let u = min(st.u, cut)
                let pts = st.section.map { project(u, $0.v, $0.w) }
                if let p = prev { out.append(Polygon(sign: 1, points: convexHull(p + pts))) }
                prev = pts
                if st.u >= cut || (i > 0 && chain[i - 1].u >= cut) { break }
            }
        }
        if let plate = model.plate {
            let us = plate.halfWidth.map(\.u)
            var fine: [Double] = []
            let n = 26
            for i in 0...n { fine.append(us[0] + (us[us.count - 1] - us[0]) * Double(i) / Double(n)) }
            fine = Array(Set(fine + us)).sorted()
            func point(_ u: Double, _ f: Double) -> (x: Double, y: Double) {
                let v = f * interpolate(u, us, plate.halfWidth.map(\.r))
                return project(u, v, -(v * v) / (2 * plate.curvature))
            }
            let strips: [Double] = [-1, -0.6, -0.25, 0.25, 0.6, 1]   // the slit and the hole lie inside the middle strip
            for (f0, f1) in zip(strips, strips.dropFirst()) {
                out.append(Polygon(sign: 1, points: fine.map { point($0, f0) } + fine.reversed().map { point($0, f1) }))
            }
            // The slit and the hole lie on the curved plate, so they turn with it.
            let slit = plate.slit, hole = plate.hole
            func onPlate(_ u: Double, _ v: Double) -> (x: Double, y: Double) { project(u, v, -(v * v) / (2 * plate.curvature)) }
            out.append(Polygon(sign: -1, points: [onPlate(slit.from, -slit.width / 2), onPlate(slit.to, -slit.width / 2),
                                                  onPlate(slit.to, slit.width / 2), onPlate(slit.from, slit.width / 2)]))
            out.append(Polygon(sign: -1, points: (0..<16).map { i in
                let t = Double(i) / 16 * 2 * .pi
                return onPlate(hole.u + hole.r * cos(t), hole.r * sin(t))
            }))
        }
        return out
    }

    // MARK: Helpers

    static func degrees(_ r: Double) -> Double { r * 180 / .pi }

    static func interpolate(_ x: Double, _ xs: [Double], _ ys: [Double]) -> Double {
        guard let first = xs.first, let last = xs.last else { return 0 }
        if x <= first { return ys[0] }
        if x >= last { return ys[ys.count - 1] }
        var i = 0
        while xs[i + 1] < x { i += 1 }
        let t = (x - xs[i]) / (xs[i + 1] - xs[i])
        return ys[i] + (ys[i + 1] - ys[i]) * t
    }

    static func signedArea(_ p: [CGPoint]) -> Double {
        var a = 0.0
        for i in p.indices {
            let q = p[(i + 1) % p.count]
            a += Double(p[i].x * q.y - q.x * p[i].y)
        }
        return a / 2
    }

    static func convexHull(_ points: [(x: Double, y: Double)]) -> [(x: Double, y: Double)] {
        let p = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard p.count > 2 else { return p }
        func cross(_ o: (x: Double, y: Double), _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [(x: Double, y: Double)] = [], upper: [(x: Double, y: Double)] = []
        for q in p {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], q) <= 0 { lower.removeLast() }
            lower.append(q)
        }
        for q in p.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], q) <= 0 { upper.removeLast() }
            upper.append(q)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}

/// The tools' 3D models (mm). u runs from the tip along the barrel; a section is a polygon in (v, w), v across the
/// barrel (to the page's side at roll 0), w up from its axis. Barrels are life size (an Apple Pencil is 8.9 mm across).
struct ToolModel {
    struct Station { var u: Double; var section: [(v: Double, w: Double)] }
    struct Plate {
        var halfWidth: [(u: Double, r: Double)]
        /// The nib curves down to its edges with this radius.
        var curvature: Double
        var slit: (from: Double, to: Double, width: Double)
        var hole: (u: Double, r: Double)
    }
    var chains: [[Station]]
    var plate: Plate?

    static func circle(_ r: Double) -> [(v: Double, w: Double)] {
        let n = r < 1 ? 12 : 24
        return (0..<n).map { i in
            let t = Double(i) / Double(n) * 2 * .pi
            return (r * cos(t), r * sin(t))
        }
    }

    static func roundedRect(_ wide: Double, _ high: Double, _ radius: Double) -> [(v: Double, w: Double)] {
        let r = min(radius, wide / 2, high / 2)
        var out: [(v: Double, w: Double)] = []
        let corners: [(Double, Double, Double)] = [(wide / 2 - r, high / 2 - r, 0), (-wide / 2 + r, high / 2 - r, 90),
                                                   (-wide / 2 + r, -high / 2 + r, 180), (wide / 2 - r, -high / 2 + r, 270)]
        for (cx, cy, a0) in corners {
            for k in 0...4 {
                let t = (a0 + 90 * Double(k) / 4) * .pi / 180
                out.append((cx + r * cos(t), cy + r * sin(t)))
            }
        }
        return out
    }

    static func hexagon(_ corner: Double) -> [(v: Double, w: Double)] {
        (0..<6).map { i in
            let t = (30 + 60 * Double(i)) * .pi / 180
            return (corner * cos(t), corner * sin(t))
        }
    }

    static func moved(_ s: [(v: Double, w: Double)], _ dv: Double) -> [(v: Double, w: Double)] { s.map { ($0.v + dv, $0.w) } }

    static func lathe(_ profile: [(Double, Double)]) -> [Station] { profile.map { Station(u: $0.0, section: circle($0.1)) } }

    static func model(_ tool: ToolShadowTool) -> ToolModel {
        switch tool {
        case .ballPen:
            // Always: a long slim metal needle stepping onto the grip cone. The ball, the needle, the step, the grip cone,
            // the barrel; the clip stands off the barrel's side.
            let clip = roundedRect(1.8, 3.0, 0.6)
            return ToolModel(chains: [
                lathe([(0, 0.45), (0.4, 0.5), (6.2, 1.15), (6.6, 1.2), (7.0, 2.3), (7.6, 2.45), (24, 4.1), (27, 4.35), (150, 4.35)]),
                [Station(u: 40, section: moved(roundedRect(1.8, 1.4, 0.6), 5.2)), Station(u: 42, section: moved(clip, 5.2)),
                 Station(u: 88, section: moved(clip, 5.2))],
            ])
        case .fountainPen:
            // Always: the hourglass grip section and the wide cap-thread ring behind the nib. The flared nib (a curved plate
            // with its slit and breather hole, edge-on a thin blade), the section, its finger flare, the ring, the barrel.
            return ToolModel(chains: [lathe([(11.5, 2.5), (12.5, 3.1), (15, 2.7), (19, 2.6), (22, 3.4), (22.6, 3.4), (23.0, 4.95),
                                             (25.5, 4.95), (25.8, 4.6), (150, 4.6)])],
                             plate: Plate(halfWidth: [(0, 0.12), (1, 0.8), (3, 1.9), (6, 3.2), (8.5, 3.9), (10, 3.9), (11.5, 3.4), (13, 3.0)],
                                          curvature: 5, slit: (0.4, 7.0, 0.14), hole: (8.2, 0.65)))
        case .brushPen:
            // Always: the teardrop belly of bristles near the tip, pinched before the ferrule. Then the ferrule, the handle.
            return ToolModel(chains: [lathe([(0, 0.15), (1, 0.75), (3, 1.75), (5.5, 2.6), (8, 2.95), (10.5, 2.8), (13, 2.1), (14.5, 1.75),
                                             (14.8, 2.5), (22, 2.9), (22.6, 3.5), (34, 4.3), (150, 4.3)])])
        case .pencil:
            // Always: one long straight sharpened cone from a fine point, the widest round tool. The graphite point, the
            // wood cone, the hexagonal barrel (its flats and corners turn with the roll).
            return ToolModel(chains: [lathe([(0, 0.25), (2.8, 0.7), (3.0, 0.78), (20, 4.4)])
                                      + [Station(u: 20.6, section: hexagon(5.15)), Station(u: 150, section: hexagon(5.15))]])
        case .highlighter:
            // Always: a short stub and collar stepping onto the fattest body. The chisel (wide across, thin at its edge),
            // the collar, the wide flat body.
            return ToolModel(chains: [[Station(u: 0, section: roundedRect(5.6, 0.5, 0.2)), Station(u: 5, section: roundedRect(5.6, 3.0, 0.5)),
                                       Station(u: 5.2, section: circle(2.9)), Station(u: 8.5, section: circle(2.9)),
                                       Station(u: 8.8, section: circle(3.9)), Station(u: 11, section: circle(3.9)),
                                       Station(u: 13.5, section: roundedRect(11.2, 8.4, 3.2)), Station(u: 150, section: roundedRect(11.2, 8.4, 3.2))]])
        case .tape:
            // Always: a square front, no point at any roll. The applicator head, its neck, the wide flat housing.
            return ToolModel(chains: [[Station(u: 0, section: roundedRect(8.0, 6.4, 0.35)), Station(u: 6.5, section: roundedRect(8.0, 6.4, 0.35)),
                                       Station(u: 6.8, section: roundedRect(6.0, 5.0, 0.8)), Station(u: 9.5, section: roundedRect(6.0, 5.0, 0.8)),
                                       Station(u: 10.5, section: roundedRect(13.0, 7.2, 2.0)), Station(u: 150, section: roundedRect(13.0, 7.2, 2.0))]])
        case .eraser, .eraserStroke, .eraserPrecision:
            // A round rubber with a flat end (a flat, round, thick tip): a cylinder
            // as thick as the barrel, its end face flat with a slight round over at the rim, so the shadow starts with
            // the end disk seen at the Pencil's tilt (a half ellipse R sin(altitude) deep, round at every tilt and
            // direction) and runs on as an even bar, as Apple's eraser does. Then the metal ferrule and the
            // barrel. Precision's rubber is a thin round rod of the same make, held in a cone.
            // Apple's eraser puts the hover point inside the round end, a little behind the end disk's centre (its
            // outline starts 15 px, 1.4 mm, behind the mark and is widest 12 px ahead of it at about 45 degrees): the
            // axis runs `below` under the tip point, so the point stays inside the end disk at every tilt.
            let precision = tool == .eraserPrecision
            let rubber: [(Double, Double)] = precision
                ? [(0, 1.3), (0.15, 1.4), (6, 1.4), (6.2, 2.0), (13, 4.1)]
                : [(0, 3.8), (0.35, 4.1), (12, 4.1)]
            let below = precision ? 0.6 : 1.8
            return ToolModel(chains: [lathe(rubber + [(12.2, 4.3), (18, 4.3), (18.4, 4.45), (150, 4.45)]).map { st in
                Station(u: st.u, section: st.section.map { ($0.v, $0.w - below) })
            }])
        case .laser:
            // Always: a round glass dome narrower than the body, then the bezel ring. The dome, the ring, the body; the
            // button on its side.
            let dome = [0, 0.2, 0.5, 1.0, 1.6, 2.2, 2.7].map { u in (u, max(sqrt(max(2.7 * 2.7 - (2.7 - u) * (2.7 - u), 0)), 0.2)) }
            let button = roundedRect(1.6, 3.4, 0.7), edge = roundedRect(1.0, 2.6, 0.4)
            return ToolModel(chains: [
                lathe(dome + [(4.6, 2.7), (4.9, 4.9), (7.6, 4.9), (7.9, 4.3), (150, 4.3)]),
                [Station(u: 22, section: moved(edge, 4.7)), Station(u: 23, section: moved(button, 4.95)),
                 Station(u: 30, section: moved(button, 4.95)), Station(u: 31, section: moved(edge, 4.7))],
            ])
        case .stylus:
            // Always: a blunt rounded nub swelling in a convex bullet nose to the barrel; no point, no step.
            return ToolModel(chains: [lathe([(0, 1.2), (0.35, 1.6), (1.0, 2.0), (2.5, 2.6), (5, 3.3), (8, 3.85), (11, 4.2), (14, 4.4),
                                             (16, 4.45), (150, 4.45)])])
        }
    }
}
