import CoreGraphics
import Foundation
import NibFormat
import NibShapes

// MARK: Text tool

/// The Text tool's defaults (the Text sub-bar: colour, size, family, style, alignment, line
/// height, box style; `Save text options as default`; `Pin Text Tool`). Saved per user.
public struct TextToolDefaults: Codable, Sendable, Equatable {
    /// What a new text box looks like.
    public var style: TextStyle
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var strike: Bool
    /// Pinned: the Text tool stays on after a box is placed (`Pin Text Tool` / `Pinned!`).
    public var pinned: Bool

    public init(style: TextStyle = TextRuns.defaultStyle, bold: Bool = false, italic: Bool = false,
                underline: Bool = false, strike: Bool = false, pinned: Bool = false) {
        self.style = style
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.pinned = pinned
    }

    enum CodingKeys: String, CodingKey { case style, bold, italic, underline, strike, pinned }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = try c.decodeIfPresent(TextStyle.self, forKey: .style) ?? TextRuns.defaultStyle
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold) ?? false
        italic = try c.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        underline = try c.decodeIfPresent(Bool.self, forKey: .underline) ?? false
        strike = try c.decodeIfPresent(Bool.self, forKey: .strike) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }

    /// The font size range (field and slider).
    public static let sizeRange: ClosedRange<Double> = 6...100

    /// Slider position 0...1 for a size: logarithmic, so small sizes get most of the track.
    public static func sliderValue(for size: Double) -> Double {
        let r = sizeRange
        let v = log(min(max(size, r.lowerBound), r.upperBound) / r.lowerBound) / log(r.upperBound / r.lowerBound)
        return v
    }

    public static func size(forSlider v: Double) -> Double {
        let r = sizeRange
        let s = r.lowerBound * pow(r.upperBound / r.lowerBound, min(max(v, 0), 1))
        return (s * 2).rounded() / 2
    }

    /// The size the stepper goes to: the next whole point up or down, inside `sizeRange`.
    public static func stepped(_ size: Double, up: Bool) -> Double {
        let next = up ? (size + 1).rounded(.down) : (size - 1).rounded(.up)
        return min(max(next, sizeRange.lowerBound), sizeRange.upperBound)
    }

    public static func load(from defaults: some ToolStateStorage = UserDefaults.standard,
                            key: String = "editorTextTool") -> TextToolDefaults {
        guard let data = defaults.data(forKey: key),
              let o = try? JSONDecoder().decode(TextToolDefaults.self, from: data) else { return TextToolDefaults() }
        return o
    }

    public func save(to defaults: some ToolStateStorage = UserDefaults.standard, key: String = "editorTextTool") {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The Text Box Style presets: the first row is rounded boxes with a hairline border, the
/// second square fills. The first tile is no fill and no border.
public enum TextBoxPresets {
    public struct Preset: Sendable, Equatable {
        public var name: String
        public var background: RGBA?
        public var cornerRadius: Double
        public var border: TextBorder?
        public var shadow: Bool
    }

    public static let all: [Preset] = {
        let hair = RGBA(hex: "#8E8E9366")!
        func rounded(_ name: String, _ hex: String, shadow: Bool = false) -> Preset {
            Preset(name: name, background: RGBA(hex: hex)!, cornerRadius: 8, border: TextBorder(rgba: hair, width: 1),
                   shadow: shadow)
        }
        func square(_ name: String, _ hex: String) -> Preset {
            Preset(name: name, background: RGBA(hex: hex)!, cornerRadius: 0, border: nil, shadow: false)
        }
        return [
            Preset(name: "None", background: nil, cornerRadius: 0, border: nil, shadow: false),
            rounded("Dark Slate", "#353A43FF"),
            rounded("Lime", "#A8FB4EFF"),
            rounded("Peach", "#FFD8CFFF"),
            rounded("White Card", "#FFFFFFFF", shadow: true),
            square("Red", "#F45453FF"),
            square("Yellow", "#FFFF48FF"),
            square("Pale Blue", "#EFF6FFFF"),
            square("Slate Blue", "#4C5A80FF"),
            square("White", "#FFFFFFFF"),
        ]
    }()

    /// The preset a style matches, if any.
    public static func index(of style: TextStyle) -> Int? {
        all.firstIndex { p in
            p.background == style.background && p.cornerRadius == style.cornerRadius && p.border == style.border
                && p.shadow == style.shadow
        }
    }

    public static func apply(_ p: Preset, to style: inout TextStyle) {
        style.background = p.background
        style.cornerRadius = p.cornerRadius
        style.border = p.border
        style.shadow = p.shadow
    }
}

// MARK: Shapes tool

/// The Shapes tool (its sub-bar: AutoShape, connectors, the five shapes, thickness, colour).
public struct ShapeToolState: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case autoShape, rectangle, ellipse, triangle, diamond, roundedRectangle
        /// Connectors.
        case elbow, curved

        public var title: String {
            switch self {
            case .elbow: "Elbow Connector"
            case .curved: "Curved Connector"
            case .autoShape: "AutoShape"
            case .rectangle: "Rectangle"
            case .ellipse: "Ellipse"
            case .triangle: "Triangle"
            case .diamond: "Diamond"
            case .roundedRectangle: "Rounded Rectangle"
            }
        }

        public var route: ConnectorRoute? {
            switch self {
            case .elbow: .elbow
            case .curved: .curved
            default: nil
            }
        }

        public var kind: ShapeObject.Kind? {
            switch self {
            case .autoShape, .elbow, .curved: nil
            case .rectangle: .rectangle
            case .ellipse: .ellipse
            case .triangle: .triangle
            case .diamond: .diamond
            case .roundedRectangle: .roundedRectangle
            }
        }
    }

    public var mode: Mode
    /// Outline width in page points.
    public var width: Double
    public var rgba: RGBA
    /// Stroke Settings for shapes: Solid, Dashed or Dotted.
    public var dash: ShapeDash
    /// Corners > Rounded (on by default).
    public var rounded: Bool
    /// Arrowheads at the start and end of lines (none until chosen).
    public var startHead: ArrowHead?
    public var endHead: ArrowHead?

    /// Shapes are drawn with a 0.6 mm outline in near-black, filled with the colour at 10%.
    public static let defaultWidth = ShapeStyling.points(mm: 0.6)
    public static let widthsMM: [Double] = [0.3, 0.6, 1.0, 2.0, 3.0]

    public init(mode: Mode = .autoShape, width: Double = ShapeToolState.defaultWidth,
                rgba: RGBA = RGBA(hex: "#1E1B1BFF")!, dash: ShapeDash = .solid, rounded: Bool = true,
                startHead: ArrowHead? = nil, endHead: ArrowHead? = nil) {
        self.mode = mode
        self.width = width
        self.rgba = rgba
        self.dash = dash
        self.rounded = rounded
        self.startHead = startHead
        self.endHead = endHead
    }

    enum CodingKeys: String, CodingKey { case mode, width, rgba, dash, rounded, startHead, endHead }

    /// Older saved states have no dash, corners or arrowheads.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ShapeToolState()
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? d.mode
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        rgba = try c.decodeIfPresent(RGBA.self, forKey: .rgba) ?? d.rgba
        dash = try c.decodeIfPresent(ShapeDash.self, forKey: .dash) ?? .solid
        rounded = try c.decodeIfPresent(Bool.self, forKey: .rounded) ?? true
        startHead = try c.decodeIfPresent(ArrowHead.self, forKey: .startHead)
        endHead = try c.decodeIfPresent(ArrowHead.self, forKey: .endHead)
    }

    /// The outline new shapes get.
    public var stroke: ShapeStroke {
        ShapeStroke(rgba: rgba, width: width, dash: dash, rounded: rounded ? nil : false)
    }

    public static func load(from defaults: some ToolStateStorage = UserDefaults.standard,
                            key: String = "editorShapeTool") -> ShapeToolState {
        guard let data = defaults.data(forKey: key),
              let o = try? JSONDecoder().decode(ShapeToolState.self, from: data) else { return ShapeToolState() }
        return o
    }

    public func save(to defaults: some ToolStateStorage = UserDefaults.standard, key: String = "editorShapeTool") {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }

    /// A new shape of the tool's kind in `frame` (the rectangle dragged out on the page).
    public func shape(_ kind: ShapeObject.Kind, frame: CGRect, now: Date = .nibNow()) -> ShapeObject {
        ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(frame.standardized), createdAt: now), shape: kind,
                    stroke: stroke, fill: ShapeStyling.defaultFill(for: rgba),
                    startHead: kind == .line ? startHead : nil, endHead: kind == .line ? endHead : nil)
    }
}

