import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

/// Quantise once: every stroke maker puts its points on the ink file's
/// grid before anything fits them, so the stroke drawn while writing, the stroke after a save and reload, and the
/// stroke after any edit are fitted from identical Doubles: zero difference in points and in `QuadFitter` pieces.
///
/// The "file" here is the grid's integers (`fileRoundTrip`): each value to its `InkGrid` units and back, the transform
/// baked into the points, the mask through the transform onto the 0.01 pt grid. That is what the `.nibink` codec
/// stores; the codec's own round trip is tested with it. Only APIs that existed before the snap are used here, so the
/// same file runs on the old code (where it fails: the live stroke's points are off the grid).
@Suite struct InkGridSnapTests {
    // MARK: Input

    /// Pencil-like input: a cursive line with force, tilt, azimuth and roll that change along it, 240 Hz with uneven
    /// steps and the odd repeated timestamp, delivered in frames of 1 to 4 samples with up to 2 predicted samples,
    /// and late force and angle updates 2 to 4 frames after their sample (UIKit sends them 24 to 39 ms later).
    struct Frame {
        var samples: [InkSample]
        var index: [Int?]
        var predicted: [InkSample]
        var updates: [(index: Int, force: Double?, altitude: Double?, azimuth: Double?)]
    }

    static func frames(seed: UInt64, duration: Double = 1.4, x0: Double = 61.37, y0: Double = 143.21,
                       finger: Bool = false) -> [Frame] {
        var g = SyntheticInk.Generator(seed: seed)
        let n = Int(duration * 240)
        var samples: [InkSample] = []
        var t = 412.123456789
        for i in 0...n {
            let u = Double(i) / Double(n)
            let a = 2 * .pi * 5 * u
            let x = x0 + 230 * u + 9 * sin(a) + (g.next() - 0.5) * 0.08
            let y = y0 - 11 * (1 - cos(a)) + 3 * sin(0.7 * a) + (g.next() - 0.5) * 0.08
            t += g.next() < 0.04 ? 0 : (1.0 / 240) * (0.85 + 0.3 * g.next())
            if finger {
                samples.append(InkSample(x: x, y: y, t: t))
            } else {
                samples.append(InkSample(x: x, y: y, t: t, force: 0.15 + 2.2 * (0.5 + 0.5 * sin(3 * a + 0.4)) * (0.9 + 0.2 * g.next()),
                                         altitude: 0.62 + 0.55 * u + 0.01 * g.next(), azimuth: -2.9 + 5.7 * u + 0.02 * g.next(),
                                         roll: 0.3 + 1.1 * u))
            }
        }
        var out: [Frame] = []
        var i = 0, est = 0
        var pending: [(due: Int, index: Int, force: Double, altitude: Double, azimuth: Double)] = []
        while i < samples.count {
            let k = min(samples.count - i, 1 + Int(g.next() * 4))
            let batch = Array(samples[i..<(i + k)])
            var index: [Int?] = []
            for s in batch {
                index.append(finger ? nil : est)
                if !finger { pending.append((out.count + 2 + Int(g.next() * 3), est, s.force * (1.1 + 0.3 * g.next()), s.altitude + 0.02, s.azimuth - 0.01)) }
                est += 1
            }
            i += k
            var predicted: [InkSample] = []
            if i < samples.count, g.next() < 0.6 {
                let last = batch[batch.count - 1], prev = samples[max(i - 2, 0)]
                for j in 1...(g.next() < 0.5 ? 1 : 2) {
                    var p = last
                    p.x += (last.x - prev.x) * Double(j) * 1.3; p.y += (last.y - prev.y) * Double(j) * 1.3
                    p.t += Double(j) / 240
                    predicted.append(p)
                }
            }
            let due = pending.filter { $0.due <= out.count }
            pending.removeAll { $0.due <= out.count }
            out.append(Frame(samples: batch, index: index, predicted: predicted,
                             updates: due.map { ($0.index, $0.force, $0.altitude, $0.azimuth) }))
        }
        return out
    }

    // MARK: Styles (the app's: InkEngine.style and InkEngine.tuning)

