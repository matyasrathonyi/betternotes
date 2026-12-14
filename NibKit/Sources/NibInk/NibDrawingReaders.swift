import CoreGraphics
import Foundation
import NibStroke
import NibInkFile

/// The page's ink for its readers (export, search and OCR, audio replay), straight from
/// Nib's own page model (`NibDrawing`), with no PencilKit step. Each reader draws what the old one drew from the tagged
/// `PKDrawing` form, whose strokes were all engine strokes (a page stores only Nib Ink): the export and replay
/// image through `drawVector`, the OCR raster as plain dark lines, the open `nib.ink` document with the same members.

extension EngineInk {
    /// The strokes as one image (export, audio replay), as `image(of: PKDrawing, ...)` draws a page of engine strokes:
    /// vectors through `drawVector`, `rect` in page points, `rect.size * scale` pixels, sRGB, transparent where there is
    /// no ink. A stroke whose mask leaves nothing draws nothing.
    public static func image(of strokes: [EngineStroke], rect: CGRect, scale: CGFloat) -> CGImage? {
        let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if !strokes.isEmpty {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            drawVector(strokes, in: ctx)
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    /// `image(of:rect:scale:)` of a page.
    public static func image(of d: NibDrawing, rect: CGRect, scale: CGFloat) -> CGImage? {
        image(of: d.strokes, rect: rect, scale: scale)
    }
}

/// The page's handwriting drawn for text recognition (search, the PDF export's text layer): every stroke but the
/// highlighter's, as plain black lines on white, grey, page points with y down. Each stroke's centre line through its
/// stored points (dashes drawn solid), clipped to its eraser mask, at the width PencilKit's monoline was given for it
/// (`EngineInk.pencilKitSize`, clamped to 1.5...8 pt), as the raster made from the tagged PencilKit strokes was.
public enum InkOCRRaster {
    /// The strokes recognition reads: all but the highlighter's (a highlight over words is not writing).
    public static func readable(_ strokes: [EngineStroke]) -> [EngineStroke] {
        strokes.filter { $0.tool != .highlighter && !$0.points.isEmpty && !($0.mask?.path.isEmpty ?? false) }
    }

    /// The box of the strokes as drawn (page points), null for none.
    public static func bounds(_ strokes: [EngineStroke]) -> CGRect {
        strokes.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    /// The raster of `strokes` over `rect` (page points) at `scale` pixels per point; nil when it would be empty or
    /// over 40 million pixels.
    public static func image(_ strokes: [EngineStroke], in rect: CGRect, scale: CGFloat) -> CGImage? {
        let width = Int((rect.width * scale).rounded(.up)), height = Int((rect.height * scale).rounded(.up))
        guard width > 0, height > 0, width * height < 40_000_000,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for e in strokes {
            let pts = e.pagePoints
            guard let first = pts.first else { continue }
            ctx.saveGState()
            if let mask = e.pageMaskPath {
                ctx.addPath(mask)
                ctx.clip()
            }
            let maxR = pts.reduce(0) { max($0, $1.r) }
            let width = max(1.5, min(EngineInk.pencilKitSize(radius: maxR), 8))
            ctx.setLineWidth(width)
            if pts.count == 1 {
                ctx.fillEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width))
            } else {
                ctx.move(to: CGPoint(x: first.x, y: first.y))
                for p in pts.dropFirst() { ctx.addLine(to: CGPoint(x: p.x, y: p.y)) }
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }
}

// MARK: - Open ink (nib.ink)

extension NibInkExporter {
    /// The page as an open `nib.ink` v1 document (FORMAT.md section 7), from Nib's own model: each stroke with the
    /// members the tagged PencilKit stroke carried (`EngineInk.encode`): the `.monoline` ink in the stroke's colour,
    /// the identity transform (points and mask in page space), the tag as `randomSeed`, the creation date, the mask, and
    /// one row per stored point. Point values are the model's own (on the ink file's grid), not PencilKit's getter
    /// values, which differ from them by less than PencilKit's own step (Float32 positions and sizes, the 0.001 force
    /// step, the 2 pi / 65535 azimuth and (pi / 2) / 65535 altitude steps, measured in `NibDrawingReadersTests`).
    public static func document(from d: NibDrawing) -> NibInkDocument {
        var out: [NibInkStroke] = []
        out.reserveCapacity(d.count)
        for (e, date) in zip(d.strokes, d.dates) where !e.points.isEmpty && !(e.mask?.path.isEmpty ?? false) {
            out.append(stroke(from: e, createdAt: date))
        }
        return NibInkDocument(strokes: out)
    }

    /// One engine stroke as a `nib.ink` stroke (see `document(from:)`).
    public static func stroke(from e: EngineStroke, createdAt: Date) -> NibInkStroke {
        let ratio = e.nibRatio
        let rows: [[Double]] = e.pagePoints.map { p in
            let w = Double(EngineInk.pencilKitSize(radius: p.r))
            return [p.x, p.y, p.t, w, w, 1, p.force, p.azimuth, p.altitude, ratio, 0]
        }
        let c = e.color
        return NibInkStroke(
            id: UUID().uuidString,
            ink: monolineInk,
            rgba: [c.r, c.g, c.b, c.a],
            colorSpace: "extendedSRGB",
            transform: [1, 0, 0, 1, 0, 0],
            randomSeed: EngineInk.seed(for: e.tool, dash: EngineInk.storedDash(e), masked: e.mask != nil, shape: e.shape),
            createdAt: createdAt.timeIntervalSince1970,
            mask: e.pageMaskPath.map(elements(of:)),
            points: NibInkPoints(values: rows))
    }

    /// PencilKit's identifier of the ink every engine stroke is stored with (`PKInk.InkType.monoline`).
    public static let monolineInk = "com.apple.ink.monoline"
}

extension NibDrawing {
    /// This page as an open `nib.ink` document (`NibInkExporter.document(from:)`).
    public var nibInkDocument: NibInkDocument { NibInkExporter.document(from: self) }

    /// The engine strokes of a `nib.ink` document (the inverse of `nibInkDocument`): each stroke whose `randomSeed`
    /// carries the engine tag, its points and mask on the ink file's grid, as `EngineInk.decode` reads a tagged
    /// PencilKit stroke. Other strokes (PencilKit inks from older exports) are left out and counted in `dropped`.
    public static func fromNibInk(_ doc: NibInkDocument) -> (drawing: NibDrawing, dropped: Int) {
        var strokes: [EngineStroke] = [], dates: [Date] = []
        var dropped = 0
        for s in doc.strokes {
            guard let e = engineStroke(s) else { dropped += 1; continue }
            strokes.append(e)
            dates.append(Date(timeIntervalSince1970: s.createdAt))
        }
        return (NibDrawing(strokes: strokes, dates: dates), dropped)
    }

    static func engineStroke(_ s: NibInkStroke) -> EngineStroke? {
        guard let tool = EngineInk.tool(forSeed: s.randomSeed), s.ink == NibInkExporter.monolineInk || s.ink == "com.apple.ink.pen",
              s.mask == nil || EngineInk.masked(forSeed: s.randomSeed) else { return nil }
        let rows = s.points.points
        guard let first = rows.first else { return nil }
        let ratio = tool == .fountainPen || tool == .brushPen ? first.secondaryScale : 1
        let nib = ratio > 0 && ratio < 1 ? InkGrid.snappedNibRatio(ratio) : 1
        let keep = InkGrid.pose(for: tool, nibRatio: nib)
        let pts = rows.map { p in
            InkGrid.snapped(StrokePoint(x: p.x, y: p.y, t: p.t, r: EngineInk.radius(pencilKitSize: CGFloat(p.w)),
                                        force: p.force, altitude: p.altitude, azimuth: p.azimuth), keep: keep)
        }
        let rs = pts.map(\.r)
        let median = rs.min() == rs.max() ? rs[0] : rs.sorted()[rs.count / 2]
        let t = s.transform
        let color = InkGrid.snapped(NibStroke.InkColor(r: s.rgba[0], g: s.rgba[1], b: s.rgba[2], a: s.rgba[3]))
        return EngineStroke(tool: tool, color: color, width: 2 * median / BallPen.widthFactor, points: pts,
                            transform: CGAffineTransform(a: t[0], b: t[1], c: t[2], d: t[3], tx: t[4], ty: t[5]),
                            nibRatio: nib, dash: EngineInk.dash(forSeed: s.randomSeed),
                            mask: s.mask.map { InkMaskPath(EngineInk.maskRead(path(of: $0))) },
                            shape: EngineInk.shape(forSeed: s.randomSeed))
    }

    static func path(of elements: [NibInkPathElement]) -> CGPath {
        let p = CGMutablePath()
        for el in elements {
            switch el {
            case .move(let x, let y): p.move(to: CGPoint(x: x, y: y))
            case .line(let x, let y): p.addLine(to: CGPoint(x: x, y: y))
            case .quad(let cx, let cy, let x, let y): p.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
            case .curve(let ax, let ay, let bx, let by, let x, let y):
                p.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: ax, y: ay), control2: CGPoint(x: bx, y: by))
            case .close: p.closeSubpath()
            }
        }
        return p
    }
}
