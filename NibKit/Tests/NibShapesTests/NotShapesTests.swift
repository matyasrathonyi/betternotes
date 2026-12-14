import CoreGraphics
import Foundation
import Testing
@testable import NibShapes

/// Strokes that are not shapes. An earlier recogniser snapped a closed semicircle to a triangle every time, trapezoids and a held "D" to rectangles or triangles and a
/// handwritten "a" to a rectangle or a circle; the one before it left all of them as drawn. The
/// generator and seeds are fixed (200 per case, hold appended, hold radius 7.4), so the printed counts stay
/// comparable between runs.
@Suite struct NotShapesTests {
    static let n = 200

    static var options: ShapeOptions { var o = ShapeOptions(); o.holdRadius = 7.4; return o }

    static func wobble(_ pts: [Vec], _ r: inout Rand, amp: Double) -> [Vec] {
        let f1 = r.uniform(2...5), p1 = r.uniform(0...6.28)
        let total = pathLength(pts)
        var acc = 0.0
        var out: [Vec] = []
        for (i, p) in pts.enumerated() {
            if i > 0 { acc += distance(pts[i - 1], p) }
            let s = total > 0 ? acc / total : 0
            out.append(p + Vec(amp * sin(2 * .pi * f1 * s + p1), amp * cos(2 * .pi * f1 * s * 1.3 + p1)))
        }
        return out
    }

    static func arc(_ c: Vec, _ rx: Double, _ ry: Double, from a0: Double, sweep: Double) -> [Vec] {
        let steps = max(20, Int(abs(sweep) * 30))
        return (0...steps).map { i in
            let a = a0 + sweep * Double(i) / Double(steps)
            return c + Vec(rx * cos(a), ry * sin(a))
        }
    }