    static func tuning(_ tool: EngineTool) -> StrokeBuilder.FilterTuning {
        switch tool {
        case .ballPen: return .tunedBallPen(pageWidth: 612)
        case .fountainPen: return .tunedFountainPen(pageWidth: 612)
        case .brushPen: return .tunedBrushPen(pageWidth: 612)
        case .highlighter, .pencil: return .standard
        }
    }

    static let ink = InkColor(r: 0.12, g: 0.11, b: 0.4)

    static func style(_ tool: EngineTool, dash: StrokeDash? = nil, flatness: Double? = nil, roll: Bool = false,
                      stabilization: Double = 0) -> StrokeStyle {
        var s: StrokeStyle
        switch tool {
        case .ballPen:
            s = StrokeStyle(tool: .ballPen, color: ink, width: 1.37, stabilization: stabilization)
        case .fountainPen, .brushPen:
            s = StrokeStyle(tool: tool, color: ink, width: tool == .fountainPen ? 2.13 : 2.71, stabilization: stabilization,
                            feel: InkFeel(tipFlatness: flatness ?? (tool == .fountainPen ? 1.0 / 3 : 0)),
                            followsRoll: roll)
        case .highlighter:
            s = StrokeStyle(tool: .highlighter, color: ink, width: 9.17, stabilization: stabilization)
        case .pencil:
            s = StrokeStyle(tool: .pencil, color: ink, width: 2.93, stabilization: 0)
        }
        s.dash = dash
        return s
    }

    /// A stroke drawn as the app draws it: what the live layer shows at the lift (frozen pieces and the open tail's
    /// fit, no prediction) and the finished stroke. The pencil's live graphite (fed as `InkSurfaceInk` feeds it) is
    /// checked against the finished stroke's.
    struct Drawn {
        var stroke: EngineStroke
        var live: [QuadSegment]
        var graphiteLiftMatches: Bool?
    }

    static func draw(_ style: StrokeStyle, frames: [Frame], screenScale: Double? = nil) -> Drawn? {
        var t = tuning(style.tool)
        if let screenScale { t.screenScale = screenScale }
        var b = StrokeBuilder(style: style, tuning: t)
        var tail = QuadFitter.Tail()
        var graphite = style.tool == .pencil ? GraphiteLive(width: style.width, pageWidth: 612) : nil
        var settledTail: [StrokePoint] = []
        func feedGraphite() {
            guard graphite != nil else { return }
            let pts = b.livePoints(includePrediction: false)
            let settled = min(max(0, b.body.count - b.settleCount), pts.count)
            settledTail = Array(pts[settled...])
            graphite!.update(body: b.body, settleCount: b.settleCount, tail: settledTail + b.predicted)
        }
        for f in frames {
            b.add(f.samples, estimationIndex: f.index)
            for u in f.updates { b.update(estimationIndex: u.index, force: u.force, altitude: u.altitude, azimuth: u.azimuth) }
            if !f.predicted.isEmpty { b.setPredicted(f.predicted) }
            feedGraphite()
        }
        b.dropPrediction()
        feedGraphite()
        graphite?.setPreview(tail: settledTail)
        b.liveTail(into: &tail, includePrediction: false)
        var open: [QuadSegment] = []
        tail.fit(into: &open)
        guard let stroke = b.finish() else { return nil }
        return Drawn(stroke: stroke, live: b.frozenSegments + open, graphiteLiftMatches: graphite.map { $0.finish(stroke).liftMatches })
    }

    // MARK: The file

