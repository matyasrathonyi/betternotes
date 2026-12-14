import CoreGraphics
import Foundation
import NibFormat

/// Built-in notebook cover designs, drawn in code (no bitmaps): the "Route" family. Each cover is two or three thick flat lines that
/// run off the edges and turn, cross or merge. No text, numbers, plates, gradients or shadows; the top-right
/// corner stays clear for the favourite star. Each design comes in some of the ten named colourways.
public enum CoverCatalog {
    /// One colourway: a ground and three line colours.
    public struct Variant: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        /// The ground. Stored covers write it as `rgba`, so readers that do not know the design draw a flat
        /// cover in the right colour.
        public let base: RGBA
        public let primary: RGBA
        public let secondary: RGBA
        public let tertiary: RGBA

        public init(id: String, name: String, base: String, primary: String, secondary: String, tertiary: String) {
            self.id = id
            self.name = name
            self.base = RGBA(hex: base)!
            self.primary = RGBA(hex: primary)!
            self.secondary = RGBA(hex: secondary)!
            self.tertiary = RGBA(hex: tertiary)!
        }

        /// A dark ground (famC.cjs `dark`: perceived brightness under 90 of 255).
        public var isDark: Bool {
            guard let c = base.components else { return false }
            return (c.red * 299 + c.green * 587 + c.blue * 114) * 255 / 1000 < 90
        }

        /// The colour dot shown for this colourway: the ground when it is dark, else the first line.
        public var dot: RGBA { isDark ? base : primary }

        /// Light mode: the ground is under 3:1 against white, so the cover gets a 1 pt inner rim of black
        /// at 0.44.
        public var needsLightRim: Bool { CoverCatalog.contrast(base, .white) < 3 }

