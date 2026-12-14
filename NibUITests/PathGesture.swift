import XCTest
import ObjectiveC

/// Real touch paths for UI tests. XCUICoordinate only drags in a straight line; shapes need
/// a finger that goes round corners, moves at a chosen speed and rests at the end. This drives
/// XCTest's own event synthesizer (`XCPointerEventPath`, `XCSynthesizedEventRecord`, the same
/// machinery `press(forDuration:thenDragTo:)` uses), so the app gets ordinary touches through
/// UIKit, PencilKit and the gesture recognisers.
///
/// Points are in the app window's coordinates (XCUIElement frames). Times are seconds from the touch.
/// The synthesizer itself takes points in the portrait screen's space whatever orientation the record
/// names (measured on the iPad Pro 11 simulator held landscape: a window point (x, y) landed at
/// (y, 834 - x)), so set `window` to the app window's frame and points are turned for landscape.
@MainActor
enum PathGesture {
    struct Step {
        var point: CGPoint
        var time: Double
    }

    /// The app window's frame (`app.windows.firstMatch.frame`); wider than tall means landscape.
    static var window: CGRect = .zero

    /// A window point in the portrait screen space the synthesizer uses (device held landscape left,
    /// so the interface is landscape right: its top edge is the screen's right edge).
    static func screenPoint(_ p: CGPoint) -> CGPoint {
        guard window.width > window.height else { return p }
        return CGPoint(x: window.height - p.y, y: p.x)
    }

    /// Touches down at the first point, rests `settle` seconds (a finger on glass does; without it the
    /// scroll view's pan takes an instant move and PencilKit draws nothing, like `press(forDuration:)`),
    /// moves through the rest (one sample every `1 / rate` s, the speed set by `duration`), rests `hold`
    /// seconds at the last point and lifts. 60 Hz: on the simulator the objects overlay's pan (Shapes
    /// tool) never began for 120 Hz paths while PencilKit drew them; 60 and 30 Hz work.
    static func draw(_ points: [CGPoint], duration: Double, hold: Double = 0, settle: Double = 0.05,
                     rate: Double = 60, orientation: UIInterfaceOrientation = .landscapeRight) throws {
        precondition(points.count >= 2)
        var lengths = [0.0]
        for i in 1..<points.count {
            lengths.append(lengths[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y))
        }
        let total = max(lengths.last!, 1)
        let n = max(2, Int(duration * rate))
        var steps: [Step] = []
        for k in 0...n {
            let d = total * Double(k) / Double(n)
            var i = 1
            while i < points.count - 1, lengths[i] < d { i += 1 }
            let seg = lengths[i] - lengths[i - 1]
            let t = seg > 0 ? (d - lengths[i - 1]) / seg : 0
            let p = CGPoint(x: points[i - 1].x + (points[i].x - points[i - 1].x) * t,
                            y: points[i - 1].y + (points[i].y - points[i - 1].y) * t)
            steps.append(Step(point: p, time: settle + duration * Double(k) / Double(n)))
        }
        try perform(steps, liftAt: settle + duration + hold + 0.02, orientation: orientation)
    }

    static func perform(_ steps: [Step], liftAt: Double, orientation: UIInterfaceOrientation) throws {
        try perform(touches: [(steps, liftAt)], orientation: orientation)
    }

    /// Several fingers in one gesture (fix/tape-comes-back: a hand landing while the Pencil is down). Each touch goes
    /// down at its first step's time and lifts at its own `liftAt`.
    static func perform(touches: [(steps: [Step], liftAt: Double)], orientation: UIInterfaceOrientation = .landscapeRight) throws {
        guard let pathClass = NSClassFromString("XCPointerEventPath"),
              let recordClass = NSClassFromString("XCSynthesizedEventRecord") else {
            throw XCTSkip("XCTest event synthesis classes are missing")
        }
        typealias InitPath = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject
        typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias Synthesize = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool

        func imp<T>(_ cls: AnyClass, _ name: String, _: T.Type) throws -> (Selector, T) {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(cls, sel) else { throw XCTSkip("\(cls).\(name) is missing") }
            return (sel, unsafeBitCast(method_getImplementation(m), to: T.self))
        }
        func alloc(_ cls: AnyClass) -> AnyObject {
            (cls as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue()
        }

        let (initSel, initPath) = try imp(pathClass, "initForTouchAtPoint:offset:", InitPath.self)
        let (moveSel, move) = try imp(pathClass, "moveToPoint:atOffset:", Move.self)
        let (liftSel, lift) = try imp(pathClass, "liftUpAtOffset:", Lift.self)
        let (recSel, initRecord) = try imp(recordClass, "initWithName:interfaceOrientation:", InitRecord.self)
        let record = initRecord(alloc(recordClass), recSel, "path" as NSString, orientation.rawValue)
        let (addSel, add) = try imp(recordClass, "addPointerEventPath:", Add.self)
        for (steps, liftAt) in touches {
            let first = touches.count == 1 ? 0 : steps[0].time
            let path = initPath(alloc(pathClass), initSel, screenPoint(steps[0].point), first)
            for s in steps.dropFirst() { move(path, moveSel, screenPoint(s.point), s.time) }
            lift(path, liftSel, liftAt)
            add(record, addSel, path)
        }
        let (synthSel, synthesize) = try imp(recordClass, "synthesizeWithError:", Synthesize.self)
        var error: NSError?
        guard synthesize(record, synthSel, &error) else {
            throw error ?? NSError(domain: "PathGesture", code: 1)
        }
    }
}

/// Outlines in a box, in drawing order, for hand-like strokes.
@MainActor
enum Outlines {
    static func rectangle(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY + 2)]
    }

    static func triangle(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
         CGPoint(x: r.midX - 1, y: r.minY + 2)]
    }

    /// A circle or ellipse starting at the top, `turns` of a full turn (a little over one closes it).
    static func ellipse(_ r: CGRect, turns: Double = 1.04, wobble: Double = 0) -> [CGPoint] {
        let n = 72
        return (0...n).map { i in
            let a = -Double.pi / 2 + 2 * .pi * turns * Double(i) / Double(n)
            let k = 1 + wobble * sin(a * 5)
            return CGPoint(x: r.midX + r.width / 2 * cos(a) * k, y: r.midY + r.height / 2 * sin(a) * k)
        }
    }

    static func line(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] { [a, b] }

    /// A one-stroke arrow: the shaft, then back along one barb, to the tip, along the other barb.
    static func arrow(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let d = CGVector(dx: b.x - a.x, dy: b.y - a.y)
        let len = hypot(d.dx, d.dy)
        let u = CGVector(dx: d.dx / len, dy: d.dy / len)
        let head = len * 0.22
        func barb(_ sign: Double) -> CGPoint {
            let c = cos(sign * 0.5), s = sin(sign * 0.5)
            let back = CGVector(dx: -u.dx, dy: -u.dy)
            return CGPoint(x: b.x + (back.dx * c - back.dy * s) * head, y: b.y + (back.dx * s + back.dy * c) * head)
        }
        return [a, b, barb(1), b, barb(-1)]
    }
}
