import CoreGraphics
import NibFormat

/// Further templates: two-column, flashcard, math, planner and enclosed papers, drawn in code
/// with Nib's own geometry. Rules are in FORMAT.md section 3.
extension PaperGeometry {
    /// Width of the narrow column of Two Column Left and Right, as a share of the inset width.
    public static let narrowColumnShare: Double = 0.3
    /// Frame inset of the Enclosed papers as a share of the page width, when `margin` is not set.
    public static let enclosedInsetShare: Double = 0.06

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func furtherTemplates(_ template: Paper.Template, s: CGFloat, w: CGFloat, h: CGFloat,
                      margin: Double?) -> ([Segment], [CGPoint]) {
        var out: [Segment] = []
        var dots: [CGPoint] = []
        func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ role: Segment.Role = .rule) {
            out.append(Segment(start: CGPoint(x: x0, y: y0), end: CGPoint(x: x1, y: y1), role: role))
        }
        func box(_ r: CGRect, _ role: Segment.Role = .structure) {
            line(r.minX, r.minY, r.maxX, r.minY, role)
            line(r.maxX, r.minY, r.maxX, r.maxY, role)
            line(r.maxX, r.maxY, r.minX, r.maxY, role)
            line(r.minX, r.maxY, r.minX, r.minY, role)
        }
        /// Rules every `s` from `top + s` while at least half a line above `bottom`.
        func rules(_ x0: CGFloat, _ x1: CGFloat, from top: CGFloat, to bottom: CGFloat) {
            var y = top + s
            while y <= bottom - s * 0.5 + 0.001 { line(x0, y, x1, y); y += s }
        }
        let header = s * CGFloat(headerLines)
        let inset = CGFloat(margin.map { min(max($0, 0), Double(w) / 3) } ?? (Double(w) * columnInsetShare)).rounded()
        let left = inset, right = w - inset
        let bottom = h - s * 1.5

        switch template {
        case .twoColumnLeft, .twoColumnRight:
            line(left, header, right, header, .structure)
            rules(left, right, from: header, to: bottom + s * 0.5)
            let share = template == .twoColumnLeft ? narrowColumnShare : 1 - narrowColumnShare
            let x = (left + (right - left) * CGFloat(share)).rounded()
            line(x, header, x, bottom, .structure)

        case .math:
            line(left, header, right, header, .structure)
            let cells = ((right - left) / s).rounded(.down)
            let gridRight = left + cells * s
            var y = header + s
            while y <= bottom + 0.001 { line(left, y, gridRight, y); y += s }
            let gridBottom = y - s
            var x = left + s
            while x < gridRight + 0.001 { line(x, header, x, gridBottom); x += s }
            line(left + 2 * s, header, left + 2 * s, gridBottom, .structure)

        case .flashcard:
            let gap = s
            let top = s * 2, cardH = ((h - top - s * 2 - gap) / 2).rounded()
            let front = CGRect(x: left, y: top, width: right - left, height: cardH)
            let back = CGRect(x: left, y: top + cardH + gap, width: right - left, height: cardH)
            box(front)
            box(back)
            line(back.minX, back.minY + s * 2, back.maxX, back.minY + s * 2, .structure)
            rules(back.minX + s * 0.5, back.maxX - s * 0.5, from: back.minY + s * 2, to: back.maxY)

        case .weeklyPlannerB:
            line(left, header, right, header, .structure)
            let rowH = (bottom - header) / 7
            let label = (left + (right - left) * 0.18).rounded()
            for i in 0..<7 {
                let top = header + CGFloat(i) * rowH
                line(left, top + rowH, right, top + rowH, .structure)
                rules(label + s * 0.5, right, from: top, to: top + rowH)
            }
            line(label, header, label, bottom, .structure)

        case .monthlyPlannerB:
            line(left, header, right, header, .structure)
            let rowH = (bottom - header) / 31
            var y = header + rowH
            for _ in 0..<31 { line(left, y, right, y); y += rowH }
            for share in [0.1, 0.2] {
                let x = (left + (right - left) * CGFloat(share)).rounded()
                line(x, header, x, bottom, .structure)
            }

        case .enclosed1, .enclosed2, .enclosed3, .enclosed4, .enclosed5, .enclosed6:
            let e = CGFloat(margin.map { min(max($0, 0), Double(w) / 3) } ?? (Double(w) * enclosedInsetShare)).rounded()
            let frame = CGRect(x: e, y: e, width: w - 2 * e, height: h - 2 * e)
            box(frame)
            guard template != .enclosed1 else { break }
            let title = frame.minY + s * 2
            line(frame.minX, title, frame.maxX, title, .structure)
            let pad = s * 0.5
            switch template {
            case .enclosed2:
                rules(frame.minX + pad, frame.maxX - pad, from: title, to: frame.maxY)
            case .enclosed3:
                var y = title + s
                while y < frame.maxY - 0.5 { line(frame.minX, y, frame.maxX, y); y += s }
                var x = frame.minX + s
                while x < frame.maxX - 0.5 { line(x, title, x, frame.maxY); x += s }
            case .enclosed4:
                var y = title + s
                while y < frame.maxY - s * 0.5 {
                    var x = frame.minX + s
                    while x < frame.maxX - s * 0.5 { dots.append(CGPoint(x: x, y: y)); x += s }
                    y += s
                }
            case .enclosed5:
                let cue = (frame.minX + frame.width * 0.28).rounded()
                line(cue, title, cue, frame.maxY, .structure)
                rules(cue + pad, frame.maxX - pad, from: title, to: frame.maxY)
            default:
                let mid = frame.midX.rounded()
                line(mid, title, mid, frame.maxY, .structure)
                rules(frame.minX + pad, mid - pad, from: title, to: frame.maxY)
                rules(mid + pad, frame.maxX - pad, from: title, to: frame.maxY)
            }

        default:
            break
        }
        return (out, dots)
    }
}
