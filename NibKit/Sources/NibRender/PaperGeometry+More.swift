import CoreGraphics
import NibFormat

/// More templates: planners, music, columns and graph papers.
/// Geometry rules are in FORMAT.md section 3.
extension PaperGeometry {
    /// Default staff line gap of the music papers, in points.
    public static let staffGap: Double = 7

    static func more(_ template: Paper.Template, s: CGFloat, w: CGFloat, h: CGFloat,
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
        let inset = CGFloat(margin.map { min(max($0, 0), Double(w) / 3) } ?? (Double(w) * columnInsetShare)).rounded()
        let left = inset, right = w - inset
        let header = s * CGFloat(headerLines)

        switch template {
        case .twoColumn, .accounting:
            line(left, header, right, header, .structure)
            var y = header + s
            while y <= h - s * 1.5 { line(left, y, right, y); y += s }
            let shares: [CGFloat] = template == .twoColumn ? [0.5] : [0.15, 0.7, 0.85]
            for share in shares {
                let x = (left + (right - left) * share).rounded()
                line(x, header, x, h - s * 1.5, .structure)
            }

        case .todos:
            line(left, header, right, header, .structure)
            let pitch = s * 1.5, side = (s * 0.6).rounded()
            var y = header + pitch
            while y <= h - s * 1.5 {
                box(CGRect(x: left, y: y - side - s * 0.2, width: side, height: side))
                line(left + side + s, y, right, y)
                y += pitch
            }

        case .weeklyPlanner:
            line(left, header, right, header, .structure)
            let top = header + s * 0.5, bottom = h - s * 1.5
            let colW = (right - left) / 2, rowH = (bottom - top) / 4
            for row in 0..<4 {
                for col in 0..<2 {
                    let r = CGRect(x: left + CGFloat(col) * colW, y: top + CGFloat(row) * rowH, width: colW, height: rowH)
                    box(r)
                    var y = r.minY + s
                    while y < r.maxY - s * 0.5 { line(r.minX, y, r.maxX, y); y += s }
                }
            }

        case .monthlyPlanner:
            let side = (w * 0.05).rounded()
            line(side, header, w - side, header, .structure)
            let strip = header + s, bottom = h - s * 1.5
            let colW = (w - side * 2) / 7, rowH = (bottom - strip) / 5
            line(side, strip, w - side, strip, .structure)
            for c in 0...7 {
                let x = side + CGFloat(c) * colW
                line(x, header, x, bottom, .structure)
            }
            for r in 1...5 {
                let y = strip + CGFloat(r) * rowH
                line(side, y, w - side, y, .structure)
            }

        case .music, .guitarTab, .guitarScore:
            // `s` here is the gap between staff lines (the catalogue uses `staffGap`).
            let g = s
            func staff(_ top: CGFloat, lines: Int) {
                for i in 0..<lines { line(left, top + CGFloat(i) * g, right, top + CGFloat(i) * g) }
                let bottom = top + CGFloat(lines - 1) * g
                line(left, top, left, bottom, .structure)
                line(right, top, right, bottom, .structure)
            }
            var y = g * 6
            switch template {
            case .music:
                while y + 4 * g <= h - g * 4 { staff(y, lines: 5); y += 4 * g + 6 * g }
            case .guitarTab:
                while y + 5 * g <= h - g * 4 { staff(y, lines: 6); y += 5 * g + 5 * g }
            default:
                // 5-line staff, 3g gap, 6-line tab: 4g + 3g + 5g tall, then 6g to the next pair.
                while y + 12 * g <= h - g * 4 {
                    staff(y, lines: 5)
                    staff(y + 7 * g, lines: 6)
                    y += 12 * g + 6 * g
                }
            }

        case .engineering:
            let xs = centered(length: w, step: s), ys = centered(length: h, step: s)
            for (i, x) in xs.enumerated() { line(x, 0, x, h, i % 5 == 0 ? .structure : .rule) }
            for (i, y) in ys.enumerated() { line(0, y, w, y, i % 5 == 0 ? .structure : .rule) }

        case .isometric:
            let rowStep = s * 0.8660254
            var row = 0
            var y = rowStep
            while y < h - 0.5 {
                var x = row % 2 == 0 ? s / 2 : s
                while x < w - 0.5 { dots.append(CGPoint(x: x, y: y)); x += s }
                y += rowStep
                row += 1
            }

        default:
            break
        }
        return (out, dots)
    }
}
