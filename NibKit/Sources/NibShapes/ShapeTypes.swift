import CoreGraphics
import Foundation

/// One sampled pen position: location in points and time in seconds (any origin, increasing).
public struct ShapeSample: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var t: Double

    public init(x: Double, y: Double, t: Double) {
        self.x = x; self.y = y; self.t = t
    }

    public init(_ point: CGPoint, t: Double) {
        self.init(x: point.x, y: point.y, t: t)
    }

    public var point: CGPoint { CGPoint(x: x, y: y) }
    var vec: Vec { Vec(x, y) }
}

/// What a stroke looks like.
public enum ShapeKind: String, Sendable, CaseIterable {
    case line, circle, ellipse, rectangle, triangle
    /// Open shape made of straight pieces (a zigzag, an arrow drawn in one stroke). Recognised, but not snapped.
    case openPolyline
    /// Nothing to snap (handwriting, scribbles, curves).
    case none
}

/// Clean geometry of a recognised shape, in the same coordinate space as the samples.
public enum FittedShape: Sendable, Equatable {
    case line(start: CGPoint, end: CGPoint)
    case circle(center: CGPoint, radius: Double)
    /// `radiusX` is the larger radius, along `rotation` (radians, -pi/2 < rotation <= pi/2).
    case ellipse(center: CGPoint, radiusX: Double, radiusY: Double, rotation: Double)
    /// Four corners of a true rectangle, in drawing order, starting with the one nearest the stroke's start.
    case rectangle(corners: [CGPoint])
    /// Three corners in drawing order, starting with the one nearest the stroke's start.
    case triangle(corners: [CGPoint])

    public var kind: ShapeKind {
        switch self {
        case .line: .line
        case .circle: .circle
        case .ellipse: .ellipse
        case .rectangle: .rectangle
        case .triangle: .triangle
        }
    }
}

public struct ShapeResult: Sendable, Equatable {
    public var kind: ShapeKind
    /// 0...1: how well the stroke matches `kind` (1 is a perfect fit). 0 for `.none`.
    public var confidence: Double
    /// The clean geometry for snappable kinds; nil for `.openPolyline` and `.none`.
    public var shape: FittedShape?

    public var isSnappable: Bool { shape != nil }

    public static let none = ShapeResult(kind: .none, confidence: 0, shape: nil)

    public init(kind: ShapeKind, confidence: Double, shape: FittedShape?) {
        self.kind = kind
        self.confidence = confidence
        self.shape = shape
    }
}

/// Recogniser settings. The defaults were tuned on the synthetic strokes in `NibShapesTests`.
public struct ShapeOptions: Sendable, Equatable {
    /// Strokes whose bounding box diagonal is smaller than this are never shapes (points).
    public var minimumSize: Double = 12
    /// Drop the samples of a trailing hold (the "draw and hold" pause) before fitting.
    public var trimsHold: Bool = true
    public var holdRadius: Double = 6
    /// Lines, rectangles and ellipses within this many degrees of horizontal or vertical are straightened.
    public var axisSnapDegrees: Double = 4
    /// Largest normalised fit error accepted for each kind (RMS distance over the shape's equivalent radius,
    /// or over the length for lines).
    public var lineTolerance: Double = 0.035
    public var ellipseTolerance: Double = 0.085
    public var polygonTolerance: Double = 0.06
    /// An ellipse whose minor/major ratio is at least this is reported as a circle.
    public var circleRatio: Double = 0.8
    /// Interior angles of a rectangle may be this many degrees off 90.
    public var rectangleAngleTolerance: Double = 22

    public init() {}
}