    /// What a stroke reads back as from the ink file: every value through its grid integer (position, radius, time,
    /// PencilKit's pose steps, the u16 nib ratio), the pose channels the tool does not keep at their defaults (the
    /// azimuth kept for any flat nib, which holds its angle), the transform baked into the points, and the mask in
    /// page space on the 0.01 pt grid. The width is derived from the radii as `EngineInk.decode` derives it (the file
    /// has no width field): twice the median radius.
    static func fileRoundTrip(_ e: EngineStroke) -> EngineStroke {
        let G = InkGrid.self
        let nib = e.nibRatio < 1 ? G.nibRatioValue(G.nibRatioUnits(e.nibRatio)) : 1
        var keep = G.pose(for: e.tool)
        if nib < 1 { keep.azimuth = true }
        let pts = e.pagePoints.map { p in
            StrokePoint(x: G.positionValue(G.positionUnits(p.x)), y: G.positionValue(G.positionUnits(p.y)),
                        t: G.timeValue(G.timeUnits(p.t)), r: G.positionValue(G.radiusUnits(p.r)),
                        force: keep.force ? G.forceValue(G.forceUnits(p.force)) : G.defaultForce,
                        altitude: keep.altitude ? G.altitudeValue(G.altitudeUnits(p.altitude)) : G.defaultAltitude,
                        azimuth: keep.azimuth ? G.azimuthValue(G.azimuthUnits(p.azimuth)) : G.defaultAzimuth)
        }
        var mask: InkMaskPath?
        if let m = e.mask?.path {
            var t = e.transform
            mask = InkMaskPath(G.snapped(e.transform == .identity ? m : (m.copy(using: &t) ?? m)))
        }
        #expect(e.transform == .identity || e.dash == nil, "a moved dashed stroke stores a rescaled pattern")
        let width = pts.isEmpty ? e.width : 2 * pts.map(\.r).sorted()[pts.count / 2] / BallPen.widthFactor
        return EngineStroke(tool: e.tool, color: e.color, width: width, points: pts, nibRatio: nib, dash: e.dash,
                            mask: mask, shape: e.shape)
    }

