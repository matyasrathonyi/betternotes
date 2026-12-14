import CoreGraphics
import Foundation
import Testing
import NibStroke

/// The Precision eraser (`StrokeErasing.Session`, mode `.exact`) cuts exactly the swept area out of the ink, sharply
/// at its edges. Only API that builds before masks have, so these run on them too and fail there: the old cut split the centre line and took the
/// stroke's whole width wherever the eraser touched its ink, with round caps tangent to the ring.
@Suite struct PrecisionMaskTests {
    static let scale = 3.0
    static let width = 1260, height = 360   // 420 x 120 pt

    static func stroke(_ tool: EngineTool, r: Double, _ pts: [CGPoint], altitude: Double = 1.0) -> EngineStroke {
        let sp = pts.enumerated().map { i, p in
            StrokePoint(x: p.x, y: p.y, t: Double(i) / 240, r: r, force: 0.9, altitude: altitude, azimuth: 0.6)
        }
        return EngineStroke(tool: tool, color: tool == .highlighter ? HighlighterInk.yellow : .inkBlack,
                            width: 2 * r, points: sp)
    }

    /// A straight line at y 60 from x 30 to 390, every half point.
    static func line(_ tool: EngineTool, r: Double) -> EngineStroke {
        stroke(tool, r: r, (0...720).map { CGPoint(x: 30 + Double($0) * 0.5, y: 60) })
    }

    /// A zigzag of 12 legs between y 30 and 90, from x 30 to 390.
    static func zigzag(_ tool: EngineTool, r: Double) -> EngineStroke {
        var pts: [CGPoint] = []
        for leg in 0..<12 {
            for k in 0..<60 {
                let u = Double(k) / 60
                pts.append(CGPoint(x: 30 + 30 * (Double(leg) + u), y: leg % 2 == 0 ? 30 + 60 * u : 90 - 60 * u))
            }
        }
        pts.append(CGPoint(x: 390, y: 30))
        return stroke(tool, r: r, pts)
    }

    /// The page's pixels (RGBA, premultiplied for graphite) and whether each is inked, through `tool`'s CPU twin (no
    /// strokes: the bare page).
    static func render(_ strokes: [EngineStroke], tool: EngineTool) -> (rgba: [UInt8], inked: (Int) -> Bool) {
        let o = CGPoint.zero
        switch tool {
        case .highlighter:
            let b = HighlightRasterizer.factorImage(strokes, width: width, height: height, origin: o, scale: scale)
            var out = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height { for x in 0..<width {
                let p = b.pixel(x, y), i = (y * width + x) * 4
                out[i] = p.r; out[i + 1] = p.g; out[i + 2] = p.b; out[i + 3] = 255
            } }
            return (out, { i in out[i * 4] != 255 || out[i * 4 + 1] != 255 || out[i * 4 + 2] != 255 })
        case .pencil:
            var model = GraphiteModel.standard
            model.minDepositPixelsPerPoint = 0
            let out = GraphiteImage.rgba(strokes.map { (GraphiteEntry(stroke: $0).stamps, $0.color) }, width: width, height: height,
                                         origin: o, scale: scale, model: model, masks: strokes.map { $0.pageMask })
            return (out, { i in out[i * 4 + 3] != 0 })
        default:
            var b = InkBitmap(width: width, height: height)
            SDFRasterizer.draw(strokes, into: &b, origin: o, scale: scale)
            var out = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height { for x in 0..<width {
                let p = b.pixel(x, y), i = (y * width + x) * 4
                out[i] = p.r; out[i + 1] = p.g; out[i + 2] = p.b; out[i + 3] = 255
            } }
            return (out, { i in out[i * 4] != 255 || out[i * 4 + 1] != 255 || out[i * 4 + 2] != 255 })
        }
    }