/// Colours, widths and dashes of shapes.
public enum ShapeStyling {
    public static let defaultFillAlpha = 0.1

    public static func points(mm: Double) -> Double { (mm * 72 / 25.4 * 10).rounded() / 10 }
    public static func mm(points: Double) -> Double { (points * 25.4 / 72 * 10).rounded() / 10 }

    public static func defaultFill(for rgba: RGBA, alpha: Double = defaultFillAlpha) -> RGBA? {
        guard let c = rgba.components else { return nil }
        return RGBA(red: c.red, green: c.green, blue: c.blue, alpha: alpha)
    }

    /// Outline in `rgba`; the fill takes the colour too and keeps its own alpha.
    public static func recolored(_ s: ShapeObject, to rgba: RGBA) -> ShapeObject {
        var s = s
        if var stroke = s.stroke {
            stroke.rgba = rgba
            s.stroke = stroke
        }
        if let fill = s.fill {
            s.fill = defaultFill(for: rgba, alpha: fill.components?.alpha ?? defaultFillAlpha)
        }
        if s.stroke == nil && s.fill == nil { s.stroke = ShapeStroke(rgba: rgba, width: ShapeToolState.defaultWidth) }
        return s
    }

    /// The colour the shape shows as (its outline, else its fill made opaque).
    public static func color(of s: ShapeObject) -> RGBA? {
        if let stroke = s.stroke { return stroke.rgba }
        guard let c = s.fill?.components else { return nil }
        return RGBA(red: c.red, green: c.green, blue: c.blue)
    }

