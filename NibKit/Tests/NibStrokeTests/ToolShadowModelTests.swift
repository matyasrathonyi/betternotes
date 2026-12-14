import Testing
import CoreGraphics
import Darwin
@testable import NibStroke

/// Nib's tool shadow model (ToolShadowModel.swift): the projection, roll, fades and blur bands.
struct ToolShadowModelTests {
    let mm = ToolShadowModel.pointsPerMM
    func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * mm, y: y * mm) }

    @Test func everyToolHasAnOutlineFromTheTip() {
        for tool in ToolShadowTool.allCases {
            let path = ToolShadowModel.outline(tool, altitude: .pi / 4, roll: 0)
            let b = path.boundingBoxOfPath
            #expect(!b.isEmpty, "\(tool)")
            // The tip is at the origin: nothing reaches more than a ball's radius behind it.
            #expect(b.minX > -3 * mm && b.minX < 1 * mm, "\(tool) \(b)")
            #expect(b.maxX > 40 * mm, "\(tool) \(b)")
        }
    }

    @Test func barrelIsLifeSize() {
        // Ball pen at 45 degrees: the barrel is 8.6 mm across (the clip is on the +y side at roll 0).
        let path = ToolShadowModel.outline(.ballPen, altitude: .pi / 4, roll: 0)
        #expect(path.contains(p(25, -4.1)))
        #expect(!path.contains(p(25, -4.5)))
        // The cone near the tip is narrow: 1 mm along, under 1.5 mm across.
        #expect(path.contains(p(1, 0)))
        #expect(!path.contains(p(1, 1.5)))
    }

    @Test func fountainNibTurnsWithRoll() {
        let flat = ToolShadowModel.outline(.fountainPen, altitude: .pi / 4, roll: 0)
        let edgeOn = ToolShadowModel.outline(.fountainPen, altitude: .pi / 4, roll: .pi / 2)
        let x = 9 * cos(Double.pi / 4)
        #expect(flat.contains(p(x, -3.2)) && flat.contains(p(x, 3.2)))
        #expect(!edgeOn.contains(p(x, -3.2)) && !edgeOn.contains(p(x, 3.2)))
        // The breather hole lets the light through while the nib faces the page.
        #expect(!flat.contains(p(8.2 * cos(Double.pi / 4), 0)))
        #expect(flat.contains(p(5 * cos(Double.pi / 4), 1.5)))
    }

    @Test func roundToolsIgnoreRoll() {
        let a = ToolShadowModel.outline(.stylus, altitude: 0.8, roll: 0).boundingBoxOfPath
        let b = ToolShadowModel.outline(.stylus, altitude: 0.8, roll: 1.3).boundingBoxOfPath
        #expect(abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5)
        #expect(!ToolShadowTool.stylus.turnsWithRoll && ToolShadowTool.highlighter.turnsWithRoll)
    }

    /// The tape's shadow never turns with the roll.
    @Test func tapeIgnoresRoll() {
        #expect(!ToolShadowTool.tape.turnsWithRoll)
    }

    @Test func lengthFollowsTiltAndHeight() {
        let low = ToolShadowModel.visibleLength(altitude: 0.5, zOffset: 0)
        let mid = ToolShadowModel.visibleLength(altitude: 0.9, zOffset: 0)
        let upright = ToolShadowModel.visibleLength(altitude: 1.4, zOffset: 0)
        #expect(low > mid && mid > upright)
        #expect(ToolShadowModel.visibleLength(altitude: 0.9, zOffset: 1) < mid)
        // About 47 mm at 45 degrees on the glass (PencilKit's renderer).
        #expect(abs(ToolShadowModel.visibleLength(altitude: .pi / 4, zOffset: 0) / mm - 47.2) < 0.1)
    }

    @Test func faintAndFadingWithHeightAndUpright() {
        #expect(ToolShadowModel.opacity(altitude: 0.8, zOffset: 0.3) == 0.05)
        #expect(abs(ToolShadowModel.opacity(altitude: 0.8, zOffset: 0.75) - 0.025) < 1e-9)
        #expect(ToolShadowModel.opacity(altitude: 0.8, zOffset: 1) == 0)
        #expect(ToolShadowModel.opacity(altitude: 80 * .pi / 180, zOffset: 0) < 0.006)
        #expect(ToolShadowModel.opacity(altitude: 89 * .pi / 180, zOffset: 0) == 0)
    }

    @Test func softerAlongTheBarrelAndHigher() {
        let low = ToolShadowModel.bands(altitude: 0.8, zOffset: 0.1)
        #expect(low.centres.first == 0)
        #expect(zip(low.sigmas, low.sigmas.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(low.sigmas[0] < 0.2 * mm)   // crisp at the tip
        #expect(low.sigmas.last! > 1 * mm)  // soft along the barrel
        let high = ToolShadowModel.bands(altitude: 0.8, zOffset: 0.9)
        #expect(high.sigmas[0] > low.sigmas[0])
        // Bands join by "over": exactly the bands' scale inside the shadow everywhere (no ripple), the alphas move
        // continuously, at most two overlap, and each band is alone at its own centre.
        let k = ToolShadowModel.bandScale
        var previous: [Double]?
        for s in stride(from: 0.0, through: 400, by: 0.5) {
            let m = (0..<low.centres.count).map { ToolShadowModel.mask($0, at: s, centres: low.centres) }
            #expect(abs((1 - m.reduce(1) { $0 * (1 - $1) }) - k) < 1e-12, "s \(s)")
            #expect(m.filter { $0 > 0 }.count <= 2)
            if let p = previous { #expect(zip(m, p).allSatisfy { abs($0 - $1) < 0.02 }) }
            previous = m
        }
        for (i, c) in low.centres.enumerated() {
            #expect((0..<low.centres.count).allSatisfy { abs(ToolShadowModel.mask($0, at: c, centres: low.centres) - ($0 == i ? k : 0)) < 1e-12 })
        }
        let length = ToolShadowModel.visibleLength(altitude: 0.8, zOffset: 0.1)
        #expect(ToolShadowModel.fade(at: 0, length: length) == 1)
        #expect(abs(ToolShadowModel.fade(at: length, length: length) - 0.5) < 1e-9)
        // The tail runs further than the lead (Apple's faint end).
        #expect(ToolShadowModel.fade(at: length + 9.5 * mm, length: length) > 0.02)
        #expect(ToolShadowModel.fade(at: length + ToolShadowModel.fadeOut * mm, length: length) == 0)
        #expect(ToolShadowModel.fade(at: length - ToolShadowModel.fadeIn * mm, length: length) == 1)
        // Falling all the way, never flat in between: no grey level lingers at the half point.
        var last = 1.0
        for s in stride(from: length - ToolShadowModel.fadeIn * mm + 1, to: length + ToolShadowModel.fadeOut * mm - 1, by: 1) {
            let f = ToolShadowModel.fade(at: s, length: length)
            #expect(f < last, "s \(s)")
            last = f
        }
        let slope = (ToolShadowModel.fade(at: length - 2, length: length) - ToolShadowModel.fade(at: length + 2, length: length)) / 4
        #expect(abs(slope - 1.5 / ((ToolShadowModel.fadeIn + ToolShadowModel.fadeOut) * mm)) < 1e-4)
    }

    // MARK: Distinguishable on all rotations

    static let writingTools: [ToolShadowTool] = [.ballPen, .fountainPen, .brushPen, .pencil, .highlighter, .tape, .laser, .stylus]

    /// The shadow's width (mm) across x (mm along the shadow from the tip).
    func width(_ path: CGPath, at x: Double) -> Double {
        let ys = stride(from: -9.0, through: 9.0, by: 0.05).filter { path.contains(p(x, $0)) }
        guard let lo = ys.first, let hi = ys.last else { return 0 }
        return hi - lo
    }

    /// Each tool's one feature that survives every roll, at writing tilts (widths measured on the old models fail most
    /// of these).
    @Test(arguments: [0.4, 0.6, 0.8])
    func everyToolKeepsItsFeatureAtEveryRoll(altitude: Double) {
        let c = cos(altitude)
        for degrees in stride(from: 0.0, to: 360, by: 15) {
            let roll = degrees * .pi / 180
            func w(_ tool: ToolShadowTool, _ u: Double) -> Double { width(ToolShadowModel.outline(tool, altitude: altitude, roll: roll), at: u * c) }
            let at = "alt \(altitude) roll \(degrees)"
            // Ball pen: a slim needle (under 2.6 mm wide) stepping onto a grip twice as wide.
            #expect(w(.ballPen, 4) < 2.6 && w(.ballPen, 11) > 2 * w(.ballPen, 4), "\(at)")
            // Fountain pen: the cap-thread ring is wider than the grip section's waist by more than 2.5 mm.
            #expect(w(.fountainPen, 24.2) - w(.fountainPen, 17) > 2.5, "\(at)")
            // Brush pen: the bristles' belly is wider than the pinch behind it.
            #expect(w(.brushPen, 8) - w(.brushPen, 14.5) > 0.8, "\(at)")
            // Pencil: one straight cone, about twice as wide at 2u as at u, from a fine point.
            #expect(w(.pencil, 1) < 1.4 && abs(w(.pencil, 16) / w(.pencil, 8) - 2) < 0.35, "\(at)")
            // Highlighter: the fattest body (over 8.2 mm at every roll).
            #expect(w(.highlighter, 22) > 8.2, "\(at)")
            // Tape: a square front, wide from its very first millimetre.
            #expect(w(.tape, 0.5) > 5.5, "\(at)")
            // Laser: the dome is narrower than the bezel ring right behind it.
            #expect(w(.laser, 6.2) - w(.laser, 1.5) > 2, "\(at)")
            // Stylus: a blunt round nub (over 2 mm wide at once), swelling without a step.
            #expect(w(.stylus, 0.3) > 2 && w(.stylus, 0.3) < 4.5, "\(at)")
        }
    }

    /// No two tools share a profile: for every pair, at every pair of rolls, their widths differ by over a millimetre
    /// somewhere in the first 30 mm of the shadow (#104's ball pen and stylus differed by 0.4 to 0.6 mm).
    @Test(arguments: [0.3, 0.8, 1.2])
    func noTwoToolsLookAlike(altitude: Double) {
        let c = cos(altitude)
        // Including what a flat part casts ahead of the tip (a chisel or a nib standing on its edge).
        let stations = [-2.5, -1.5, -0.5] + [0.5, 1.5, 3, 4.5, 6, 8, 10, 12, 14.5, 17, 20, 24, 28].map { $0 * c }
        let rolls = stride(from: 0.0, to: 360, by: 30).map { $0 * .pi / 180 }
        var profiles: [ToolShadowTool: [[Double]]] = [:]
        for t in Self.writingTools {
            profiles[t] = rolls.map { r in let o = ToolShadowModel.outline(t, altitude: altitude, roll: r); return stations.map { width(o, at: $0) } }
        }
        var report: [(Double, String)] = []
        for (i, a) in Self.writingTools.enumerated() {
            for b in Self.writingTools[(i + 1)...] {
                var closest = Double.infinity
                for pa in profiles[a]! { for pb in profiles[b]! { closest = min(closest, zip(pa, pb).map { abs($0 - $1) }.max()!) } }
                report.append((closest, "\(a)~\(b)"))
                #expect(closest > 1.0, "\(a) and \(b) at altitude \(altitude): closest profiles differ by \(closest) mm")
            }
        }
        print("closest pairs at altitude \(altitude):", report.sorted { $0.0 < $1.0 }.prefix(4).map { "\($0.1) \(String(format: "%.2f", $0.0))" })
    }
    /// An eraser's end is a flat,
    /// round, thick rubber cylinder, so its shadow starts with the end disk seen at the tilt (a half ellipse R sin(altitude)
    /// deep, as wide as the rubber) and runs on as an even bar; no wedge, no taper, no thin block. The hover point lies
    /// inside the round end, as in Apple's eraser.
    @Test func eraserEndIsFlatRoundAndThick() {
        for (tool, r) in [(ToolShadowTool.eraser, 4.1), (.eraserStroke, 4.1), (.eraserPrecision, 1.4)] {
            #expect(!tool.turnsWithRoll, "\(tool)")
            // Precision's thin rod lies under its holder's shadow once the Pencil stands steeper than about 60 degrees.
            for degrees in tool == .eraserPrecision ? [15.0, 30, 45, 55] : [15.0, 30, 45, 60, 75] {
                let a = degrees * .pi / 180
                let path = ToolShadowModel.outline(tool, altitude: a, roll: 0)
                let b = path.boundingBoxOfPath
                let depth = r * sin(a)   // the end disk's half ellipse along the shadow
                let start = Double(b.minX) / mm
                #expect(start < 0 && start > -depth - 0.05, "\(tool) \(degrees): starts at \(start) mm")
                // Round: the outline's half width at fractions of the end's depth follows the ellipse (a wedge or a
                // flat block would be narrower or wider near the start).
                for (f, share) in [(0.25, 0.66), (0.5, 0.87), (1.0, 1.0)] {
                    let x = start + depth * f
                    let inside = r * share * 0.93, outside = r * share * 1.07 + 0.05
                    #expect(path.contains(p(x, inside)) && path.contains(p(x, -inside)), "\(tool) \(degrees) f \(f): too thin")
                    #expect(!path.contains(p(x, outside)) && !path.contains(p(x, -outside)), "\(tool) \(degrees) f \(f): too wide")
                }
                // The hover point is inside the round end.
                #expect(path.contains(p(0, 0)), "\(tool) \(degrees)")
            }
            // Thick and even along the rubber: as wide as the rubber all the way to its ferrule.
            let path = ToolShadowModel.outline(tool, altitude: .pi / 4, roll: 0)
            let along = tool == .eraserPrecision ? [2.0, 3.5] : [3.0, 6.0]
            for x in along {
                #expect(path.contains(p(x, r - 0.1)) && !path.contains(p(x, r + 0.1)), "\(tool) at \(x) mm")
            }
        }
    }
    /// A writing hand turns the Pencil, so the contact shadow rebuilds its outline now and then (every 1.5 degrees of
    /// tilt, `ToolShadowLayer.contactAltitudeStep`). The rebuild is on the main thread: it must stay far below a frame.
    /// Measured in this thread's CPU time, not wall time: in a parallel `swift test` on a loaded Mac the thread
    /// waits for a core, and wall time once read 76 s for this test while the work itself is unchanged.
    @Test func outlineRebuildIsCheap() {
        var worst = 0.0
        for tool in ToolShadowTool.allCases {
            var n = 0
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            for k in 0..<40 {
                let a = 0.5 + Double(k) * 0.02
                n += ToolShadowModel.outline(tool, altitude: a, roll: Double(k) * 0.05).boundingBoxOfPath.isEmpty ? 0 : 1
                _ = ToolShadowModel.bands(altitude: a, zOffset: 0)
            }
            let ms = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6 / 40
            worst = max(worst, ms)
            print("[shadow] outline+bands \(tool) \(String(format: "%.3f", ms)) ms")
            #expect(n == 40)
        }
        #expect(worst < 4, "worst \(worst) ms")
    }
}
