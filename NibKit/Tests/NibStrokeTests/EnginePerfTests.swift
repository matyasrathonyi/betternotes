import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import NibStroke

/// Host measurements for data budgets: resident bytes per point
/// and the CPU part of one eraser move on a dense page. Numbers are printed with a `[budget]`
/// prefix; the assertions are generous ceilings so timing noise never fails a run. Debug builds on the
/// Mac, so read them as relative numbers, not device timings.
@Suite(.serialized) struct EnginePerfTests {
    /// A dense page as the budgets define it: 500 handwritten "words" of 120 samples, about 60k points,
    /// in 100 rows of 5 (the layout of `EngineInkTests.decodeA500StrokePage`).
    static func densePage(strokes: Int = 500, seed: UInt64 = 17) -> [EngineStroke] {
        var g = SyntheticInk.Generator(seed: seed)
        return (0..<strokes).map { i in
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.6))
            var x = 30 + Double(i % 5) * 110, y = 30 + Double(i / 5) * 7.5
            var samples: [InkSample] = []
            for k in 0..<120 {
                x += 0.2 + 0.7 * g.next(); y += sin(Double(k) / 5) * 0.4
                samples.append(InkSample(x: x, y: y, t: Double(k) / 240, force: 1))
            }
            b.add(samples)
            return b.finish()!
        }
    }

    /// The eraser crossing about 20 words (rows 20 to 40 of the dense page), as 120 Hz events of two
    /// coalesced samples 1.5 pt apart; each event's eraser runs from the previous event's last point.
    static func eraserEvents(from a: CGPoint = CGPoint(x: 40, y: 180), to b: CGPoint = CGPoint(x: 580, y: 330)) -> [[CGPoint]] {
        let n = Int((hypot(b.x - a.x, b.y - a.y) / 1.5).rounded())
        let pts = (0...n).map { i in
            let f = Double(i) / Double(n)
            return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        }
        var events: [[CGPoint]] = [[pts[0]]]
        var i = 1
        while i < pts.count {
            events.append(Array(pts[max(i - 1, 0)...min(i + 1, pts.count - 1)]))
            i += 2
        }
        return events
    }

    static func residentBytes() -> Int {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Int(s.size_in_use)
    }

    struct Timing { var mean: Double; var max: Double; var p99: Double }

    static func timing(_ samples: [Double]) -> Timing {
        let s = samples.sorted()
        return Timing(mean: s.reduce(0, +) / Double(max(s.count, 1)), max: s.last ?? 0,
                      p99: s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.99))])
    }

    // MARK: - Memory

    /// The heap the strokes of a dense page add, per point. The heap statistics sum
    /// the whole process, and Swift Testing runs other suites in parallel in this process (`.serialized`
    /// orders only this suite), so the measurement runs in an exit test: a child process that runs only this
    /// body. The limit (80 B per point) is unchanged.
    struct BytesPerPoint {
        var perPoint: Double
        var segmentsDiscarded: Bool
        var line: String
    }

    static func measureBytesPerPoint() -> BytesPerPoint {
        let page = Self.densePage()
        let points = page.reduce(0) { $0 + $1.points.count }
        // Rebuild the page from plain arrays and count the heap the strokes add.
        let raw = page.map { $0.points.map { $0 } }
        let before = Self.residentBytes()
        var strokes = raw.map { EngineStroke(tool: .ballPen, color: .inkBlack, width: 0.6, points: $0) }
        let strokesOnly = Self.residentBytes() - before
        // The points arrays themselves (shared with `raw` until here): what the stroke store holds.
        let pointBytes = points * MemoryLayout<StrokePoint>.stride
        for s in strokes { _ = s.segments }
        let withSegments = Self.residentBytes() - before
        let segmentCount = strokes.reduce(0) { $0 + $1.segments.count }
        let perPoint = Double(pointBytes + strokesOnly) / Double(points)
        let perPointSegments = Double(pointBytes + withSegments) / Double(points)
        let line = String(format: "[budget] B6 EngineStroke resident: %d strokes, %d points: points %.1f B/pt (StrokePoint %d B), headers and caches %.1f B/pt, total %.1f B/pt; with fitted segments (%d, %d B each) %.1f B/pt. Rule 18 target 16 B/pt: gap %.1fx (%.1fx with segments)",
                          strokes.count, points, Double(pointBytes) / Double(points), MemoryLayout<StrokePoint>.stride,
                          Double(strokesOnly) / Double(points), perPoint, segmentCount, MemoryLayout<QuadSegment>.stride,
                          perPointSegments, perPoint / 16, perPointSegments / 16)
        strokes.forEach { $0.discardSegments() }
        let discarded = strokes.allSatisfy { !$0.holdsSegments }
        strokes.removeAll()
        _ = raw.count
        return BytesPerPoint(perPoint: perPoint, segmentsDiscarded: discarded, line: line)
    }

    @Test func bytesPerPointResident() async {
        #if os(macOS)
        // The child reports and exits normally; this process checks the numbers, so a failure shows them.
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let m = EnginePerfTests.measureBytesPerPoint()
            print(m.line)
            print("[t8] perPoint \(m.perPoint) discarded \(m.segmentsDiscarded)")
            fflush(nil)
        }
        guard let result else { return }   // the child crashed: recorded above
        let out = String(decoding: result.standardOutputContent, as: UTF8.self)
        for line in out.split(separator: "\n") where line.hasPrefix("[budget]") { print(line + " (exit test)") }
        let fields = out.split(separator: "\n").first { $0.hasPrefix("[t8] perPoint ") }?.split(separator: " ")
        let perPoint = fields.flatMap { $0.count == 5 ? Double($0[2]) : nil }
        #expect(perPoint != nil, "the exit test printed no measurement: \(out)")
        #expect((perPoint ?? .infinity) < 80, "B6: \(perPoint ?? .nan) B per point")
        #expect(fields?.last == "true", "fitted segments not discarded")
        #else
        // Exit tests need a host that can start processes (macOS here). Elsewhere the measurement runs in this
        // process and other suites running at the same time can move it.
        let m = Self.measureBytesPerPoint()
        print(m.line)
        #expect(m.segmentsDiscarded)
        #expect(m.perPoint < 80)
        #endif
    }

    // MARK: - Cached derived data

    @Test func derivedDataIsCachedNotRecomputed() {
        let page = Self.densePage(strokes: 100)
        let clock = ContinuousClock()
        var sink = 0.0
        let tFit = clock.measure { for s in page { sink += Double(s.segments.count) } }
        let tBounds = clock.measure { for _ in 0..<50 { for s in page { sink += s.bounds.width } } }
        let tSegments = clock.measure { for _ in 0..<50 { for s in page { sink += Double(s.segments.count) } } }
        print(String(format: "[budget] first fit of 100 strokes (%d points) %.3f ms; cached access, 100 strokes x 50: bounds %.3f ms, segments %.3f ms (%.0f)",
                     page.reduce(0) { $0 + $1.points.count }, ms(tFit), ms(tBounds), ms(tSegments), sink))
        #expect(ms(tBounds) < 50 && ms(tSegments) < 200)
    }

    // MARK: - Erase move (CPU part)

    /// The eraser path as the host did it before the session (every stroke's bounds each move, then
    /// exact geometry on those whose bounds meet the eraser), for comparison. The partial eraser masks
    /// (`StrokeErasing.mask`), as the session's `.exact` does now; before masks, `cut`.
    static func legacyErase(_ strokes: inout [EngineStroke], _ eraser: StrokeErasing.Eraser, whole: Bool) -> Bool {
        var out: [EngineStroke] = []
        var changed = false
        let area = eraser.bounds
        for stroke in strokes {
            guard StrokeErasing.reachBounds(stroke).intersects(area) else { out.append(stroke); continue }
            if whole {
                if StrokeErasing.touches(stroke, eraser: eraser) { changed = true } else { out.append(stroke) }
            } else if let pieces = StrokeErasing.mask(stroke, eraser: eraser) {
                changed = true
                out += pieces
            } else {
                out.append(stroke)
            }
        }
        if changed { strokes = out }
        return changed
    }

    @Test(arguments: [false, true]) func eraseMoveOnADensePage(whole: Bool) {
        let page = Self.densePage()
        let events = Self.eraserEvents()
        let radius = 8.0
        let clock = ContinuousClock()

        var legacy = page
        var last: CGPoint?
        var tLegacy: [Double] = []
        for ev in events {
            let e = StrokeErasing.Eraser(points: (last.map { [$0] } ?? []) + ev, radius: radius)
            last = ev.last
            tLegacy.append(ms(clock.measure { _ = Self.legacyErase(&legacy, e, whole: whole) }))
        }

        var tBuild = 0.0
        var session = StrokeErasing.Session([])
        tBuild = ms(clock.measure { session = StrokeErasing.Session(page) })
        // The host keeps a second reference to the list (the slot and the ink layer), so every change
        // copies it once: measured too.
        var shown = session.strokes
        last = nil
        var tSession: [Double] = []
        var changes = 0
        for ev in events {
            let e = StrokeErasing.Eraser(points: (last.map { [$0] } ?? []) + ev, radius: radius)
            last = ev.last
            tSession.append(ms(clock.measure {
                if session.erase(e, wholeStrokes: whole) != nil { changes += 1; shown = session.strokes }
            }))
        }
        _ = shown.count
        let a = Self.timing(tLegacy), b = Self.timing(tSession)
        print(String(format: "[budget] B12 erase move (%@), %d events on %d strokes: legacy mean %.3f p99 %.3f max %.3f ms; session mean %.3f p99 %.3f max %.3f ms (grid build %.3f ms once, %d changing moves)",
                     whole ? "stroke eraser" : "partial eraser", events.count, page.count,
                     a.mean, a.p99, a.max, b.mean, b.p99, b.max, tBuild, changes))
        // Same result as the brute force path.
        #expect(session.strokes == legacy)
        #expect(changes > 0)
        #expect(b.mean < 20, "erase move mean \(b.mean) ms")
        guard !whole else { return }
        // The Standard Eraser (touched node-to-node segments) over the same events.
        var segments = StrokeErasing.Session(page)
        last = nil
        var tSegments: [Double] = []
        for ev in events {
            let e = StrokeErasing.Eraser(points: (last.map { [$0] } ?? []) + ev, radius: radius)
            last = ev.last
            tSegments.append(ms(clock.measure { if segments.erase(e, mode: .segments) != nil { shown = segments.strokes } }))
        }
        let c = Self.timing(tSegments)
        print(String(format: "[budget] B12 erase move (standard eraser, segments), %d events on %d strokes: mean %.3f p99 %.3f max %.3f ms",
                     events.count, page.count, c.mean, c.p99, c.max))
        #expect(c.mean < 20, "segments erase move mean \(c.mean) ms")
    }

    /// The session agrees with the brute force loop on random erasers over a random page, in both
    /// modes, including keys running out (many cuts of one stroke) and strokes far off the page.
    @Test func sessionMatchesBruteForce() {
        var g = SyntheticInk.Generator(seed: 5)
        var page = Self.densePage(strokes: 60, seed: 3)
        // A long stroke across the whole page and one far away (the grid's wide list).
        let long = (0...400).map { i in StrokePoint(x: 10 + Double(i) * 1.5, y: 100 + Double(i) * 1.6, t: Double(i) / 240, r: 0.3) }
        page.append(EngineStroke(tool: .ballPen, color: .inkBlack, width: 0.6, points: long))
        page.append(EngineStroke(tool: .ballPen, color: .inkBlack, width: 0.6, points: long,
                                 transform: CGAffineTransform(translationX: 1e7, y: -1e7)))
        for whole in [false, true] {
            var brute = page
            var session = StrokeErasing.Session(page, cellSize: 32)
            for _ in 0..<300 {
                let c = CGPoint(x: 20 + g.next() * 600, y: 20 + g.next() * 160)
                let d = CGPoint(x: c.x + (g.next() - 0.5) * 30, y: c.y + (g.next() - 0.5) * 30)
                let e = StrokeErasing.Eraser(points: [c, d], radius: 0.5 + g.next() * 6)
                let changed = Self.legacyErase(&brute, e, whole: whole)
                let change = session.erase(e, wholeStrokes: whole)
                #expect((change != nil) == changed)
                if let change {
                    #expect(!change.dirty.isNull)
                    #expect(change.splices.map(\.index) == change.splices.map(\.index).sorted())
                }
            }
            #expect(session.strokes == brute, "whole \(whole)")
        }
    }

    @Test func gridQueriesReturnEachKeyOnceInOrder() {
        var grid = StrokeGrid(cellSize: 10)
        grid.insert(7, bounds: CGRect(x: 0, y: 0, width: 25, height: 25))
        grid.insert(3, bounds: CGRect(x: 5, y: 5, width: 1, height: 1))
        grid.insert(9, bounds: CGRect(x: -1e9, y: 0, width: 2e9, height: 1))   // wide
        grid.insert(11, bounds: CGRect(x: -30, y: -30, width: 5, height: 5))   // negative cells
        var out: [Int64] = []
        grid.query(CGRect(x: 0, y: 0, width: 30, height: 30), into: &out)
        #expect(out == [3, 7, 9])
        grid.query(CGRect(x: -28, y: -28, width: 1, height: 1), into: &out)
        #expect(out == [9, 11])
        grid.remove(7, bounds: CGRect(x: 0, y: 0, width: 25, height: 25))
        grid.remove(9, bounds: CGRect(x: -1e9, y: 0, width: 2e9, height: 1))
        grid.query(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6), into: &out)
        #expect(out == [3, 11])
    }
}

func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}