    /// Dash lengths for a pattern at a width (nil for solid). On a 1 pt stroke:
    /// 4 pt dashes with 3 pt gaps, and 1 pt dots
    /// with 1 pt gaps (a round cap on a zero-length dash draws a dot as wide as the stroke).
    public static func dashPattern(_ dash: ShapeDash, width: Double) -> [CGFloat]? {
        let w = CGFloat(max(width, 0.5))
        switch dash {
        // Dash-dot is a pen style; a shape never offers it and draws it dashed.
        case .dashed, .dashDotted: return [w * 4, w * 3]
        case .dotted: return [0.01, w * 2]
        default: return nil
        }
    }
}

/// Outlines of shape objects as paths, in page points. Pure CoreGraphics, shared by the editor's
/// views, thumbnails and the PDF export.
public enum ShapeGeometry {
    /// The shape's outline in `rect` (its frame, or the frame moved to another origin or scaled).
    public static func path(_ s: ShapeObject, in rect: CGRect) -> CGPath {
        let p = CGMutablePath()
        let r = rect.standardized
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        func polyline(_ pts: [[Double]], closed: Bool) {
            let valid = pts.filter { $0.count >= 2 }
            guard let first = valid.first else { p.addRect(r); return }
            p.move(to: at(first[0], first[1]))
            for q in valid.dropFirst() { p.addLine(to: at(q[0], q[1])) }
            if closed { p.closeSubpath() }
        }
        switch s.shape {
        case .rectangle:
            p.addRect(r)
        case .roundedRectangle:
            let radius = min(CGFloat(s.cornerRadius ?? ShapeObject.defaultCornerRadius), min(r.width, r.height) / 2)
            p.addRoundedRect(in: r, cornerWidth: max(0, radius), cornerHeight: max(0, radius))
        case .ellipse:
            p.addEllipse(in: r)
        case .triangle:
            polyline([[0.5, 0], [1, 1], [0, 1]], closed: true)
        case .diamond:
            polyline([[0.5, 0], [1, 0.5], [0.5, 1], [0, 0.5]], closed: true)
        case .line:
            if let connector = Connectors.path(s, in: r) { return connector }
            polyline(s.points ?? [[0, 0], [1, 1]], closed: false)
        case .polygon:
            polyline(s.points ?? [], closed: s.closed ?? true)
        case .path:
            guard let contours = s.contours, !contours.isEmpty else { p.addRect(r); return p }
            addContours(contours, to: p, at: at)
        case .other:
            if let pts = s.points { polyline(pts, closed: s.closed ?? true) } else { p.addRect(r) }
        }
        return p
    }

