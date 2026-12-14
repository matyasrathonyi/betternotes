import UIKit
import NibMarkdown

/// Draws what Live Preview puts in place of syntax characters that keep their width: a dot for a list bullet, a box for
/// a task (filled with a check when done), a line for `---`. The characters stay in the storage with a clear colour
/// (`MarkdownAttributes`, `.mdDecoration`); this only paints over them, so caret, selection and bytes are untouched.
nonisolated final class MarkdownLayoutFragment: NSTextLayoutFragment, @unchecked Sendable {
    static let boxSide: CGFloat = 15
    /// Bullets and task boxes in the Mac's own size and colour.
    /// Set once at launch from `InputStyleMode` (main actor); layout fragments draw off it.
    nonisolated(unsafe) static var macMarks = false
    /// The background behind inline code and code blocks (the Mac): 2 % over our page colour, opaque so the rows of a
    /// code block do not darken where they meet.
    static let macCodeBackground = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.059, green: 0.059, blue: 0.069, alpha: 1) : UIColor(white: 0.98, alpha: 1) }

    override var renderingSurfaceBounds: CGRect {
        // A rule, a quote bar and a code background cover the whole line box and the column's width (the code
        // background 8 pt past it), which the glyphs' own bounds may not (a hidden 0.01 pt marker starts the line).
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        // A quote's bar sits left of its indent, which may be where the fragment starts: reach that far back too.
        let reach = 8 + MarkdownAttributes.quoteIndent
        let box = CGRect(x: -reach, y: -1, width: width + 2 * reach, height: layoutFragmentFrame.height + 2)
        return super.renderingSurfaceBounds.union(box)
    }

    /// A grid row wrapped to fit the column (MarkdownTableWrap.swift): its cells as laid out, its characters hidden.
    private var wrappedRow: MDTableWrap.Row? {
        guard let line = textLineFragments.first, line.characterRange.length > 0 else { return nil }
        return line.attributedString.attribute(.mdTableWrap, at: line.characterRange.location, effectiveRange: nil) as? MDTableWrap.Row
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if let row = wrappedRow {
            drawWrapped(row, at: point, in: context)
            return
        }
        drawBlock(at: point, in: context)
        drawIndentGuides(at: point, in: context)
        drawInlineCode(at: point, in: context)
        super.draw(at: point, in: context)
        for item in decorations() {
            let rect = item.rect.offsetBy(dx: point.x, dy: point.y)
            switch item.kind {
            case .bullet:
                // The Mac: a dot, 0.3 em in a light grey, centred on the text's glyph box (not the line's,
                // whose spacing is above the text).
                let d: CGFloat = Self.macMarks ? item.size * 0.3 : max(5, rect.height * 0.28)
                let dot = CGRect(x: rect.midX - d / 2, y: point.y + item.textMidY - d / 2, width: d, height: d)
                context.setFillColor(UIColor.label.withAlphaComponent(Self.macMarks ? 0.33 : 0.75).cgColor)
                context.fillEllipse(in: dot)
            case .box, .boxChecked:
                // The Mac: a box, 1 em with 0.25 em corners and a light grey edge, centred on the text.
                let side = Self.macMarks ? item.size : Self.boxSide
                // The Mac: the 16 px box ends 7.6 px before the text (0.267 em before the marker's hidden run, which
                // ends a space before the text), its 1 px edge inside the box.
                let x = Self.macMarks ? rect.maxX - item.size * 0.267 - side : rect.midX - side / 2
                var box = CGRect(x: x, y: point.y + item.textMidY - side / 2, width: side, height: side)
                if Self.macMarks, item.kind == .box { box = box.insetBy(dx: 0.65, dy: 0.65) }
                let path = UIBezierPath(roundedRect: box, cornerRadius: Self.macMarks ? side * 0.25 : 3.5)
                if item.kind == .boxChecked {
                    context.setFillColor(UIColor.tintColor.cgColor)
                    context.addPath(path.cgPath)
                    context.fillPath()
                    let check = UIBezierPath()
                    check.move(to: CGPoint(x: box.minX + side * 0.24, y: box.minY + side * 0.52))
                    check.addLine(to: CGPoint(x: box.minX + side * 0.43, y: box.minY + side * 0.71))
                    check.addLine(to: CGPoint(x: box.minX + side * 0.77, y: box.minY + side * 0.31))
                    context.setStrokeColor(UIColor.white.cgColor)
                    context.setLineWidth(1.8)
                    context.setLineCap(.round)
                    context.setLineJoin(.round)
                    context.addPath(check.cgPath)
                    context.strokePath()
                } else {
                    context.setStrokeColor(Self.macMarks ? UIColor.label.withAlphaComponent(0.33).cgColor
                                           : UIColor.secondaryLabel.cgColor)
                    context.setLineWidth(1.3)
                    context.addPath(path.cgPath)
                    context.strokePath()
                }
            case .rule:
                let width = textLayoutManager?.textContainer?.size.width ?? rect.width
                let padding = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
                let y = rect.midY.rounded() + 0.5
                context.setStrokeColor(UIColor.separator.cgColor)
                context.setLineWidth(1)
                context.move(to: CGPoint(x: point.x + padding, y: y))
                context.addLine(to: CGPoint(x: point.x + width - padding, y: y))
                context.strokePath()
            case .tableBar:
                break  // `drawBlock`: the row's lines
            case .calloutIcon:
                drawCalloutIcon(item, at: point, in: context)
            }
        }
        drawImages(at: point, in: context)
        drawFoldMark(at: point, in: context)
        drawLinkIcons(at: point, in: context)
    }

    /// The Mac: indentation guides, a 1 px line at 12 % of the text's colour through each nesting tab of a
    /// list item (15.1 px into the tab, under the parent's marker), the item's whole row high.
    private func drawIndentGuides(at point: CGPoint, in context: CGContext) {
        guard Self.macMarks, let line = textLineFragments.first, line.characterRange.length > 1 else { return }
        let s = line.attributedString.string as NSString
        var tabs = 0
        while tabs < line.characterRange.length, s.character(at: line.characterRange.location + tabs) == 9 { tabs += 1 }
        guard tabs > 0, line.attributedString.attribute(.mdListItem, at: line.characterRange.location, effectiveRange: nil) != nil
        else { return }
        let unit = MarkdownAttributes.px * MarkdownAttributes.zoom
        let padding = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
        let left = point.x - layoutFragmentFrame.minX + padding
        context.setFillColor(UIColor.label.withAlphaComponent(0.12).cgColor)
        for k in 0..<tabs {
            context.fill(CGRect(x: left + (12 + 36 * CGFloat(k) + 3.1) * unit, y: point.y, width: unit,
                                height: layoutFragmentFrame.height))
        }
    }

    /// Inline code's background (the Mac, `.mdInlineCode`): one rounded box per run and line, from the token's first
    /// unit to the end of its last one's padding kern, 0.15 em of the code font above and below its glyphs, 4 pt
    /// corners.
    private func drawInlineCode(at point: CGPoint, in context: CGContext) {
        for line in textLineFragments {
            let s = line.attributedString
            let range = line.characterRange
            guard range.length > 0 else { continue }
            s.enumerateAttribute(.mdInlineCode, in: range) { value, r, _ in
                guard let size = value as? CGFloat, size > 1 else { return }
                let b = line.typographicBounds
                let x0 = line.locationForCharacter(at: r.location).x
                let x1 = line.locationForCharacter(at: r.location + r.length).x
                guard x1 > x0 + 0.5 else { return }
                let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
                let baseline = b.minY + line.glyphOrigin.y
                let pad = size * 0.15
                let rect = CGRect(x: point.x + b.minX + x0, y: point.y + baseline - font.ascender - pad,
                                  width: x1 - x0, height: font.ascender - font.descender + 2 * pad)
                context.setFillColor(Self.macCodeBackground.cgColor)
                context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 4).cgPath)
                context.fillPath()
            }
        }
    }

    /// An external link's icon (the Mac, `.mdLinkIcon` on the link's hidden last unit): a box open at its top right with
    /// an arrow leaving it, light grey, in the kern after the text, its top 0.25 em below the text's.
    private func drawLinkIcons(at point: CGPoint, in context: CGContext) {
        for line in textLineFragments {
            let s = line.attributedString
            let range = line.characterRange
            guard range.length > 0 else { continue }
            s.enumerateAttribute(.mdLinkIcon, in: range) { value, r, _ in
                guard let side = value as? CGFloat, side > 1 else { return }
                let b = line.typographicBounds
                // The room starts after the last unit's own glyph (none when hidden): measured from the unit's start,
                // as the location after it did not land where the kerned glyphs are drawn (seen in captures).
                let unitFont = s.attribute(.font, at: r.location, effectiveRange: nil) as? UIFont
                let unit = (s.string as NSString).substring(with: NSRange(location: r.location, length: 1)) as NSString
                let advance = unitFont.map { unit.size(withAttributes: [.font: $0]).width } ?? 0
                let end = line.locationForCharacter(at: r.location).x + advance
                var textSize = side / 0.825
                if r.location > range.location,
                   let f = s.attribute(.font, at: r.location - 1, effectiveRange: nil) as? UIFont, f.pointSize > 1 {
                    textSize = f.pointSize
                }
                let font = UIFont.systemFont(ofSize: textSize)
                let top = b.minY + line.glyphOrigin.y - font.ascender + textSize * 0.25
                let room = s.attribute(.kern, at: r.location, effectiveRange: nil) as? CGFloat ?? textSize * 0.9
                let box = CGRect(x: point.x + b.minX + end + (room - side) / 2,
                                 y: point.y + top, width: side, height: side).insetBy(dx: side * 0.12, dy: side * 0.12)
                let p = UIBezierPath()
                let gap = box.width * 0.45
                // The box: from the top edge's left part round the left and bottom to the right edge's lower part.
                p.move(to: CGPoint(x: box.minX + gap, y: box.minY))
                p.addLine(to: CGPoint(x: box.minX, y: box.minY))
                p.addLine(to: CGPoint(x: box.minX, y: box.maxY))
                p.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                p.addLine(to: CGPoint(x: box.maxX, y: box.maxY - gap))
                // The arrow from the middle to the top right corner, with its head.
                let tip = CGPoint(x: box.maxX + side * 0.06, y: box.minY - side * 0.06)
                p.move(to: CGPoint(x: box.midX - side * 0.04, y: box.midY + side * 0.04))
                p.addLine(to: tip)
                p.move(to: CGPoint(x: tip.x - side * 0.34, y: tip.y))
                p.addLine(to: tip)
                p.addLine(to: CGPoint(x: tip.x, y: tip.y + side * 0.34))
                context.setStrokeColor(UIColor.label.withAlphaComponent(0.45).cgColor)
                context.setLineWidth(max(1, side * 0.1))
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.addPath(p.cgPath)
                context.strokePath()
            }
        }
    }

    /// The "…" after a folded line (`.mdFoldEnd` on its last character, MarkdownFolds.swift): light grey, in the
    /// line's text size, 8 Mac points after the text, on its baseline.
    private func drawFoldMark(at point: CGPoint, in context: CGContext) {
        for line in textLineFragments {
            let s = line.attributedString
            let range = line.characterRange
            guard range.length > 0 else { continue }
            s.enumerateAttribute(.mdFoldEnd, in: range) { value, r, stop in
                guard value != nil else { return }
                var size: CGFloat = 0
                s.enumerateAttribute(.font, in: range) { f, _, _ in size = max(size, (f as? UIFont)?.pointSize ?? 0) }
                guard size > 1 else { return }
                let font = UIFont.systemFont(ofSize: size)
                let b = line.typographicBounds
                let x = b.minX + line.locationForCharacter(at: r.location + r.length).x + 8 / 0.77
                let y = b.minY + line.glyphOrigin.y - font.ascender
                let mark = NSAttributedString(string: "\u{2026}", attributes: [
                    .font: font, .foregroundColor: UIColor.label.withAlphaComponent(0.33),
                ])
                UIGraphicsPushContext(context)
                mark.draw(at: CGPoint(x: point.x + x, y: point.y + y))
                UIGraphicsPopContext()
                stop.pointee = true
            }
        }
    }

    /// Pictures over image tokens' first units (`.mdImage`): from the unit's left edge, as wide as its kern, inside the
    /// line the picture makes tall.
    private func drawImages(at point: CGPoint, in context: CGContext) {
        for line in textLineFragments {
            let s = line.attributedString
            let range = line.characterRange
            guard range.length > 0 else { continue }
            s.enumerateAttribute(.mdImage, in: range) { value, r, _ in
                guard let mark = value as? MarkdownImageMark else { return }
                let b = line.typographicBounds
                let x = b.minX + line.locationForCharacter(at: r.location).x
                // On the line's bottom; an inline formula on the baseline instead.
                var top = b.maxY - MarkdownImageMark.pad - mark.size.height
                if let descent = mark.descent { top = b.minY + line.glyphOrigin.y + descent - mark.size.height }
                let rect = CGRect(x: point.x + x, y: point.y + top, width: mark.size.width, height: mark.size.height)
                UIGraphicsPushContext(context)
                mark.draw(in: rect)
                UIGraphicsPopContext()
            }
        }
    }

    /// A code block's background across the column, or a quote's bar left of its indent, for this paragraph.
    private func drawBlock(at point: CGPoint, in context: CGContext) {
        drawCalloutBox(at: point, in: context)
        guard let line = textLineFragments.first, line.characterRange.length > 0,
              let raw = line.attributedString.attribute(.mdBlock, at: line.characterRange.location, effectiveRange: nil) as? String,
              let kind = MarkdownBlockDecoration(rawValue: raw) else { return }
        // The lines' own boxes, not the fragment frame: a paragraph that starts with a hidden 0.01 pt marker can report
        // a frame shorter than its text.
        var top = CGFloat.greatestFiniteMagnitude, bottom = -CGFloat.greatestFiniteMagnitude
        for l in textLineFragments {
            let b = l.typographicBounds
            top = min(top, b.minY)
            bottom = max(bottom, b.maxY)
        }
        top = min(top, 0)
        bottom = max(bottom, layoutFragmentFrame.height)
        guard bottom - top > 1 else { return }
        let padding = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        switch kind {
        case .code:
            // The Mac: the background spans the readable column exactly, the text 16 px in from it.
            // The fragment starts at the text's indent there, so measure from the container's edge.
            let out: CGFloat = Self.macMarks ? 0 : 8
            let left = Self.macMarks ? point.x - layoutFragmentFrame.minX : point.x
            // The Mac's opaque background reaches 1 pt into the next row, so rows on fractional points leave no seam.
            let r = CGRect(x: left + padding - out, y: point.y + top, width: width - 2 * padding + 2 * out,
                           height: bottom - top + (Self.macMarks ? 1 : 0))
            context.setFillColor(Self.macMarks ? Self.macCodeBackground.cgColor
                                 : UIColor(red: 0.47, green: 0.47, blue: 0.5, alpha: 0.09).cgColor)
            context.fill(r)
        case .quote:
            // The quote's text starts one indent in from the column edge, whether the fragment or its lines carry the
            // indent: the bar goes one indent left of the first character (the hidden `>`), at the column edge.
            if Self.macMarks {
                // The Mac: the bar, 2 px in the accent colour (our links' indigo) on the column's edge.
                let r = CGRect(x: point.x - layoutFragmentFrame.minX + padding, y: point.y + top,
                               width: 2 * MarkdownAttributes.px * MarkdownAttributes.zoom, height: bottom - top)
                context.setFillColor(MarkdownAttributes.accentColor.cgColor)
                context.fill(r)
                return
            }
            let first = line.typographicBounds.minX + line.locationForCharacter(at: line.characterRange.location).x
            let r = CGRect(x: point.x + first - MarkdownAttributes.quoteIndent + 1, y: point.y + top, width: 3,
                           height: bottom - top)
            context.setFillColor(UIColor(red: 0.47, green: 0.47, blue: 0.5, alpha: 0.45).cgColor)
            context.fill(r)
        case .tableHeader, .tableRow:
            // The Mac: the room above and below the table (`MarkdownAttributes.tableMargin`) is outside the grid.
            if Self.macMarks, let p = line.attributedString.attribute(.paragraphStyle, at: line.characterRange.location,
                                                                         effectiveRange: nil) as? NSParagraphStyle {
                let pad = 4.5 * MarkdownAttributes.px * MarkdownAttributes.zoom
                if p.paragraphSpacingBefore > pad + 1 { top += p.paragraphSpacingBefore - pad }
                if p.paragraphSpacing > pad + 1 { bottom -= p.paragraphSpacing - pad }
            }
            drawTableRow(header: kind == .tableHeader, line: line, top: top, bottom: bottom, at: point, in: context)
        }
    }

    /// A callout line's part of its box (`MarkdownCallouts`): the column's width, rounded at the box's top and bottom.
    private func drawCalloutBox(at point: CGPoint, in context: CGContext) {
        guard let line = textLineFragments.first, line.characterRange.length > 0,
              let c = MarkdownCallouts.parse(line.attributedString.attribute(.mdCallout, at: line.characterRange.location,
                                                                             effectiveRange: nil)) else { return }
        let padding = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        let left = point.x - layoutFragmentFrame.minX + padding
        // One point past the frame at a join with the next or previous line, so rounding leaves no gap.
        let up: CGFloat = c.first ? 0 : 1, down: CGFloat = c.last ? 0 : 1
        let r = CGRect(x: left, y: point.y - up, width: width - 2 * padding, height: layoutFragmentFrame.height + up + down)
        var corners: UIRectCorner = []
        if c.first { corners.formUnion([.topLeft, .topRight]) }
        if c.last { corners.formUnion([.bottomLeft, .bottomRight]) }
        let path = UIBezierPath(roundedRect: r, byRoundingCorners: corners,
                                cornerRadii: CGSize(width: MarkdownCallouts.corner, height: MarkdownCallouts.corner))
        context.setFillColor(MarkdownCallouts.fill(c.kind).cgColor)
        context.addPath(path.cgPath)
        context.fillPath()
    }

    /// The callout's icon, and its default title, in the header's `[!type]` run.
    private func drawCalloutIcon(_ item: Item, at point: CGPoint, in context: CGContext) {
        guard let c = item.callout else { return }
        let rect = item.rect.offsetBy(dx: point.x, dy: point.y)
        let size = item.size
        let color = MarkdownCallouts.color(c.kind)
        let config = UIImage.SymbolConfiguration(pointSize: size * 0.8, weight: .semibold)
        UIGraphicsPushContext(context)
        if c.kind == .note, MarkdownCallouts.calloutEm != nil {
            // The Mac: an outlined pencil in the icon's 1 em box (the system's pencil is a bare stroke at this size).
            Self.strokePencil(in: CGRect(x: rect.minX, y: rect.midY - size / 2, width: size, height: size), color: color,
                              context: context)
        } else if let icon = UIImage(systemName: MarkdownCallouts.symbol(c.kind), withConfiguration: config)?
            .withTintColor(color, renderingMode: .alwaysOriginal) {
            let s = icon.size
            icon.draw(in: CGRect(x: rect.minX + (size - s.width) / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
        }
        if let title = c.defaultTitle {
            let font = MarkdownCallouts.titleFont(size)
            let t = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
            let h = t.size().height
            t.draw(at: CGPoint(x: rect.minX + size + MarkdownCallouts.iconGap, y: rect.midY - h / 2))
        }
        UIGraphicsPopContext()
    }

    /// A pencil outline from the box's lower left (the point) to its upper right, with a band near the top end.
    static func strokePencil(in box: CGRect, color: UIColor, context: CGContext) {
        let b = box.insetBy(dx: box.width * 0.1, dy: box.height * 0.1)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: b.minX + x * b.width, y: b.minY + y * b.height) }
        let half: CGFloat = 0.13 / 2.squareRoot()
        let path = UIBezierPath()
        path.move(to: p(0.02, 0.98))
        path.addLine(to: p(0.2 + half, 0.8 + half))
        path.addLine(to: p(0.86 + half, 0.14 + half))
        path.addLine(to: p(0.86 - half, 0.14 - half))
        path.addLine(to: p(0.2 - half, 0.8 - half))
        path.close()
        path.move(to: p(0.7 + half, 0.3 + half))
        path.addLine(to: p(0.7 - half, 0.3 - half))
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(max(1, box.width * 0.09))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path.cgPath)
        context.strokePath()
    }

    /// A wrapped grid row: its cells' lines of text, a line at each column boundary, one below the row and, for the
    /// header, one above. The row's own (hidden) glyphs are not drawn.
    private func drawWrapped(_ row: MDTableWrap.Row, at point: CGPoint, in context: CGContext) {
        let padding = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
        let top = textLineFragments.first?.typographicBounds.minY ?? 0
        let origin = CGPoint(x: point.x - layoutFragmentFrame.minX + padding, y: point.y + top)
        func px(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 + 0.25 }
        context.saveGState()
        // A card (a wide table on the phone): a rounded fill under a body row's lines.
        if row.stacked, !row.header {
            let card = CGRect(x: origin.x + (row.bars.first ?? 0), y: origin.y,
                              width: (row.bars.last ?? 0) - (row.bars.first ?? 0), height: row.cardHeight)
            context.setFillColor(UIColor.secondarySystemBackground.resolvedColor(with: .current).cgColor)
            context.addPath(UIBezierPath(roundedRect: card, cornerRadius: 10).cgPath)
            context.fillPath()
        }
        // Backgrounds of runs that have one (inline code, a highlight), under their text.
        for cell in row.cells {
            for line in cell.lines {
                for run in (CTLineGetGlyphRuns(line.line) as? [CTRun]) ?? [] {
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    guard let fill = attrs[NSAttributedString.Key.backgroundColor] as? UIColor else { continue }
                    let sr = CTRunGetStringRange(run)
                    let x0 = CTLineGetOffsetForStringIndex(line.line, sr.location, nil)
                    let x1 = CTLineGetOffsetForStringIndex(line.line, sr.location + sr.length, nil)
                    context.setFillColor(fill.resolvedColor(with: .current).cgColor)
                    context.fill(CGRect(x: origin.x + line.origin.x + x0, y: origin.y + line.top, width: x1 - x0, height: line.bottom - line.top))
                }
            }
        }
        // Each run in its own colour, resolved for the appearance UIKit draws the view in (the text takes its colour from the
        // context: `coloursFromContext`).
        let traits = UITraitCollection.current
        context.textMatrix = .identity
        for cell in row.cells {
            for line in cell.lines {
                context.saveGState()
                context.translateBy(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
                context.scaleBy(x: 1, y: -1)
                for run in (CTLineGetGlyphRuns(line.line) as? [CTRun]) ?? [] {
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    let colour = attrs[NSAttributedString.Key.foregroundColor] as? UIColor ?? .label
                    context.setFillColor(colour.resolvedColor(with: traits).cgColor)
                    context.textPosition = .zero
                    CTRunDraw(run, context, CFRange(location: 0, length: 0))
                }
                context.restoreGState()
            }
        }
        if row.stacked {
            // A card's header names and the dots between the header row's names, in the secondary colour; no grid.
            let secondary = UIColor.secondaryLabel.resolvedColor(with: traits).cgColor
            for line in row.labels {
                context.saveGState()
                context.translateBy(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
                context.scaleBy(x: 1, y: -1)
                for run in (CTLineGetGlyphRuns(line.line) as? [CTRun]) ?? [] {
                    context.setFillColor(secondary)
                    context.textPosition = .zero
                    CTRunDraw(run, context, CFRange(location: 0, length: 0))
                }
                context.restoreGState()
            }
            context.restoreGState()
            return
        }
        context.setStrokeColor(UIColor.separator.cgColor)
        context.setLineWidth(1)
        let lo = origin.x + (row.bars.first ?? 0), hi = origin.x + (row.bars.last ?? 0)
        let y0 = origin.y, y1 = origin.y + row.height
        if row.header {
            context.move(to: CGPoint(x: lo, y: px(y0)))
            context.addLine(to: CGPoint(x: hi, y: px(y0)))
        }
        context.move(to: CGPoint(x: lo, y: px(y1)))
        context.addLine(to: CGPoint(x: hi, y: px(y1)))
        for x in row.bars {
            context.move(to: CGPoint(x: px(origin.x + x), y: y0))
            context.addLine(to: CGPoint(x: px(origin.x + x), y: y1))
        }
        context.strokePath()
        context.restoreGState()
    }

    /// A row of a table's grid: a line at each pipe (its centre; a pipe's own width, not the padding after it), one
    /// below the row and, for the header, one above. A row without a pipe at an end reaches its text's end there.
    private func drawTableRow(header: Bool, line: NSTextLineFragment, top: CGFloat, bottom: CGFloat, at point: CGPoint,
                              in context: CGContext) {
        let s = line.attributedString
        let range = line.characterRange
        var bars: [CGFloat] = []
        s.enumerateAttribute(.mdDecoration, in: range) { value, r, _ in
            guard value as? String == MarkdownDecoration.tableBar.rawValue else { return }
            for k in r.location..<(r.location + r.length) {
                let font = s.attribute(.font, at: k, effectiveRange: nil) as? UIFont ?? .systemFont(ofSize: 17)
                let advance = ("|" as NSString).size(withAttributes: [.font: font]).width
                bars.append(line.typographicBounds.minX + line.locationForCharacter(at: k).x + advance / 2)
            }
        }
        let b = line.typographicBounds
        // The row's text ends before its line break.
        var last = range.location + range.length
        let str = s.string as NSString
        while last > range.location, [10, 13].contains(Int(str.character(at: last - 1))) { last -= 1 }
        let startX = b.minX + line.locationForCharacter(at: range.location).x
        let endX = b.minX + line.locationForCharacter(at: last).x
        let firstIsBar = range.length > 0 && str.character(at: range.location) == 124
        let lastIsBar = last > range.location && str.character(at: last - 1) == 124
        let lo = firstIsBar ? (bars.first ?? startX) : startX
        let hi = lastIsBar ? (bars.last ?? endX) : endX
        func px(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 + 0.25 }
        context.setStrokeColor(UIColor.separator.cgColor)
        context.setLineWidth(1)
        let y0 = point.y + top, y1 = point.y + bottom
        if header {
            context.move(to: CGPoint(x: point.x + lo, y: px(y0)))
            context.addLine(to: CGPoint(x: point.x + hi, y: px(y0)))
        }
        context.move(to: CGPoint(x: point.x + lo, y: px(y1)))
        context.addLine(to: CGPoint(x: point.x + hi, y: px(y1)))
        for x in bars {
            context.move(to: CGPoint(x: px(point.x + x), y: y0))
            context.addLine(to: CGPoint(x: px(point.x + x), y: y1))
        }
        context.strokePath()
    }

    struct Item {
        var kind: MarkdownDecoration
        /// In the fragment's coordinates: the decorated characters' run on its line.
        var rect: CGRect
        /// A callout icon's line, and the body size it is drawn at.
        var callout: MDCalloutLine? = nil
        var size: CGFloat = 17
        /// The middle of the run's glyph box (ascender to descender) in the fragment's coordinates: where a bullet or a
        /// box is centred on the text.
        var textMidY: CGFloat = 0
    }

    /// The decorated runs of this paragraph, one rect per run and line.
    func decorations() -> [Item] {
        var out: [Item] = []
        for line in textLineFragments {
            let s = line.attributedString
            let range = line.characterRange
            guard range.length > 0 else { continue }
            s.enumerateAttribute(.mdDecoration, in: range) { value, r, _ in
                guard let raw = value as? String, let kind = MarkdownDecoration(rawValue: raw) else { return }
                let x0 = line.locationForCharacter(at: r.location).x
                let x1 = line.locationForCharacter(at: r.location + r.length).x
                let b = line.typographicBounds
                var item = Item(kind: kind, rect: CGRect(x: b.minX + x0, y: b.minY, width: max(1, x1 - x0), height: b.height))
                item.textMidY = b.midY
                if Self.macMarks, let font = s.attribute(.font, at: r.location, effectiveRange: nil) as? UIFont, font.pointSize > 1 {
                    item.size = font.pointSize
                    item.textMidY = b.minY + line.glyphOrigin.y - (font.ascender + font.descender) / 2
                }
                if kind == .calloutIcon {
                    item.callout = MarkdownCallouts.parse(s.attribute(.mdCallout, at: r.location, effectiveRange: nil))
                    // The header's text after the marker, or the body size: what the icon matches.
                    let after = r.location + r.length
                    let font = after < range.location + range.length ? s.attribute(.font, at: after, effectiveRange: nil) as? UIFont : nil
                    item.size = font?.pointSize ?? 17
                }
                out.append(item)
            }
        }
        return out
    }
}
