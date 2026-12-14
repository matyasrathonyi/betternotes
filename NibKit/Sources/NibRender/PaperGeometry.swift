import CoreGraphics
import NibFormat

/// The lines and dots of a paper template, in page points (origin top-left, y down).
/// Pure geometry, so the library previews, the editor and tests agree on where every line is.
public struct PaperGeometry: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public enum Role: Sendable, Equatable {
            /// A ruled or grid line.
            case rule
            /// A structural line: the margin of ruled paper, the header, cue and summary lines of Cornell paper,
            /// header and column lines of the writing papers.
            case structure
            /// An accent line drawn in the paper's accent color: the margin line of legal paper.
            case accent
        }

        public var start: CGPoint
        public var end: CGPoint
        public var role: Role

        public init(start: CGPoint, end: CGPoint, role: Role) {
            self.start = start
            self.end = end
            self.role = role
        }

        public var isHorizontal: Bool { start.y == end.y }
        public var isVertical: Bool { start.x == end.x }
    }

    public var pageSize: CGSize
    public var segments: [Segment]
    /// Centers of dots, for dotted paper.
    public var dots: [CGPoint]

    /// Default spacing in points when a template paper has none.
    public static let defaultSpacing: Double = 24
    /// Ruled lines start this many spacings below the top edge, leaving a header band.
    public static let headerLines: Double = 3
    /// Width of the Cornell cue column as a share of the page width, when `margin` is not set.
    public static let cornellCueShare: Double = 0.3
    /// Height of the Cornell summary area as a share of the page height.
    public static let cornellSummaryShare: Double = 0.2
    /// Legal paper's margin line as a share of the page width, when `margin` is not set.
    public static let legalMarginShare: Double = 0.14
    /// Side inset of the single and three column papers as a share of the page width, when `margin` is not set.
    public static let columnInsetShare: Double = 0.07
    /// Share of the page height (below the header) that Single Column Mix rules; the rest is squared.
    public static let mixRuledShare: Double = 0.55

    /// Most lines across and down a page may have (the sum of both). A 14,400 pt page at the smallest spacing
    /// (4 pt) has 7,200.
    static let maximumLines: CGFloat = 1_048_576
    /// Most spacing cells a page may hold, which bounds the dots of a dotted page. A 14,400 pt page at the dotted
    /// papers' 20 pt has about 520,000; a 5,000 pt custom page at 4 pt about 1.6 million.
    static let maximumDots: CGFloat = 4_194_304

    public init(paper: Paper, pageSize: Size) {
        let w = CGFloat(pageSize.w)
        let h = CGFloat(pageSize.h)
        self.pageSize = CGSize(width: w, height: h)
        segments = []
        dots = []
        guard paper.kind == .template, let template = paper.template, w > 0, h > 0 else { return }
        let s = CGFloat(max(paper.spacing ?? Self.defaultSpacing, 4))
        // A page so large for its spacing that the lines or dots could not be held (a damaged or hand-made size)
        // gets no lines rather than a loop that does not end.
        guard w.isFinite, h.isFinite, s.isFinite, w / s + h / s <= Self.maximumLines else { return }
        // Papers of dots hold one per spacing cell (isometric about 1.2): those are bounded by the cells.
        let dotted: Set<Paper.Template> = [.dotted, .isometric, .enclosed4]
        guard !dotted.contains(template) || 1.2 * (w / s) * (h / s) <= Self.maximumDots else { return }

        switch template {
        case .blank, .other:
            break

        case .lined:
            segments = Self.rules(from: s * CGFloat(Self.headerLines), to: h - s * 0.5, step: s, width: w)
            if let m = paper.margin, m > 0, CGFloat(m) < w {
                let x = CGFloat(m)
                segments.append(Segment(start: CGPoint(x: x, y: 0), end: CGPoint(x: x, y: h), role: .structure))
            }

        case .grid:
            for x in Self.centered(length: w, step: s) {
                segments.append(Segment(start: CGPoint(x: x, y: 0), end: CGPoint(x: x, y: h), role: .rule))
            }
            for y in Self.centered(length: h, step: s) {
                segments.append(Segment(start: CGPoint(x: 0, y: y), end: CGPoint(x: w, y: y), role: .rule))
            }

        case .dotted:
            let xs = Self.centered(length: w, step: s)
            let ys = Self.centered(length: h, step: s)
            dots.reserveCapacity(xs.count * ys.count)
            for y in ys { for x in xs { dots.append(CGPoint(x: x, y: y)) } }

        case .cornell:
            let header = s * CGFloat(Self.headerLines)
            let summary = (h - h * CGFloat(Self.cornellSummaryShare)).rounded()
            let cue = CGFloat(paper.margin.map { min(max($0, 0), Double(w)) } ?? (Double(w) * Self.cornellCueShare)).rounded()
            segments = Self.rules(from: header + s, to: summary - s * 0.5, step: s, width: w)
            segments.append(Segment(start: CGPoint(x: 0, y: header), end: CGPoint(x: w, y: header), role: .structure))
            segments.append(Segment(start: CGPoint(x: 0, y: summary), end: CGPoint(x: w, y: summary), role: .structure))
            segments.append(Segment(start: CGPoint(x: cue, y: header), end: CGPoint(x: cue, y: summary), role: .structure))

        case .legal:
            segments = Self.rules(from: s * CGFloat(Self.headerLines), to: h - s * 0.5, step: s, width: w)
            let x = CGFloat(paper.margin.map { min(max($0, 0), Double(w)) } ?? (Double(w) * Self.legalMarginShare)).rounded()
            segments.append(Segment(start: CGPoint(x: x, y: 0), end: CGPoint(x: x, y: h), role: .accent))

        case .twoColumn, .accounting, .todos, .weeklyPlanner, .monthlyPlanner, .music, .guitarScore, .guitarTab,
             .engineering, .isometric:
            (segments, dots) = Self.more(template, s: s, w: w, h: h, margin: paper.margin)

        case .twoColumnLeft, .twoColumnRight, .math, .flashcard, .weeklyPlannerB, .monthlyPlannerB,
             .enclosed1, .enclosed2, .enclosed3, .enclosed4, .enclosed5, .enclosed6:
            (segments, dots) = Self.furtherTemplates(template, s: s, w: w, h: h, margin: paper.margin)

        case .singleColumn, .singleColumnMix, .threeColumn:
            let header = s * CGFloat(Self.headerLines)
            let inset = CGFloat(paper.margin.map { min(max($0, 0), Double(w) / 3) }
                                ?? (Double(w) * Self.columnInsetShare)).rounded()
            let left = inset, right = w - inset
            segments.append(Segment(start: CGPoint(x: left, y: header), end: CGPoint(x: right, y: header), role: .structure))
            var ruledBottom = h - s * 1.5
            if template == .singleColumnMix {
                // Ruled on top, squared below; the split sits on a whole line.
                let lines = ((h - header) * CGFloat(Self.mixRuledShare) / s).rounded(.down)
                let split = header + lines * s
                ruledBottom = split - s * 0.5
                segments.append(Segment(start: CGPoint(x: left, y: split), end: CGPoint(x: right, y: split), role: .structure))
                var x = left + s
                while x < right - 0.5 {
                    segments.append(Segment(start: CGPoint(x: x, y: split), end: CGPoint(x: x, y: h - s * 1.5), role: .rule))
                    x += s
                }
                var y = split + s
                while y <= h - s * 1.5 + 0.001 {
                    segments.append(Segment(start: CGPoint(x: left, y: y), end: CGPoint(x: right, y: y), role: .rule))
                    y += s
                }
            }
            var y = header + s
            while y <= ruledBottom {
                segments.append(Segment(start: CGPoint(x: left, y: y), end: CGPoint(x: right, y: y), role: .rule))
                y += s
            }
            if template == .threeColumn {
                for i in 1...2 {
                    let x = (left + (right - left) * CGFloat(i) / 3).rounded()
                    segments.append(Segment(start: CGPoint(x: x, y: header), end: CGPoint(x: x, y: h - s * 1.5),
                                            role: .structure))
                }
            }
        }
    }

    /// Y positions of the horizontal ruled lines, top to bottom.
    public var ruleYs: [CGFloat] {
        segments.filter { $0.role == .rule && $0.isHorizontal }.map(\.start.y)
    }

    /// X positions of the vertical ruled lines, left to right.
    public var ruleXs: [CGFloat] {
        segments.filter { $0.role == .rule && $0.isVertical }.map(\.start.x)
    }

    /// Full-width horizontal rules every `step` from `top` while not past `bottom`.
    static func rules(from top: CGFloat, to bottom: CGFloat, step: CGFloat, width: CGFloat) -> [Segment] {
        var out: [Segment] = []
        var y = top
        while y <= bottom {
            out.append(Segment(start: CGPoint(x: 0, y: y), end: CGPoint(x: width, y: y), role: .rule))
            y += step
        }
        return out
    }

    /// Positions every `step` inside `0...length`, centered so both edges get the same leftover.
    /// Positions on the edges themselves are left out.
    static func centered(length: CGFloat, step: CGFloat) -> [CGFloat] {
        let count = Int((length / step).rounded(.down))
        let offset = (length - CGFloat(count) * step) / 2
        var out: [CGFloat] = []
        for i in 0...count {
            let v = offset + CGFloat(i) * step
            if v > 0.5 && v < length - 0.5 { out.append(v) }
        }
        return out
    }
}