    /// Erases `stroke` with the Precision eraser along `eraser` (one move per pair of points), then compares with the
    /// unerased render: pixels more than 1.5 pixels outside the swept circles (past the mask's edge ramp) that the
    /// stroke inks must be unchanged, and pixels more than 1.5 pixels inside must show no ink.
    static func check(_ stroke: EngineStroke, eraser: [CGPoint], radius: Double, label: String)
        -> (outside: Int, outsideChanged: Int, inside: Int, insideInked: Int, strokes: Int) {
        var session = StrokeErasing.Session([stroke])
        for i in 1..<eraser.count {
            _ = session.erase(StrokeErasing.Eraser(points: [eraser[i - 1], eraser[i]], radius: radius), mode: .exact)
        }
        let whole = StrokeErasing.Eraser(points: eraser, radius: radius)
        let before = render([stroke], tool: stroke.tool), after = render(session.strokes, tool: stroke.tool)
        let margin = 1.5 / scale
        var outside = 0, outsideChanged = 0, inside = 0, insideInked = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let d = whole.distance(to: CGPoint(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale))
                if d > radius + margin, before.inked(i) {
                    outside += 1
                    if before.rgba[i * 4 ..< i * 4 + 4] != after.rgba[i * 4 ..< i * 4 + 4] { outsideChanged += 1 }
                }
                if d < radius - margin, before.inked(i) {
                    inside += 1
                    if !session.strokes.isEmpty, after.inked(i) { insideInked += 1 }
                }
            }
        }
        print("[precision] \(label): \(outsideChanged) of \(outside) ink pixels outside the eraser changed, "
              + "\(insideInked) of \(inside) inside still inked, \(session.strokes.count) stroke(s) left")
        return (outside, outsideChanged, inside, insideInked, session.strokes.count)
    }

    /// A shallow graze along the line's top edge (the eraser dips into the top quarter of the pens' ink, to the centre
    /// line of the pencil's, whose graphite lies well inside its radius): only the grazed edge goes, the rest of the
    /// stroke's width stays pixel for pixel.
    @Test(arguments: [(EngineTool.ballPen, 2.0), (.highlighter, 8.0), (.pencil, 2.0)])
    func aGrazeTakesOnlyTheGrazedEdge(_ tool: EngineTool, _ r: Double) {
        let R = 12.0
        let y = 60 - r - R + (tool == .pencil ? r : r / 2)
        let graze = (0...40).map { CGPoint(x: 120 + Double($0) * 4, y: y) }
        let c = Self.check(Self.line(tool, r: r), eraser: graze, radius: R, label: "graze \(tool)")
        #expect(c.outside > 500 && c.inside > 50)
        #expect(c.outsideChanged == 0, "\(tool): \(c.outsideChanged) ink pixels outside the eraser changed")
        #expect(c.insideInked == 0)
        #expect(c.strokes == 1)
    }

    /// A pass straight down through a zigzag: the ink is cut at the circle's edge, nothing outside it goes (the old cut
    /// left round caps tangent to the ring and lost the ink between them and the ring).
    @Test(arguments: [(EngineTool.ballPen, 2.0), (.highlighter, 8.0), (.pencil, 2.0)])
    func aPassCutsTheZigzagAtTheCircle(_ tool: EngineTool, _ r: Double) {
        let pass = (0...30).map { CGPoint(x: 200 + 2 * sin(Double($0) / 4), y: Double($0) * 4) }
        let c = Self.check(Self.zigzag(tool, r: r), eraser: pass, radius: 10, label: "zigzag \(tool)")
        #expect(c.outside > 2000 && c.inside > 200)
        #expect(c.outsideChanged == 0, "\(tool): \(c.outsideChanged) ink pixels outside the eraser changed")
        #expect(c.insideInked == 0)
    }

    /// A pencil tilted to 20 degrees (below `GraphiteModel.tiltOn`) lays graphite far past its radius along the azimuth:
    /// a short dab erased along its centre keeps the graphite beside it (it was deleted whole), and
    /// one tap on a line leaves its far tip alone (the first mask's box cut it off).
    @Test func aTiltedPencilKeepsTheGraphiteTheEraserMissed() {
        let tilt = 0.35
        let dab = Self.stroke(.pencil, r: 2, (0...12).map { CGPoint(x: 200 + Double($0) * 0.5, y: 50) }, altitude: tilt)
        let along = (0...7).map { CGPoint(x: 196 + Double($0) * 2, y: 50) }
        let d = Self.check(dab, eraser: along, radius: 4, label: "tilted dab")
        #expect(d.strokes == 1, "the dab was deleted with graphite outside the eraser")
        #expect(d.outside > 100 && d.outsideChanged == 0 && d.insideInked == 0)
        let line = Self.stroke(.pencil, r: 2, (0...540).map { CGPoint(x: 30 + Double($0) * 0.5, y: 40) }, altitude: tilt)
        let tap = Self.check(line, eraser: [CGPoint(x: 200, y: 40), CGPoint(x: 200.5, y: 40)], radius: 3, label: "tilted tap")
        #expect(tap.strokes == 1 && tap.outside > 2000)
        #expect(tap.outsideChanged == 0 && tap.insideInked == 0)
    }

    /// An eraser inside a hole the Precision eraser left touches only ink it reaches (the stroke eraser and the next
    /// Precision pass ask this): a highlighter's ink beside the hole used to count from up to its diameter away.
    @Test func anEraserInsideAHoleTouchesOnlyInkItReaches() {
        var s = Self.line(.highlighter, r: 12)
        let hole = CGPath(ellipseIn: CGRect(x: 180, y: 40, width: 40, height: 40), transform: nil)   // radius 20 at (200, 60)
        s.mask = InkMaskPath(CGPath(rect: CGRect(x: 0, y: 0, width: 420, height: 120), transform: nil).subtracting(hole))
        let inside = StrokeErasing.Eraser(points: [CGPoint(x: 200, y: 50), CGPoint(x: 200, y: 70)], radius: 5)
        let edge = StrokeErasing.Eraser(points: [CGPoint(x: 212, y: 50), CGPoint(x: 212, y: 70)], radius: 9)
        #expect(!StrokeErasing.touches(s, eraser: inside), "an eraser 15 pt from the ink that shows touched it")
        #expect(StrokeErasing.touches(s, eraser: edge))
    }

    /// An eraser over all of a stroke deletes it (decision 4), and a pass over ink it already hid changes nothing.
    @Test func aFullCoverDeletesAndHiddenInkIsNotTouchedAgain() throws {
        var s = StrokeErasing.Session([Self.line(.ballPen, r: 2)])
        let cover = StrokeErasing.Eraser(points: [CGPoint(x: 20, y: 60), CGPoint(x: 400, y: 60)], radius: 12)
        let erased = s.erase(cover, mode: .exact)
        let change = try #require(erased)
        #expect(change.splices.count == 1 && change.splices[0].pieces.isEmpty && s.strokes.isEmpty)
        var t = StrokeErasing.Session([Self.line(.ballPen, r: 2)])
        let pass = StrokeErasing.Eraser(points: [CGPoint(x: 200, y: 20), CGPoint(x: 200, y: 100)], radius: 10)
        let firstPass = t.erase(pass, mode: .exact)
        let first = try #require(firstPass)
        #expect(first.splices.count == 1 && first.splices[0].pieces.count == 1 && t.strokes.count == 1)
        let again = t.erase(pass, mode: .exact)
        #expect(again == nil)
        // The stroke keeps every point; what is hidden is the mask's business.
        #expect(t.strokes[0].points.count == 721)
    }
}