        /// Dark mode: the ground is under 3:1 against the dark sheet (#1C1C1E) or the black library, so
        /// the cover gets a 1 pt inner rim of white at 0.36.
        public var needsDarkRim: Bool {
            CoverCatalog.contrast(base, RGBA(hex: "#1C1C1EFF")!) < 3 || CoverCatalog.contrast(base, RGBA(hex: "#000000FF")!) < 3
        }
    }

    public struct Design: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        public let variants: [Variant]

        public init(id: String, name: String, variants: [Variant]) {
            self.id = id
            self.name = name
            self.variants = variants
        }

        /// Variants beyond the dots, shown as `+N`.
        public var extraVariantCount: Int { max(0, variants.count - CoverCatalog.dotCount) }

        public func variant(id: String?) -> Variant {
            variants.first { $0.id == id } ?? variants[0]
        }

        /// The stored cover for one of this design's variants.
        public func cover(_ variant: Variant) -> Cover {
            .design(id, variant: variant.id, rgba: variant.base)
        }
    }

    public struct Group: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        public let designs: [Design]

        public init(id: String, name: String, designs: [Design]) {
            self.id = id
            self.name = name
            self.designs = designs
        }
    }

    /// Number of colour dots under a cover; more variants show as `+N`.
    public static let dotCount = 4

    // MARK: Colourways (famC.cjs `colors`; no cyan on navy)

    public static let metro = Variant(id: "metro", name: "Metro", base: "#F6F6F1", primary: "#E63946",
                                      secondary: "#1D3557", tertiary: "#2A9D8F")
    public static let tangerine = Variant(id: "tangerine", name: "Tangerine", base: "#FFF4E8", primary: "#FF7A00",
                                          secondary: "#003049", tertiary: "#FCBF49")
    public static let harbor = Variant(id: "harbor", name: "Harbor", base: "#E8F1F8", primary: "#1768AC",
                                       secondary: "#F9A03F", tertiary: "#2A9D8F")
    public static let jade = Variant(id: "jade", name: "Jade", base: "#EAF6F0", primary: "#00916E",
                                     secondary: "#FF5F1F", tertiary: "#1B2D2A")
    public static let ruby = Variant(id: "ruby", name: "Ruby", base: "#FCEBEE", primary: "#D7263D",
                                     secondary: "#1B998B", tertiary: "#2E294E")
    public static let graphite = Variant(id: "graphite", name: "Graphite", base: "#2A2C32", primary: "#F4D35E",
                                         secondary: "#EE964B", tertiary: "#F2F2F0")
    public static let midnight = Variant(id: "midnight", name: "Midnight", base: "#18244A", primary: "#FFB84C",
                                         secondary: "#FF6B6B", tertiary: "#A7E07A")
    public static let lemon = Variant(id: "lemon", name: "Lemon", base: "#FFFADB", primary: "#F7C600",
                                      secondary: "#2B2D42", tertiary: "#EF233C")
    public static let slate = Variant(id: "slate", name: "Slate", base: "#E3E7EC", primary: "#33415C",
                                      secondary: "#FF8C42", tertiary: "#4CAF6A")
    public static let coral = Variant(id: "coral", name: "Coral", base: "#FFEDE6", primary: "#FF5A5F",
                                      secondary: "#087E8B", tertiary: "#3C3C3C")

    /// The ten named colourways in palette order.
    public static let colors: [Variant] = [metro, tangerine, harbor, jade, ruby, graphite, midnight, lemon, slate, coral]

    // MARK: Designs (famC.cjs `groups`, with each design's colourways in mockup order)

    public static let junction = Design(id: "junction", name: "Junction", variants: colors)
    public static let bundle = Design(id: "bundle", name: "Bundle", variants: [harbor, ruby, lemon, jade, coral, slate])
    public static let jog = Design(id: "jog", name: "Jog", variants: [tangerine, slate, midnight, metro, jade])
    public static let transfer = Design(id: "transfer", name: "Transfer", variants: [jade, coral, harbor, graphite, lemon])
    public static let bow = Design(id: "bow", name: "Bow", variants: [lemon, metro, midnight, jade, coral, slate])
    public static let highway = Design(id: "highway", name: "Highway", variants: [slate, tangerine, ruby, graphite, harbor])
    public static let spread = Design(id: "spread", name: "Spread", variants: [coral, jade, lemon, midnight, metro])
    public static let bend = Design(id: "bend", name: "Bend", variants: [ruby, graphite, tangerine, harbor, slate])
    public static let crossing = Design(id: "crossing", name: "Crossing", variants: [jade, lemon, metro, tangerine, midnight])
    public static let overpass = Design(id: "overpass", name: "Overpass", variants: [tangerine, ruby, harbor, midnight, lemon])
    public static let stagger = Design(id: "stagger", name: "Stagger", variants: [metro, slate, jade, graphite, coral])
    public static let switchLine = Design(id: "switch", name: "Switch", variants: [harbor, coral, ruby, slate, lemon, graphite])

    public static let routesGroup = Group(id: "routes", name: "Routes", designs: [junction, bundle, jog, transfer])
    public static let linesGroup = Group(id: "lines", name: "Lines", designs: [bow, highway, spread, bend])
    public static let crossingsGroup = Group(id: "crossings", name: "Crossings",
                                             designs: [crossing, overpass, stagger, switchLine])

    /// Cover groups in gallery order.
    public static let groups: [Group] = [routesGroup, linesGroup, crossingsGroup]
    public static let designs: [Design] = groups.flatMap(\.designs)

    /// The cover a new notebook starts with: Junction in Metro.
    public static let defaultDesign = junction
    public static let defaultVariant = metro

    public static func design(id: String?) -> Design? {
        guard let id else { return nil }
        return designs.first { $0.id == id }
    }

    /// The design and variant of a stored cover, or nil for a flat (no design), image or PDF cover. Never
    /// fails for a designed cover: a design id of the old catalogue maps to its Route design (`legacyDesigns`)
    /// and the colour to that design's nearest colourway; an unknown id draws the default.
    public static func resolve(_ cover: Cover?) -> (Design, Variant)? {
        guard let cover, cover.kind == .color, cover.design != nil else { return nil }
        return resolve(design: cover.design, variant: cover.variant, rgba: cover.rgba)
    }

    /// A design and variant for stored ids (a cover, the New Notebook defaults). `rgba` is the stored base
    /// colour, used to pick the nearest colourway when the variant id is not one of the design's; without it,
    /// an old design's variant colour comes from `legacyBases`.
    public static func resolve(design id: String?, variant: String?, rgba: RGBA?) -> (Design, Variant) {
        if let design = design(id: id) {
            if let v = design.variants.first(where: { $0.id == variant }) { return (design, v) }
            return (design, nearest(in: design, to: rgba))
        }
        guard let id, let mapped = legacyDesigns[id].flatMap({ design(id: $0) }) else {
            return (defaultDesign, defaultVariant)
        }
        let base = rgba ?? variant.flatMap { legacyBases["\(id)/\($0)"] }.flatMap { RGBA(hex: $0) }
        return (mapped, nearest(in: mapped, to: base))
    }

    /// The colourway of `design` nearest to `rgba`: the smallest CIELAB distance to its ground or its first
    /// line colour (the two colours a cover reads as). Ties keep the earlier colourway. No colour gives the
    /// design's first colourway.
    public static func nearest(in design: Design, to rgba: RGBA?) -> Variant {
        guard let rgba, let target = lab(rgba) else { return design.variants[0] }
        var best = design.variants[0], bestDistance = Double.infinity
        for v in design.variants {
            let d = [v.base, v.primary].compactMap(lab).map { distance(target, $0) }.min() ?? .infinity
            if d < bestDistance { best = v; bestDistance = d }
        }
        return best
    }

    // MARK: Colour maths

    private static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

    /// WCAG 2 relative luminance.
    static func luminance(_ c: RGBA) -> Double {
        guard let k = c.components else { return 0 }
        return 0.2126 * linear(k.red) + 0.7152 * linear(k.green) + 0.0722 * linear(k.blue)
    }

    /// WCAG 2 contrast ratio.
    static func contrast(_ a: RGBA, _ b: RGBA) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// sRGB to CIELAB (D65).
    static func lab(_ c: RGBA) -> (Double, Double, Double)? {
        guard let k = c.components else { return nil }
        let r = linear(k.red), g = linear(k.green), b = linear(k.blue)
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    private static func distance(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        let d0 = a.0 - b.0, d1 = a.1 - b.1, d2 = a.2 - b.2
        return (d0 * d0 + d1 * d1 + d2 * d2).squareRoot()
    }
}