    /// Adds `path` contours (FORMAT.md section 4, version 3) through `at`, which maps normalised points.
    static func addContours(_ contours: [ShapeContour], to p: CGMutablePath, at: (Double, Double) -> CGPoint) {
        for c in contours {
            guard let first = c.segments.first, first.count == 2 else { continue }
            p.move(to: at(first[0], first[1]))
            for seg in c.segments.dropFirst() {
                switch seg.count {
                case 2: p.addLine(to: at(seg[0], seg[1]))
                case 4: p.addQuadCurve(to: at(seg[2], seg[3]), control: at(seg[0], seg[1]))
                case 6: p.addCurve(to: at(seg[4], seg[5]), control1: at(seg[0], seg[1]), control2: at(seg[2], seg[3]))
                default: break
                }
            }
            if c.closed { p.closeSubpath() }
        }
    }

    /// `pattern` stretched or shrunk (at most half a period over the whole outline) so a closed outline of
    /// `length` holds a whole number of periods.
    public static func fittedDash(_ pattern: [CGFloat], length: CGFloat) -> [CGFloat] {
        let period = pattern.reduce(0, +)
        guard period > 0, length > 0 else { return pattern }
        let n = max((length / period).rounded(), 1)
        let k = length / (n * period)
        return pattern.map { $0 * k }
    }