    static func cases() -> [(String, (inout Rand) -> [Vec])] { [
        // A held "C" or open arc of 270 to 320 degrees, size 20 to 200 pt.
        ("C arc 270-300", { r in
            let R = r.uniform(20...200)
            return arc(Vec(400, 400), R, R * r.uniform(0.85...1.0), from: r.uniform(0.3...0.7), sweep: r.uniform(270...300) * .pi / 180)
        }),
        ("C arc 300-320", { r in
            let R = r.uniform(20...200)
            return arc(Vec(400, 400), R, R * r.uniform(0.85...1.0), from: r.uniform(0.3...0.7), sweep: r.uniform(300...320) * .pi / 180)
        }),
        // "U" with an open top.
        ("U", { r in
            let w = r.uniform(10...60), h = r.uniform(12...60)
            let base = Vec(300, 300)
            var p: [Vec] = [base, base + Vec(0, h)]
            p += arc(base + Vec(w / 2, h), w / 2, w / 3, from: .pi, sweep: -.pi).dropFirst()
            p.append(base + Vec(w, 0))
            return p
        }),
        // "D": a stem then a round bowl back to the top.
        ("D", { r in
            let h = r.uniform(12...60), w = h * r.uniform(0.5...0.9)
            let top = Vec(300, 300)
            var p: [Vec] = [top, top + Vec(0, h)]
            p += arc(top + Vec(0, h / 2), w, h / 2, from: .pi / 2, sweep: -.pi).dropFirst()
            return p
        }),
        // Letter "O" / digit "0": oval with overlap, small.
        ("O small", { r in
            let h = r.uniform(10...30)
            return arc(Vec(300, 300), h / 2 * r.uniform(0.6...1.0), h / 2, from: -.pi / 2, sweep: -2 * .pi * r.uniform(0.95...1.1))
        }),
        // Digit "0": tall narrow oval.
        ("0 tall", { r in
            let h = r.uniform(12...40)
            return arc(Vec(300, 300), h / 2 * r.uniform(0.4...0.6), h / 2, from: -.pi / 2, sweep: -2 * .pi * r.uniform(0.95...1.08))
        }),
        // Handwritten "a": a bowl then a stem down at the right.
        ("a", { r in
            let h = r.uniform(8...30)
            var p = arc(Vec(300, 300), h / 2, h / 2, from: -0.3, sweep: -2 * .pi + 0.3)
            p.append(Vec(300 + h / 2, 300 + h / 2 + r.uniform(0...4)))
            return p
        }),
        // Digit "4" in one stroke: down-left diagonal, across, then up through the crossbar and down.
        ("4", { r in
            let h = r.uniform(12...50)
            let t = Vec(300, 300)
            return [t + Vec(h * 0.4, 0), t + Vec(0, h * 0.6), t + Vec(h * 0.6, h * 0.6), t + Vec(h * 0.45, h * 0.45),
                    t + Vec(h * 0.45, h)]
        }),
        // Letter "A" in one stroke with crossbar: up, down, back, across.
        ("A", { r in
            let h = r.uniform(12...50)
            let b = Vec(300, 300 + h)
            return [b, b + Vec(h * 0.35, -h), b + Vec(h * 0.7, 0), b + Vec(h * 0.52, -h * 0.45), b + Vec(h * 0.18, -h * 0.45)]
        }),
        // Line with a hook at the end (open, held).
        ("line hook", { r in
            let L = r.uniform(30...300), ang = r.uniform(0...6.28)
            let d = Vec(cos(ang), sin(ang)), nrm = Vec(-d.y, d.x)
            let a = Vec(400, 400), b = a + d * L
            let hook = r.uniform(3...10)
            return [a, b, b + nrm * hook - d * hook * 0.6]
        }),
        // A hand circle that comes back to the start and keeps going a bit (overlap), lumpy.
        ("lumpy circle", { r in
            let R = r.uniform(30...150)
            return (0...120).map { i in
                let a = Double(i) / 120 * 2 * .pi * 1.05
                return Vec(400, 400) + Vec(cos(a), sin(a)) * R * (1 + 0.07 * sin(3 * a + 1))
            }
        }),
        // Teardrop/leaf (one pointed end): should be ink or ellipse, not triangle.
        ("teardrop", { r in
            let R = r.uniform(20...120)
            return (0...120).map { i in
                let a = Double(i) / 120 * 2 * .pi
                return Vec(400, 400) + Vec(R * cos(a), R * 0.6 * sin(a) * pow(sin(a / 2), 1.0))
            }
        }),
        // Heart shape.
        ("heart", { r in
            let s = r.uniform(2...8)
            return (0...160).map { i in
                let t = Double(i) / 160 * 2 * .pi
                return Vec(400, 400) + Vec(16 * pow(sin(t), 3), -(13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t))) * s
            }
        }),
        // Semicircle closed by its diameter (a "D" big, like a protractor sketch).
        ("semicircle", { r in
            let R = r.uniform(30...150)
            var p = arc(Vec(400, 400), R, R, from: 0, sweep: -.pi)
            p.append(Vec(400 + R, 400))
            return p
        }),
        // Pentagon.
        ("pentagon", { r in
            let R = r.uniform(30...150)
            return (0...5).map { i in Vec(400, 400) + Vec(cos(Double(i) * 2 * .pi / 5 - .pi / 2), sin(Double(i) * 2 * .pi / 5 - .pi / 2)) * R }
        }),
        // Rhombus (diamond), sides equal, angles 60/120.
        ("rhombus 60", { r in
            let s = r.uniform(30...150)
            let a = Vec(400, 400)
            let u = Vec(s, 0), v = Vec(s * 0.5, s * 0.866)
            return [a, a + u, a + u + v, a + v, a]
        }),
        // Trapezoid.
        ("trapezoid", { r in
            let w = r.uniform(40...200), h = w * r.uniform(0.4...0.8)
            let a = Vec(400, 400)
            return [a, a + Vec(w, 0), a + Vec(w * 0.75, h), a + Vec(w * 0.25, h), a]
        }),
        // A star (one stroke, 5 points).
        ("star", { r in
            let R = r.uniform(30...150)
            return (0...5).map { i in Vec(400, 400) + Vec(cos(Double(i * 2) * 2 * .pi / 5 - .pi / 2), sin(Double(i * 2) * 2 * .pi / 5 - .pi / 2)) * R }
        }),
    ] }

    /// Snap counts per kind for case `name` (the reviewer's run: same seed per case index).
    static func counts(_ name: String) -> [ShapeKind: Int] {
        let all = cases()
        let ci = all.firstIndex { $0.0 == name }!
        var r = Rand(79_000 &+ UInt64(ci))
        var counts: [ShapeKind: Int] = [:]
        for _ in 0..<n {
            var pts = all[ci].1(&r)
            pts = resample(pts, count: max(8, Int(pathLength(pts) / 1.0)))
            pts = wobble(pts, &r, amp: r.uniform(0...max(0.3, 0.01 * pathLength(pts) / 6)))
            let s = penSamples(pts, jitter: r.uniform(0.2...0.6), hold: true, &r)
            let res = ShapeRecognizer.recognize(s, options: options)
            counts[res.isSnappable ? res.kind : .none, default: 0] += 1
        }
        return counts
    }

    static func table(_ c: [ShapeKind: Int]) -> String {
        ShapeKind.allCases.compactMap { k in c[k].map { "\(k.rawValue) \($0)" } }.joined(separator: ", ")
    }

    /// A closed semicircle, a trapezoid, a held "D" and a handwritten "a" stay as drawn.
    @Test(arguments: ["semicircle", "trapezoid", "D", "a"])
    func notASnappableShape(_ name: String) {
        let c = Self.counts(name)
        print("not-shapes \(name): \(Self.table(c))")
        #expect(c[.none, default: 0] == Self.n, "\(name): \(Self.table(c))")
    }

    /// Held "C"s of 300 to 320 degrees close far less often than with the earlier recogniser (193 of 200; 115 before
    /// it; 137 here, where the limit keeps hand circles at 297 of 300), and ones of 270 to 300 degrees never (10
    /// earlier). Slow, jittery Cs: `HeldArcTests`.
    @Test func heldCArcsStayOpen() {
        let wide = Self.counts("C arc 300-320"), narrow = Self.counts("C arc 270-300")
        let round: ([ShapeKind: Int]) -> Int = { $0[.circle, default: 0] + $0[.ellipse, default: 0] }
        print("C arcs 300-320: \(Self.table(wide)); 270-300: \(Self.table(narrow))")
        #expect(round(wide) <= 140, "C arc 300-320: \(Self.table(wide))")
        #expect(round(narrow) == 0, "C arc 270-300: \(Self.table(narrow))")
    }

    /// Every case, printed as a table (no expectations beyond the four above).
    @Test func reviewerTable() {
        for (name, _) in Self.cases() { print("REV79 \(name): \(Self.table(Self.counts(name)))") }
    }
}