/// Draws cover designs with Core Graphics in a top-left, y-down space, scaled to any size.
public enum CoverRenderer {
    /// The unit canvas every design is drawn on (612:792), aspect filled into the target rect.
    public static let canvas = CGSize(width: 100, height: 129.4)

    /// The corner kept clear for the favourite star, in canvas units: x over 66, y under 28.
    public static let starZone = CGRect(x: 66, y: 0, width: 34, height: 28)

    /// Draws `variant` of `design` filling `rect`.
    public static func draw(_ design: CoverCatalog.Design, variant: CoverCatalog.Variant, in context: CGContext,
                            rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.setFillColor(PaperRenderer.cgColor(variant.base))
        context.fill(rect)

        // Aspect fill, centred (SVG `xMidYMid slice`).
        let scale = max(rect.width / canvas.width, rect.height / canvas.height)
        context.translateBy(x: rect.midX - canvas.width * scale / 2, y: rect.midY - canvas.height * scale / 2)
        context.scaleBy(x: scale, y: scale)
        context.setLineJoin(.round)

        let ground = variant.base, p = variant.primary, s = variant.secondary, t = variant.tertiary
        func line(_ color: RGBA, _ width: CGFloat, _ build: (CGMutablePath) -> Void) {
            let path = CGMutablePath()
            build(path)
            context.addPath(path)
            context.setStrokeColor(PaperRenderer.cgColor(color))
            context.setLineWidth(width)
            context.setLineCap(.butt)
            context.strokePath()
        }
        func poly(_ color: RGBA, _ width: CGFloat, _ points: [(CGFloat, CGFloat)]) {
            line(color, width) { path in path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) }) }
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: RGBA) {
            context.setFillColor(PaperRenderer.cgColor(color))
            context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        /// A rounded turn: a straight run into `corner`, then an arc of `radius` toward `toward`.
        func turn(_ path: CGMutablePath, _ corner: (CGFloat, CGFloat), _ toward: (CGFloat, CGFloat), _ radius: CGFloat) {
            path.addArc(tangent1End: CGPoint(x: corner.0, y: corner.1), tangent2End: CGPoint(x: toward.0, y: toward.1),
                        radius: radius)
        }
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

        switch design.id {
        // Routes: orthogonal and 45 degree lines.
        case "junction":
            // Two rounded turns that cross, and a small stop.
            line(p, 11) { $0.move(to: pt(34, -6)); turn($0, (34, 80), (106, 80), 16); $0.addLine(to: pt(106, 80)) }
            line(s, 11) { $0.move(to: pt(-6, 52)); turn($0, (70, 52), (70, 136), 16); $0.addLine(to: pt(70, 136)) }
            dot(34, 30, 4, t)
        case "bundle":
            // Three parallel lines with a 45 degree turn.
            poly(p, 9, [(106, 92), (74, 92), (38, 56), (38, -6)])
            poly(s, 9, [(106, 106), (68, 106), (24, 62), (24, -6)])
            poly(t, 9, [(106, 120), (62, 120), (10, 68), (10, -6)])
        case "jog":
            // One line with an offset, crossed once.
            poly(s, 9, [(-6, 102), (106, 102)])
            line(p, 12) {
                $0.move(to: pt(26, -6)); turn($0, (26, 58), (66, 58), 14); turn($0, (66, 58), (66, 136), 14)
                $0.addLine(to: pt(66, 136))
            }
        case "transfer":
            // Chamfered lines on a grid.
            poly(p, 11, [(-6, 46), (106, 46)])
            poly(s, 11, [(-6, 76), (36, 76), (72, 112), (72, 136)])
            poly(t, 11, [(56, -6), (56, 30), (78, 52), (78, 136)])
        // Lines: curves and fans that run across the cover.
        case "bow":
            // One S-curve across a straight line.
            poly(s, 9, [(28, 136), (28, -6)])
            line(p, 13) { $0.move(to: pt(-6, 38)); $0.addCurve(to: pt(106, 100), control1: pt(34, 38), control2: pt(46, 104)) }
        case "highway":
            // A thick and a thin line turning one wide corner together.
            line(p, 22) { $0.move(to: pt(-6, 40)); turn($0, (80, 40), (80, 136), 50); $0.addLine(to: pt(80, 136)) }
            line(s, 6) { $0.move(to: pt(-6, 66)); turn($0, (54, 66), (54, 136), 24); $0.addLine(to: pt(54, 136)) }
        case "spread":
            // Three straight lines fanning from off the cover.
            poly(p, 10, [(-30, 150), (40, -6)])
            poly(s, 10, [(-30, 150), (106, 62)])
            poly(t, 10, [(-30, 150), (106, 112)])
        case "bend":
            // A corner arc under a straight line.
            poly(s, 9, [(-6, 46), (106, 46)])
            line(p, 14) {
                $0.move(to: pt(40, 136)); $0.addLine(to: pt(40, 130)); turn($0, (40, 70), (106, 70), 60)
                $0.addLine(to: pt(106, 70))
            }
        // Crossings: lines that cross, pass over or meet.
        case "crossing":
            // Two lines crossing at a shallow angle near the edge.
            poly(p, 12, [(-6, 60), (106, 110)])
            poly(s, 12, [(20, 136), (106, 70)])
        case "overpass":
            // A falling diagonal over a gapped horizontal (the gap is the ground drawn wider under it).
            poly(s, 12, [(-6, 84), (106, 84)])
            poly(ground, 24, [(-6, 34), (84, 136)])
            poly(p, 12, [(-6, 34), (84, 136)])
        case "stagger":
            // Two offset T junctions.
            poly(s, 10, [(30, -6), (30, 64)])
            poly(t, 10, [(64, 136), (64, 64)])
            poly(p, 12, [(-6, 64), (106, 64)])
        case "switch":
            // One rounded turn beside a diagonal.
            poly(s, 12, [(-6, 50), (72, 136)])
            line(p, 12) { $0.move(to: pt(24, -6)); turn($0, (24, 64), (106, 64), 24); $0.addLine(to: pt(106, 64)) }
        default:
            break
        }
    }

    /// Draws a stored cover: its design when it has one (an old or unknown design id draws its Route
    /// design or the default, never blank), else a flat colour.
    public static func draw(_ cover: Cover, in context: CGContext, rect: CGRect) {
        if let (design, variant) = CoverCatalog.resolve(cover) {
            draw(design, variant: variant, in: context, rect: rect)
        } else {
            context.setFillColor(PaperRenderer.cgColor(cover.rgba ?? .white))
            context.fill(rect)
        }
    }

    /// Renders a cover into a new sRGB image (y-down drawing, as on screen).
    public static func makeImage(_ design: CoverCatalog.Design, variant: CoverCatalog.Variant, pixelWidth: Int,
                                 pixelHeight: Int) -> CGImage? {
        guard pixelWidth > 0, pixelHeight > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: 1, y: -1)
        draw(design, variant: variant, in: context, rect: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        return context.makeImage()
    }
}
