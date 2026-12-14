import CoreGraphics
import Foundation
import NibFormat

/// Draws a page's paper (background color and template lines) with Core Graphics.
/// Used by the library's template previews and by the editor's page background, so both look the same.
///
/// The context must be in a top-left, y-down space (UIKit, SwiftUI `Canvas`, `UIGraphicsImageRenderer`).
/// For a raw bitmap context, which is y-up, use `makeImage` or flip it first.
/// PDF paper is drawn by `PDFPaperRenderer` and image paper fills the page (aspect fill) when `assetRoot`
/// (the notebook package folder) is given; without it only the paper color is drawn.
public enum PaperRenderer {
    /// Paper color when the paper has none.
    public static let defaultPaperColor = RGBA.white
    /// Line color when a template has none.
    public static let defaultLineColor = RGBA(hex: "#C9D3E0FF")!
    /// Accent line color (legal margin) when a template has none.
    public static let defaultAccentColor = RGBA(hex: "#E59A9AFF")!
    /// Ruled and grid line width in page points.
    public static let ruleWidth: CGFloat = 0.75
    /// Margin, header, cue and summary line width in page points.
    public static let structureWidth: CGFloat = 1.25
    /// Dot radius in page points.
    public static let dotRadius: CGFloat = 1.1

    /// Draws `paper` for a page of `pageSize` points, scaled uniformly to fit `rect` and centered in it.
    /// `minimumLineWidth` is in the context's units, so small previews keep visible lines.
    public static func draw(_ paper: Paper, pageSize: Size, in context: CGContext, rect: CGRect,
                            minimumLineWidth: CGFloat = 0, assetRoot: URL? = nil) {
        guard pageSize.w > 0, pageSize.h > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width / CGFloat(pageSize.w), rect.height / CGFloat(pageSize.h))
        let drawn = CGSize(width: CGFloat(pageSize.w) * scale, height: CGFloat(pageSize.h) * scale)
        let origin = CGPoint(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2)

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        drawPage(paper, pageSize: pageSize, in: context, minimumLineWidth: minimumLineWidth / scale,
                 assetRoot: assetRoot)
    }

    /// Draws in page points: the context already maps one page point to one unit.
    public static func drawPage(_ paper: Paper, pageSize: Size, in context: CGContext, minimumLineWidth: CGFloat = 0,
                                assetRoot: URL? = nil) {
        if paper.kind == .pdf, let assetRoot, let asset = paper.asset,
           let document = PDFAssetCache.shared.document(at: assetRoot.appending(path: asset)) {
            PDFPaperRenderer.drawPage(document, pageIndex: paper.pageIndex ?? 0, box: PDFPaperRenderer.box(for: paper),
                                      pageSize: pageSize, background: paper.rgba ?? defaultPaperColor, in: context)
            return
        }
        if paper.kind == .image, let assetRoot, let asset = paper.asset,
           let image = ImageAssetCache.shared.image(at: assetRoot.appending(path: asset)) {
            drawImagePaper(image, pageSize: pageSize, background: paper.rgba ?? defaultPaperColor, in: context)
            return
        }
        let page = CGRect(x: 0, y: 0, width: pageSize.w, height: pageSize.h)
        // A cover page draws the cover (its design, a flat colour, or its image filling the page).
        if let cover = paper.coverValue {
            // A PDF cover draws its page filling the cover page, as PDF paper does.
            if cover.kind == .pdf, let asset = cover.asset, let assetRoot,
               let document = PDFAssetCache.shared.document(at: assetRoot.appending(path: asset)) {
                PDFPaperRenderer.drawPage(document, pageIndex: cover.pageIndex ?? 0, box: .cropBox, pageSize: pageSize,
                                          background: paper.rgba ?? defaultPaperColor, in: context)
                return
            }
            if cover.kind == .image, let asset = cover.asset, let assetRoot,
               let image = ImageAssetCache.shared.image(at: assetRoot.appending(path: asset)) {
                drawImagePaper(image, pageSize: pageSize, background: paper.rgba ?? defaultPaperColor, in: context)
            } else {
                context.saveGState()
                context.clip(to: page)
                CoverRenderer.draw(cover, in: context, rect: page)
                context.restoreGState()
            }
            return
        }
        context.setFillColor(cgColor(paper.rgba ?? defaultPaperColor))
        context.fill(page)

        // Lines or dots closer than a device pixel would only grey the page, and on a very large page (a small cover
        // of a 14,400 pt page, or a hand-made size) they are millions of shapes: the paper colour alone is drawn.
        let pixelsPerPoint = hypot(context.ctm.a, context.ctm.b)
        let spacing = CGFloat(max(paper.spacing ?? PaperGeometry.defaultSpacing, 4))
        guard spacing * pixelsPerPoint >= 1 else { return }
        let geometry = PaperGeometry(paper: paper, pageSize: pageSize)
        guard !geometry.segments.isEmpty || !geometry.dots.isEmpty else { return }
        let line = cgColor(paper.lineRGBA ?? defaultLineColor)

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: page)
        context.setStrokeColor(line)
        context.setLineCap(.butt)
        for role in [PaperGeometry.Segment.Role.rule, .structure, .accent] {
            let segments = geometry.segments.filter { $0.role == role }
            guard !segments.isEmpty else { continue }
            context.setStrokeColor(role == .accent ? cgColor(paper.accentRGBA ?? defaultAccentColor) : line)
            context.setLineWidth(max(role == .rule ? ruleWidth : structureWidth, minimumLineWidth))
            context.beginPath()
            for s in segments {
                context.move(to: s.start)
                context.addLine(to: s.end)
            }
            context.strokePath()
        }
        if !geometry.dots.isEmpty {
            context.setFillColor(line)
            // `minimumLineWidth` is already in page points here; dots get at least that radius.
            let r = max(dotRadius, minimumLineWidth)
            context.beginPath()
            for p in geometry.dots {
                context.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            }
            context.fillPath()
        }
    }

    /// Renders the paper into a new sRGB image of `pixelWidth` pixels wide (height follows the page).
    public static func makeImage(_ paper: Paper, pageSize: Size, pixelWidth: Int,
                                 minimumLineWidth: CGFloat = 0, assetRoot: URL? = nil) -> CGImage? {
        // Nil for a size with no area, or one whose height would be past what a bitmap can hold (a damaged or
        // hand-made manifest).
        guard pixelWidth <= Size.maximumPixelSide, let pixelHeight = pageSize.pixelHeight(forWidth: pixelWidth),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Bitmap contexts are y-up; flip to the page's y-down space.
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: 1, y: -1)
        draw(paper, pageSize: pageSize, in: context,
             rect: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight), minimumLineWidth: minimumLineWidth,
             assetRoot: assetRoot)
        return context.makeImage()
    }

    /// An sRGB color from a stored hex color; invalid strings draw as opaque black.
    public static func cgColor(_ rgba: RGBA) -> CGColor {
        let c = rgba.components ?? (0, 0, 0, 1)
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }
}