    /// The length of `path` (curves flattened in 16 steps each), closing segments included.
    public static func length(of path: CGPath) -> CGFloat {
        var total: CGFloat = 0
        var current = CGPoint.zero, start = CGPoint.zero
        func d(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }
        path.applyWithBlock { e in
            let pts = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint:
                current = pts[0]; start = pts[0]
            case .addLineToPoint:
                total += d(current, pts[0]); current = pts[0]
            case .addQuadCurveToPoint:
                let c = pts[0], end = pts[1]
                var last = current
                for i in 1...16 {
                    let t = CGFloat(i) / 16, u = 1 - t
                    let q = CGPoint(x: u * u * current.x + 2 * u * t * c.x + t * t * end.x,
                                    y: u * u * current.y + 2 * u * t * c.y + t * t * end.y)
                    total += d(last, q); last = q
                }
                current = end
            case .addCurveToPoint:
                let c1 = pts[0], c2 = pts[1], end = pts[2]
                var last = current
                for i in 1...16 {
                    let t = CGFloat(i) / 16, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, dd = t * t * t
                    let q = CGPoint(x: a * current.x + b * c1.x + c * c2.x + dd * end.x,
                                    y: a * current.y + b * c1.y + c * c2.y + dd * end.y)
                    total += d(last, q); last = q
                }
                current = end
            case .closeSubpath:
                total += d(current, start); current = start
            @unknown default:
                break
            }
        }
        return total
    }

    /// Whether the outline is open (a line, or an open polygon): it gets no fill.
    public static func isOpen(_ s: ShapeObject) -> Bool {
        switch s.shape {
        case .line: true
        case .polygon: s.closed == false
        case .path: !(s.contours ?? []).contains { $0.closed }
        default: false
        }
    }

    /// The dash lengths `s` draws with (drawing units), nil for solid. Exact `dashLengths` (version 3, imported)
    /// are used as they are; Nib's own patterns are fitted so a closed outline ends on a whole period (dots
    /// evenly spaced all round, also where the outline closes).
    public static func dashLengths(_ s: ShapeObject, path: CGPath, scale: CGFloat) -> [CGFloat]? {
        guard let stroke = s.stroke else { return nil }
        if let exact = stroke.validDashLengths { return exact.map { CGFloat($0) * scale } }
        guard var dash = ShapeStyling.dashPattern(stroke.dash, width: stroke.width * Double(scale)) else { return nil }
        if !isOpen(s) { dash = fittedDash(dash, length: length(of: path)) }
        return dash
    }

    /// How far a shape's drawing may reach past its frame (drawing units at `scale`, frame `size` in the same
    /// units): half the outline, curves that bulge out (curved connectors, `path` shapes) and the shadow (blur and
    /// offset drawn within 50 pt).
    public static func drawingPad(_ s: ShapeObject, size: CGSize, scale: CGFloat) -> CGFloat {
        var pad = CGFloat(s.stroke?.width ?? 0) * scale + 2
        let outline = path(s, in: CGRect(origin: .zero, size: size)).boundingBoxOfPath
        if !outline.isNull, outline.width.isFinite, outline.height.isFinite {
            pad += min(max(0, -outline.minX, -outline.minY, outline.maxX - size.width, outline.maxY - size.height), 4096)
        }
        // A shadow's blur reaches one blur width past the shape (measured: 1.0x in CoreGraphics), plus its offset.
        if let sh = s.shadow { pad += CGFloat(sh.drawnBlur * 1.25 + max(abs(sh.dx), abs(sh.dy))) * scale }
        return pad
    }

    /// The pixels per drawing unit for a bitmap of `size` (drawing units): `screen`, lowered so the bitmap stays
    /// within 4,096 pixels a side and 16 MP whatever the zoom (a shape view at a high zoom draws a little softer
    /// instead of allocating hundreds of MB).
    public static func bitmapScale(for size: CGSize, screen: CGFloat) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return screen }
        let side = 4096 / max(size.width, size.height)
        let area = (16_000_000 / (size.width * size.height)).squareRoot()
        return max(min(screen, side, area), 0.01)
    }

    /// Device pixels per user unit of `ctx` (its current transform's scale; 1 when it has none). Used for
    /// resolution only (how finely to flatten, how large the shadow bitmap), never for sizes.
    static func deviceScale(_ ctx: CGContext) -> CGFloat {
        let t = ctx.userSpaceToDeviceSpaceTransform
        let k = (abs(t.a * t.d - t.b * t.c)).squareRoot()
        return k.isFinite && k > 0 ? k : 1
    }

    /// Shadow blur in the shadow bitmap's pixels at most (a 50 pt blur at zoom 8 took 4.9 s).
    /// A wider blur is drawn at a lower resolution and scaled up; a blur that wide is soft anyway.
    public static let maxShadowBlurPixels: CGFloat = 32
    /// The shadow bitmap's longer side at most.
    static let maxShadowSide: CGFloat = 2048
    /// Outlines with more cubic or quadratic pieces than this are stroked flattened.
    static let flattenAbove = 32

    /// A rough cost of drawing `s` (path pieces, more for a shadow): views draw costly shapes off the main thread.
    public static func drawCost(_ s: ShapeObject) -> Int {
        var n = 8
        if let c = s.contours { n += c.reduce(0) { $0 + $1.segments.count } }
        if s.shape == .line, s.route == .curved, let p = s.points, p.count > 2 { n += 2 * p.count }
        if let sh = s.shadow, sh.drawnBlur > 0 || sh.dx != 0 || sh.dy != 0 { n += 64 }
        return n
    }

    /// Draws `s` with its frame at `rect` into a context whose units are page points times `scale`
    /// (the rect is already in those units). Rotation and opacity are the caller's.
    ///
    /// Version 3: the shadow (one under the whole shape: fill, outline and heads) is drawn into a bitmap of its own
    /// and placed under the shape. CoreGraphics reads shadow blur and offset in the context's base space, which is
    /// pixels in a plain bitmap but not in every UIKit context (a UIKit view's shadow came out twice
    /// as wide and ran past its bitmap); in a bitmap made here they are known pixels, so the shadow has its page
    /// size everywhere, and its blur stays within `maxShadowBlurPixels`.
    public static func draw(_ s: ShapeObject, in ctx: CGContext, rect: CGRect, scale: CGFloat) {
        let path = path(s, in: rect)
        if let sh = s.shadow, let c = sh.rgba.components, c.alpha > 0 {
            drawShadow(s, sh, color: CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha),
                       path: path, in: ctx, rect: rect, scale: scale)
        }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        drawBody(s, path: path, in: ctx, rect: rect, scale: scale)
    }

    static func drawShadow(_ s: ShapeObject, _ sh: ShapeShadow, color: CGColor, path: CGPath, in ctx: CGContext,
                           rect: CGRect, scale: CGFloat) {
        let blur = CGFloat(sh.drawnBlur) * scale
        let width = CGFloat(s.stroke?.width ?? 0) * scale
        // The drawing's extent (outline, heads) and the blur around it, in user units.
        var area = path.boundingBoxOfPath
        guard !area.isNull, area.width.isFinite, area.height.isFinite else { return }
        area = area.insetBy(dx: -(width * 3 + 2 + blur * 1.2), dy: -(width * 3 + 2 + blur * 1.2)).integral
        guard area.width > 0, area.height > 0 else { return }
        var k = deviceScale(ctx)
        if blur * k > maxShadowBlurPixels { k = maxShadowBlurPixels / blur }
        k = min(k, maxShadowSide / max(area.width, area.height))
        let w = Int(ceil(area.width * k)), h = Int(ceil(area.height * k))
        guard w > 0, h > 0, let off = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // The shape is drawn one bitmap width to the right, outside the bitmap; only its shadow, shifted back, lands.
        let shift = area.width
        off.scaleBy(x: k, y: k)
        off.translateBy(x: shift - area.minX, y: -area.minY)
        off.setShadow(offset: CGSize(width: -shift * k, height: 0), blur: blur * k, color: color)
        off.beginTransparencyLayer(auxiliaryInfo: nil)
        drawBody(s, path: path, in: off, rect: rect, scale: scale)
        off.endTransparencyLayer()
        guard let image = off.makeImage() else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: area.minX + CGFloat(sh.dx) * scale, y: area.minY + CGFloat(sh.dy) * scale,
                                   width: CGFloat(w) / k, height: CGFloat(h) / k))
        ctx.restoreGState()
    }

    /// Cubic and quadratic pieces in `path`.
    static func curvePieces(_ path: CGPath) -> Int {
        var n = 0
        path.applyWithBlock { e in
            if e.pointee.type == .addCurveToPoint || e.pointee.type == .addQuadCurveToPoint { n += 1 }
        }
        return n
    }

    /// `path` with its curves replaced by lines, each curve split by its control polygon's length in pixels.
    static func flattened(_ path: CGPath, pixelsPerUnit: CGFloat) -> CGPath {
        let out = CGMutablePath()
        var cur = CGPoint.zero
        func pieces(_ length: CGFloat) -> Int { min(64, max(2, Int((length * pixelsPerUnit).squareRoot().rounded(.up)))) }
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: out.move(to: q[0]); cur = q[0]
            case .addLineToPoint: out.addLine(to: q[0]); cur = q[0]
            case .addQuadCurveToPoint:
                let p0 = cur, c = q[0], p1 = q[1]
                let n = pieces(hypot(c.x - p0.x, c.y - p0.y) + hypot(p1.x - c.x, p1.y - c.y))
                for i in 1...n {
                    let t = CGFloat(i) / CGFloat(n), u = 1 - t
                    out.addLine(to: CGPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * p1.x,
                                            y: u * u * p0.y + 2 * u * t * c.y + t * t * p1.y))
                }
                cur = p1
            case .addCurveToPoint:
                let p0 = cur, c1 = q[0], c2 = q[1], p1 = q[2]
                let n = pieces(hypot(c1.x - p0.x, c1.y - p0.y) + hypot(c2.x - c1.x, c2.y - c1.y) + hypot(p1.x - c2.x, p1.y - c2.y))
                for i in 1...n {
                    let t = CGFloat(i) / CGFloat(n), u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    out.addLine(to: CGPoint(x: a * p0.x + b * c1.x + c * c2.x + d * p1.x,
                                            y: a * p0.y + b * c1.y + c * c2.y + d * p1.y))
                }
                cur = p1
            case .closeSubpath: out.closeSubpath()
            @unknown default: break
            }
        }
        return out
    }

    /// Fill, outline and arrow heads (no shadow).
    static func drawBody(_ s: ShapeObject, path: CGPath, in ctx: CGContext, rect: CGRect, scale: CGFloat) {
        if let fill = s.fill?.components, !isOpen(s) {
            ctx.setFillColor(CGColor(srgbRed: fill.red, green: fill.green, blue: fill.blue, alpha: fill.alpha))
            ctx.addPath(path)
            ctx.fillPath()
        }
        if let stroke = s.stroke, let c = stroke.rgba.components, stroke.width > 0 {
            ctx.setStrokeColor(CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha))
            ctx.setLineWidth(CGFloat(stroke.width) * scale)
            ctx.setLineJoin(stroke.isRounded ? .round : .miter)
            ctx.setLineCap(stroke.dash == .dotted ? .round : stroke.dash == .dashed || stroke.dash == .dashDotted
                            || !stroke.isRounded ? .butt : .round)
            // CoreGraphics strokes many cubic pieces slowly (a 128-piece zigzag: 75 ms even at 57 pt); a
            // flattened copy, fine enough for the device scale, strokes about 20 times faster and looks the same.
            let outline = curvePieces(path) > Self.flattenAbove ? flattened(path, pixelsPerUnit: Self.deviceScale(ctx)) : path
            if let dash = dashLengths(s, path: path, scale: scale) {
                ctx.setLineDash(phase: 0, lengths: dash)
                if let exact = stroke.validDashLengths, exact.enumerated().contains(where: { $0.offset % 2 == 0 && $0.element == 0 }) {
                    ctx.setLineCap(.round) // a dash of 0 is a dot
                }
            }
            // Connectors end in an arrow head. The line stops at the head's base.
            // A line can have a head at either end, open (two barbs) or filled.
            let width = CGFloat(stroke.width) * scale
            let headLength = Connectors.headLength(width: width, scale: scale)
            let color = CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
            var heads: [(tip: CGPoint, direction: CGVector, head: ArrowHead)] = []
            if let head = s.endArrow, let (tip, d) = Connectors.arrival(s, in: rect, back: headLength) { heads.append((tip, d, head)) }
            if let head = s.startArrow, let (tip, d) = Connectors.departure(s, in: rect, back: headLength) { heads.append((tip, d, head)) }
            if heads.contains(where: { $0.head == .filled }) {
                ctx.saveGState()
                let clip = CGMutablePath()
                clip.addRect(path.boundingBoxOfPath.insetBy(dx: -headLength * 4, dy: -headLength * 4))
                for h in heads where h.head == .filled {
                    clip.addPath(Connectors.headClearance(tip: h.tip, direction: h.direction, length: headLength, width: width))
                }
                ctx.addPath(clip)
                ctx.clip(using: .evenOdd)
                ctx.addPath(outline)
                ctx.strokePath()
                ctx.restoreGState()
            } else {
                ctx.addPath(outline)
                ctx.strokePath()
            }
            guard !heads.isEmpty else { return }
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(color)
            ctx.setLineCap(stroke.isRounded ? .round : .butt)
            ctx.setLineJoin(stroke.isRounded ? .round : .miter)
            for h in heads {
                switch h.head {
                case .open:
                    ctx.addPath(Connectors.openHead(tip: h.tip, direction: h.direction, length: headLength))
                    ctx.strokePath()
                default:
                    ctx.addPath(Connectors.arrowHead(tip: h.tip, direction: h.direction, width: width, length: headLength))
                    ctx.fillPath()
                }
            }
        }
    }

    /// Whether `point` (page points) hits the shape: inside a filled closed shape, or within
    /// `tolerance` of its outline.
    public static func hit(_ s: ShapeObject, at point: CGPoint, tolerance: CGFloat = 8) -> Bool {
        let f = CGRect(s.header.frame)
        var q = point
        if s.header.rotation != 0 {
            let c = CGPoint(x: f.midX, y: f.midY)
            q = point.applying(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -s.header.rotation)
                .translatedBy(x: -c.x, y: -c.y))
        }
        let path = path(s, in: f)
        if !isOpen(s) && path.contains(q) { return true }
        let width = max(CGFloat(s.stroke?.width ?? 1), 1) + tolerance * 2
        return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4).contains(q)
    }
}