    /// Points, nib ratio, fitted pieces and visible region identical after the file.
    static func expectIdentical(_ e: EngineStroke, _ label: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let back = fileRoundTrip(e)
        let moved = zip(e.pagePoints, back.points).filter { $0 != $1 }.count
        #expect(moved == 0, "\(label): \(moved) of \(e.points.count) points move through the file", sourceLocation: sourceLocation)
        #expect(back.nibRatio == e.nibRatio, "\(label): nib ratio", sourceLocation: sourceLocation)
        let a = e.segments, b = back.segments
        let differ = a.count != b.count ? max(a.count, b.count) : zip(a, b).filter { $0 != $1 }.count
        #expect(differ == 0, "\(label): \(differ) of \(a.count) pieces differ after the file (\(a.count) vs \(b.count))",
                sourceLocation: sourceLocation)
        #expect(back.pageMask == e.pageMask, "\(label): visible region", sourceLocation: sourceLocation)
        #expect(back.bounds == e.bounds, "\(label): bounds", sourceLocation: sourceLocation)
        if e.tool == .pencil, e.transform == .identity {
            // The graphite (its stamps follow the points, the pose and the width) is the same too. Not for a moved
            // stroke: its stamps are laid in stroke space and moved with it, the stored stroke's are laid again along its
            // baked page points (as the PKDrawing storage does today), a different walk: outside the grid's reach.
            #expect(GraphiteEntry(stroke: back).stamps == GraphiteEntry(stroke: e).stamps, "\(label): graphite",
                    sourceLocation: sourceLocation)
        }
    }

    // MARK: Builder strokes

    static let cases: [(String, StrokeStyle)] = [
        ("ball pen", style(.ballPen)),
        ("ball pen stabilized", style(.ballPen, stabilization: 0.6)),
        ("fountain pen", style(.fountainPen)),
        ("fountain pen rolled", style(.fountainPen, roll: true)),
        ("brush pen", style(.brushPen)),
        ("brush pen flat nib", style(.brushPen, flatness: 0.5)),
        ("highlighter", style(.highlighter)),
        ("pencil", style(.pencil)),
        ("ball pen dashed", style(.ballPen, dash: .dashed)),
        ("fountain pen dotted", style(.fountainPen, dash: .dotted)),
        ("ball pen dash-dotted", style(.ballPen, dash: .dashDotted)),
        ("brush pen dash-dotted", style(.brushPen, dash: .dashDotted)),
    ]

    @Test(arguments: 0..<cases.count)
    func liveStrokeIsTheStoredStroke(_ k: Int) throws {
        let (label, style) = Self.cases[k]
        for seed: UInt64 in [3, 17, 41] {
            let d = try #require(Self.draw(style, frames: Self.frames(seed: seed &+ UInt64(k) * 101)))
            let e = d.stroke
            #expect(e.points.count > 50)
            // What the live layer drew at the lift is the finished stroke (as before the snap).
            let line = QuadFitter.segments(e.pagePoints, nibRatio: e.nibRatio)
            #expect(d.live == line, "\(label) seed \(seed): live pieces against the finished stroke's")
            if let dash = e.dash { #expect(QuadDash.cut(d.live, pattern: dash) == e.segments) }
            if let m = d.graphiteLiftMatches { #expect(m, "\(label) seed \(seed): live graphite against the stored stroke's") }
            Self.expectIdentical(e, "\(label) seed \(seed)")
        }
    }

    @Test func fingerStrokes() throws {
        for tool in [EngineTool.ballPen, .brushPen, .pencil, .highlighter] {
            let d = try #require(Self.draw(Self.style(tool), frames: Self.frames(seed: 77, finger: true)))
            if let m = d.graphiteLiftMatches { #expect(m) }
            Self.expectIdentical(d.stroke, "\(tool) finger")
        }
    }

    /// Real Pencil input: a field recording (`nib.inkrec`, NIB_FIELD_RECORDING) replayed as the app feeds it (one
    /// frame per UIKit callback, predictions, late updates), each tool with the app's shaping. Prints counts only.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil))
    func fieldRecordingStrokesAreStoredStrokes() throws {
        let path = ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"]!
        let rec = try InkRecording.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        var counts: [String: Int] = [:], points = 0
        for s in rec.strokes {
            guard let tool = EngineTool(name: s.tool), !s.events.contains(where: { $0.phase == "cancelled" }) else { continue }
            var frames: [Frame] = []
            var last: Double?
            for e in s.events where e.kind != .hover {
                if last != e.handledAt || frames.isEmpty { frames.append(Frame(samples: [], index: [], predicted: [], updates: [])) }
                last = e.handledAt
                switch e.kind {
                case .sample:
                    frames[frames.count - 1].samples.append(e.sample)
                    frames[frames.count - 1].index.append(e.estimationIndex)
                case .predicted: frames[frames.count - 1].predicted.append(e.sample)
                case .update:
                    if let i = e.estimationIndex { frames[frames.count - 1].updates.append((i, e.force, e.altitude, e.azimuth)) }
                case .hover: break
                }
            }
            var style = Self.style(tool, stabilization: s.stabilization)
            if s.rgba.count == 4 { style.color = InkColor(r: s.rgba[0], g: s.rgba[1], b: s.rgba[2], a: s.rgba[3]) }
            style.width = s.width
            guard let d = Self.draw(style, frames: frames, screenScale: s.pageScale), d.stroke.points.count >= 2 else { continue }
            #expect(d.live == QuadFitter.segments(d.stroke.pagePoints, nibRatio: d.stroke.nibRatio), "\(tool): live against finished")
            if let m = d.graphiteLiftMatches { #expect(m, "\(tool): live graphite") }
            Self.expectIdentical(d.stroke, "\(tool) field stroke")
            counts[tool.name, default: 0] += 1
            points += d.stroke.points.count
        }
        print("[grid snap] field strokes through the file: \(counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")), \(points) points")
        #expect(!counts.isEmpty)
    }

    // MARK: Edits

    static func eraser(across e: EngineStroke, at u: Double, radius: Double = 3.1) -> StrokeErasing.Eraser {
        let p = e.pagePoints[Int(Double(e.points.count - 1) * u)]
        return StrokeErasing.Eraser(points: [CGPoint(x: p.x - 7.31, y: p.y - 9.17), CGPoint(x: p.x + 6.13, y: p.y + 8.71)],
                                    radius: radius)
    }

    @Test func precisionEraserMaskIsTheStoredMask() throws {
        for (label, style) in [("ball pen", Self.style(.ballPen)), ("pencil", Self.style(.pencil)),
                               ("fountain pen", Self.style(.fountainPen)), ("dashed", Self.style(.ballPen, dash: .dashed))] {
            let e = try #require(Self.draw(style, frames: Self.frames(seed: 5))).stroke
            var masked = try #require(StrokeErasing.mask(e, eraser: Self.eraser(across: e, at: 0.4))?.first)
            masked = try #require(StrokeErasing.mask(masked, eraser: Self.eraser(across: masked, at: 0.7, radius: 1.3))?.first)
            #expect(masked.mask != nil)
            Self.expectIdentical(masked, "\(label) masked")
        }
    }

    @Test func standardEraserPiecesAreStoredPieces() throws {
        for (label, style) in [("pencil", Self.style(.pencil)), ("dashed", Self.style(.ballPen, dash: .dashed)),
                               ("dotted fountain", Self.style(.fountainPen, dash: .dotted)), ("ball pen", Self.style(.ballPen))] {
            let e = try #require(Self.draw(style, frames: Self.frames(seed: 9))).stroke
            let pieces = try #require(StrokeErasing.removeSegments(e, eraser: Self.eraser(across: e, at: 0.5)))
            #expect(!pieces.isEmpty)
            for (i, p) in pieces.enumerated() { Self.expectIdentical(p, "\(label) piece \(i)") }
        }
    }

    @Test func movedRotatedAndResizedStrokesAreStoredStrokes() throws {
        let transforms: [(String, CGAffineTransform)] = [
            ("moved", CGAffineTransform(translationX: 13.3713, y: -4.20417)),
            ("rotated", CGAffineTransform(rotationAngle: 0.3141).translatedBy(x: 40.123, y: -7.77)),
            ("resized", CGAffineTransform(a: 1.234, b: 0, c: 0, d: 0.876, tx: -11.1, ty: 19.03)),
        ]
        for tool in [EngineTool.ballPen, .fountainPen, .brushPen, .highlighter, .pencil] {
            let e = try #require(Self.draw(Self.style(tool), frames: Self.frames(seed: 23))).stroke
            let masked = try #require(StrokeErasing.mask(e, eraser: Self.eraser(across: e, at: 0.5))?.first)
            for (label, t) in transforms {
                var m = e
                m.transform = t
                Self.expectIdentical(m, "\(tool) \(label)")
                var mm = masked
                mm.transform = t
                Self.expectIdentical(mm, "\(tool) \(label) masked")
            }
        }
    }

    // MARK: The grid itself

    /// Snapping a snapped value changes nothing (so reading, writing and reading again is stable), and the pencil's
    /// grain reads each pose channel in the same PencilKit bin from a snapped value as from the raw one
    /// (`PencilGrain.stored*`): the grain's inputs from pose do not change.
    @Test func snapIsStableAndKeepsThePencilsBins() {
        var g = SyntheticInk.Generator(seed: 99)
        let P = PencilGrain.self
        var off = 0
        for _ in 0..<50_000 {
            let p = StrokePoint(x: (g.next() - 0.3) * 2000, y: (g.next() - 0.3) * 3000, t: g.next() * 90, r: g.next() * 12,
                                force: g.next() * 4.3, altitude: g.next() * .pi / 2, azimuth: (g.next() - 0.5) * 4 * .pi)
            for tool in EngineTool.allCases {
                let s = InkGrid.snapped(p, tool: tool)
                if InkGrid.snapped(s, tool: tool) != s { off += 1 }
            }
            let s = InkGrid.snapped(p, tool: .pencil)
            if P.storedForce(s.force) != P.storedForce(p.force) { off += 1 }
            if P.storedAltitude(s.altitude) != P.storedAltitude(p.altitude) { off += 1 }
            if P.storedAzimuth(s.azimuth) != P.storedAzimuth(p.azimuth) { off += 1 }
            if abs(s.x - p.x) > 0.005 + 1e-9 || abs(s.y - p.y) > 0.005 + 1e-9 || abs(s.r - p.r) > 0.005 + 1e-9
                || abs(s.t - p.t) > 0.00005 + 1e-12 { off += 1 }
        }
        #expect(off == 0)
    }
}
