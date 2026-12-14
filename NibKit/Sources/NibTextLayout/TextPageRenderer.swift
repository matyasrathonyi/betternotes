import CoreGraphics
import CoreText
import Foundation
import NibFormat

/// Draws paginated text: PDF pages and bitmaps from the same `PaginatedText`.
public enum TextPageRenderer {
    /// A link to annotate, in page points, y down.
    public struct Link: Sendable, Hashable {
        public let url: URL
        public let rect: CGRect
    }

    /// The whole document as PDF data, one PDF page per page, URL links clickable.
    public static func pdf(_ text: PaginatedText, assets: TextAssets = .none, title: String? = nil) -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return Data() }
        var box = text.setup.pageRect
        var info: [CFString: Any] = [kCGPDFContextCreator: "Nib"]
        if let title { info[kCGPDFContextTitle] = title }
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return Data() }
        let pageHeight = text.setup.paper.h
        for page in text.pages {
            ctx.beginPDFPage(nil)
            let links = draw(page, of: text, in: ctx, assets: assets)
            for link in links {
                let r = link.rect
                ctx.setURL(link.url as CFURL, for: CGRect(x: r.minX, y: pageHeight - r.maxY, width: r.width, height: r.height))
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// One page as an opaque sRGB bitmap, `scale` pixels per point.
    public static func image(_ pageIndex: Int, of text: PaginatedText, scale: Double = 1, assets: TextAssets = .none) -> CGImage? {
        guard text.pages.indices.contains(pageIndex) else { return nil }
        let w = Int((text.setup.paper.w * scale).rounded()), h = Int((text.setup.paper.h * scale).rounded())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(TextLayoutStyle.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        _ = draw(text.pages[pageIndex], of: text, in: ctx, assets: assets)
        return ctx.makeImage()
    }

    /// Draws one page into a context whose user space is the page in points, y up (PDF and bitmap contexts).
    /// Returns the page's links, y down.
    @discardableResult
    public static func draw(_ page: TextPage, of text: PaginatedText, in ctx: CGContext, assets: TextAssets) -> [Link] {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: 0, y: text.setup.paper.h)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let body = text.setup.bodyRect
        var painter = Painter(ctx: ctx, style: text.layout.style, assets: assets)
        for slice in page.slices {
            let b = text.layout.blocks[slice.blockIndex]
            painter.draw(b, units: slice.units, at: CGPoint(x: body.minX, y: body.minY + slice.y), header: slice.header)
        }
        PageBands.draw(page: page.index, pages: text.pages.count, setup: text.setup, in: ctx)
        return painter.links
    }
}

/// Draws measured blocks in a y-down context.
struct Painter {
    let ctx: CGContext
    let style: TextLayoutStyle
    let assets: TextAssets
    var links: [TextPageRenderer.Link] = []

    init(ctx: CGContext, style: TextLayoutStyle, assets: TextAssets) {
        self.ctx = ctx
        self.style = style
        self.assets = assets
    }

    /// Draws units `units` of `b` with the first of them at `origin`.
    /// `header`: a table slice on a later page opens with the repeated first row, that tall (its rows start below it).
    mutating func draw(_ b: TextBlockLayout, units: Range<Int>, at origin: CGPoint, header: Double = 0) {
        guard let lo = units.first else { return }
        let sliceH = b.height(of: units)
        let dy = origin.y - b.unitTops[lo]
        switch b.content {
        case let .text(lines, marker, decoration, markerFont):
            switch decoration {
            case .code:
                fill(CGRect(x: origin.x, y: origin.y - 4, width: b.width, height: sliceH + 8), TextLayoutStyle.codeFill, radius: 8)
            case .quote:
                // 18 pt before the first glyph, as the editor draws it (the block's left edge for a left-aligned quote).
                let barX = origin.x + max(0, (lines.first?.x ?? 18) - 18)
                fill(CGRect(x: barX, y: origin.y + 2, width: 3, height: max(0, sliceH - 4)), TextLayoutStyle.ink, radius: 1.5)
            case .none: break
            }
            for i in units where i < lines.count {
                drawLine(lines[i], x: origin.x + lines[i].x, baseline: dy + lines[i].baseline)
            }
            if lo == 0, let marker, let first = lines.first {
                drawMarker(marker, x: origin.x + first.x - style.listIndent, baseline: dy + first.baseline, font: markerFont)
            }
        case let .table(rows, widths):
            let total = widths.reduce(0, +)
            let x0 = origin.x + (b.width - total)
            // The rows drawn and their tops: the repeated header first on a later page, then the slice's rows.
            var placed: [(row: TableRow, top: Double)] = []
            if header > 0, lo > 0, let first = rows.first { placed.append((first, origin.y)) }
            let rowsTop = origin.y + (placed.isEmpty ? 0 : header)
            for r in units where r < rows.count { placed.append((rows[r], rowsTop + rows[r].top - rows[lo].top)) }
            let top = origin.y
            let height = sliceH + (placed.count > units.count ? header : 0)
            if let first = placed.first, lo == 0 || header > 0 {
                ctx.setFillColor(TextLayoutStyle.headerFill)
                ctx.fill(CGRect(x: x0, y: first.top, width: total, height: first.row.height))
            }
            for (row, rowTop) in placed {
                var x = x0
                for (c, lines) in row.cells.enumerated() where c < widths.count {
                    for l in lines {
                        drawLine(l, x: x + l.x, baseline: rowTop + l.baseline)
                    }
                    x += widths[c]
                }
            }
            ctx.setStrokeColor(TextLayoutStyle.rule)
            ctx.setLineWidth(1)
            ctx.stroke(CGRect(x: x0, y: top, width: total, height: height))
            for (_, rowTop) in placed.dropFirst() {
                ctx.strokeLineSegments(between: [CGPoint(x: x0, y: rowTop), CGPoint(x: x0 + total, y: rowTop)])
            }
            var x = x0
            for w in widths.dropLast() {
                x += w
                ctx.strokeLineSegments(between: [CGPoint(x: x, y: top), CGPoint(x: x, y: top + height)])
            }
        case let .image(asset, size, _):
            let rect = CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
            if let asset, let image = assets.image(asset) {
                ctx.saveGState()
                ctx.translateBy(x: rect.minX, y: rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
                ctx.restoreGState()
            } else {
                fill(rect, TextLayoutStyle.codeFill, radius: 6)
                ctx.setStrokeColor(TextLayoutStyle.rule)
                ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
            }
        case .blank:
            break
        case .divider:
            ctx.setStrokeColor(TextLayoutStyle.rule)
            ctx.setLineWidth(1)
            let y = origin.y + sliceH / 2
            ctx.strokeLineSegments(between: [CGPoint(x: origin.x, y: y), CGPoint(x: origin.x + b.width, y: y)])
        case let .columns(columns, colW, gap):
            for (c, stack) in columns.enumerated() {
                let x = origin.x + Double(c) * (colW + gap)
                for item in stack {
                    draw(item.layout, units: 0..<item.layout.unitCount, at: CGPoint(x: x, y: origin.y + item.top))
                }
            }
        }
    }

    private func fill(_ rect: CGRect, _ color: CGColor, radius: Double) {
        ctx.setFillColor(color)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2),
                           transform: nil))
        ctx.fillPath()
    }

    /// One line with the decorations Core Text does not draw: backgrounds below, underline and strike above.
    private mutating func drawLine(_ l: LaidLine, x: Double, baseline: Double) {
        let runs = CTLineGetGlyphRuns(l.line) as? [CTRun] ?? []
        struct Deco { let x: Double; let w: Double; let attrs: [NSAttributedString.Key: Any]; let font: CTFont? }
        var decos: [Deco] = []
        for run in runs {
            let attrs = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
            guard attrs[.nibUnderline] != nil || attrs[.nibStrike] != nil || attrs[.nibBackground] != nil || attrs[.nibLink] != nil
            else { continue }
            let range = CTRunGetStringRange(run)
            let rx = x + CTLineGetOffsetForStringIndex(l.line, range.location, nil)
            let w = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
            let font = attrs[.ctFont].map { $0 as! CTFont }
            decos.append(Deco(x: rx, w: w, attrs: attrs, font: font))
        }
        for d in decos {
            if let bg = d.attrs[.nibBackground] {
                let a = d.font.map { Double(CTFontGetAscent($0)) } ?? l.ascent
                let de = d.font.map { Double(CTFontGetDescent($0)) } ?? l.descent
                ctx.setFillColor(bg as! CGColor)
                ctx.fill(CGRect(x: d.x, y: baseline - a - 1, width: d.w, height: a + de + 2))
            }
        }
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(l.line, ctx)
        for d in decos {
            let color = d.attrs[.ctColor].map { $0 as! CGColor } ?? TextLayoutStyle.ink
            let thickness = max(0.75, d.font.map { Double(CTFontGetUnderlineThickness($0)) } ?? 1)
            ctx.setFillColor(color)
            if d.attrs[.nibUnderline] != nil || d.attrs[.nibLink] != nil {
                let pos = d.font.map { -Double(CTFontGetUnderlinePosition($0)) } ?? 2
                ctx.fill(CGRect(x: d.x, y: baseline + pos, width: d.w, height: thickness))
            }
            if d.attrs[.nibStrike] != nil {
                let xh = d.font.map { Double(CTFontGetXHeight($0)) } ?? 8
                ctx.fill(CGRect(x: d.x, y: baseline - xh / 2 - thickness / 2, width: d.w, height: thickness))
            }
            if let url = d.attrs[.nibLink] as? URL {
                let a = d.font.map { Double(CTFontGetAscent($0)) } ?? l.ascent
                links.append(.init(url: url, rect: CGRect(x: d.x, y: baseline - a, width: d.w, height: a + l.descent)))
            }
        }
    }

    private func drawMarker(_ marker: Marker, x: Double, baseline: Double, font: CTFont) {
        let midY = baseline - Double(CTFontGetCapHeight(font)) / 2
        switch marker {
        case .bullet:
            ctx.setFillColor(TextLayoutStyle.ink)
            ctx.fillEllipse(in: CGRect(x: x + 9, y: midY - 3, width: 6, height: 6))
        case .number(let n):
            let s = NSAttributedString(string: "\(n).", attributes: [.ctFont: font, .ctColor: TextLayoutStyle.ink])
            ctx.textPosition = CGPoint(x: x + 2, y: baseline)
            CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
        case .check(let checked):
            let box = CGRect(x: x + 3, y: midY - 9, width: 18, height: 18)
            let path = CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)
            if checked {
                ctx.setFillColor(TextLayoutStyle.checkFill)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(TextLayoutStyle.white)
                ctx.setLineWidth(2)
                ctx.move(to: CGPoint(x: box.minX + 4, y: box.midY))
                ctx.addLine(to: CGPoint(x: box.minX + 7.5, y: box.maxY - 4.5))
                ctx.addLine(to: CGPoint(x: box.maxX - 4, y: box.minY + 4.5))
                ctx.strokePath()
            } else {
                ctx.setStrokeColor(TextLayoutStyle.secondary)
                ctx.setLineWidth(1.5)
                ctx.addPath(path)
                ctx.strokePath()
            }
        case .toggle(let collapsed):
            ctx.setFillColor(TextLayoutStyle.ink)
            if collapsed {
                ctx.move(to: CGPoint(x: x + 8, y: midY - 6)); ctx.addLine(to: CGPoint(x: x + 16, y: midY))
                ctx.addLine(to: CGPoint(x: x + 8, y: midY + 6))
            } else {
                ctx.move(to: CGPoint(x: x + 6, y: midY - 4)); ctx.addLine(to: CGPoint(x: x + 18, y: midY - 4))
                ctx.addLine(to: CGPoint(x: x + 12, y: midY + 4))
            }
            ctx.closePath()
            ctx.fillPath()
        }
    }
}