// MARK: AutoShape

/// A stroke recognised by NibShapes becomes a shape object (AutoShape): the fitted
/// geometry, the tool's colour and width, the default fill.
public enum AutoShape {
    public static func object(from fitted: FittedShape, tool: ShapeToolState, now: Date = .nibNow()) -> ShapeObject? {
        func make(_ kind: ShapeObject.Kind, _ frame: CGRect, rotation: Double = 0, points: [[Double]]? = nil) -> ShapeObject {
            var s = tool.shape(kind, frame: frame, now: now)
            s.header.rotation = rotation
            s.points = points
            if kind == .line { s.fill = nil }
            return s
        }
        switch fitted {
        case let .line(a, b):
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            let frame = r.insetBy(dx: r.width < 1 ? -0.5 : 0, dy: r.height < 1 ? -0.5 : 0)
            return make(.line, frame, points: [normalized(a, in: frame), normalized(b, in: frame)])
        case let .circle(c, radius):
            return make(.ellipse, CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        case let .ellipse(c, rx, ry, rotation):
            return make(.ellipse, CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2), rotation: rotation)
        case let .rectangle(corners):
            guard corners.count == 4 else { return nil }
            let e0 = CGVector(dx: corners[1].x - corners[0].x, dy: corners[1].y - corners[0].y)
            let e1 = CGVector(dx: corners[2].x - corners[1].x, dy: corners[2].y - corners[1].y)
            var w = hypot(e0.dx, e0.dy), h = hypot(e1.dx, e1.dy)
            var angle = atan2(e0.dy, e0.dx)
            // Keep the angle within a quarter turn either way (swap sides instead of turning further).
            while angle > .pi / 4 { angle -= .pi / 2; swap(&w, &h) }
            while angle <= -.pi / 4 { angle += .pi / 2; swap(&w, &h) }
            let c = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
            let rotation = abs(angle) < 0.0001 ? 0 : Double(angle)
            return make(.rectangle, CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), rotation: rotation)
        case let .triangle(corners):
            guard corners.count == 3 else { return nil }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            let frame = CGRect(x: xs.min()!, y: ys.min()!, width: max(xs.max()! - xs.min()!, 1),
                               height: max(ys.max()! - ys.min()!, 1))
            return make(.polygon, frame, points: corners.map { normalized($0, in: frame) })
        }
    }

    static func normalized(_ p: CGPoint, in f: CGRect) -> [Double] {
        [f.width > 0 ? Double((p.x - f.minX) / f.width) : 0, f.height > 0 ? Double((p.y - f.minY) / f.height) : 0]
    }
}
