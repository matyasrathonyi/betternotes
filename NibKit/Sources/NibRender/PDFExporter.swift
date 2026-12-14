import CoreGraphics
import Foundation
import NibFormat

/// Writes a flattened PDF of notebook pages: each page's paper (template lines, or the imported PDF page
/// as vector content) with its ink on top. One PDF page per notebook page, sized in page points.
///
/// Ink comes in as an already rendered image, because PencilKit has no public vector export: the app
/// renders `PKDrawing.image(from:scale:)` of the ink bounds at a high scale (see `inkScale`).
public enum PDFExporter {
    /// A page to write.
    public struct Page: Sendable {
        public var size: Size
        public var paper: Paper
        /// Quarter turns of the paper (Rotate Page); `size` is the turned size.
        public var rotation: Int
        /// Link areas written as PDF link annotations: the area in page points (y down) and
        /// where it leads.
        public var links: [Link]

        public init(size: Size, paper: Paper, rotation: Int = 0, links: [Link] = []) {
            self.size = size
            self.paper = paper
            self.rotation = rotation
            self.links = links
        }
    }

    /// A link annotation: a web address, or a page of the same PDF (index in `pages`).
    public struct Link: Sendable, Equatable {
        public enum Target: Sendable, Equatable {
            case url(URL)
            case page(Int)
        }
        public var rect: CGRect
        public var target: Target

        public init(rect: CGRect, target: Target) {
            self.rect = rect
            self.target = target
        }
    }

    /// The PDF links of a page's link items (`LinkObject`). `pageIndex` maps a Nib page id to its index in the
    /// export; a link to a page left out of the export, to another notebook or to a scheme Nib does not open is
    /// skipped.
    public static func links(_ objects: PageObjects?, pageIndex: (PageID) -> Int?) -> [Link] {
        guard let objects else { return [] }
        var out: [Link] = []
        for layer in objects.layers where layer.visible {
            for case .link(let l) in layer.sortedItems {
                let f = l.header.frame
                let rect = CGRect(x: f.x, y: f.y, width: f.w, height: f.h)
                guard rect.width > 0, rect.height > 0 else { continue }
                switch l.target.kind {
                case .page:
                    if let id = l.target.pageId, let i = pageIndex(id) { out.append(Link(rect: rect, target: .page(i))) }
                case .url:
                    if let u = l.target.webURL { out.append(Link(rect: rect, target: .url(u))) }
                default:
                    continue
                }
            }
        }
        return out
    }

    /// Name of the PDF destination at the top of page `index`.
    static func destinationName(_ index: Int) -> String { "nib-page-\(index + 1)" }

    /// Rendered ink of one page: `image` covers `rect`, in page points (origin top-left, y down).
    public struct Ink: @unchecked Sendable {
        public var image: CGImage?
        public var rect: CGRect
        /// Vector passes in page points (y down), before and after the ink bitmap: text boxes, shapes
        /// and images stay sharp and selectable in the PDF instead of being flattened.
        public var below: ((CGContext) -> Void)?
        public var above: ((CGContext) -> Void)?

        public init(image: CGImage, rect: CGRect) {
            self.image = image
            self.rect = rect
        }

        public init(image: CGImage?, rect: CGRect, below: ((CGContext) -> Void)?, above: ((CGContext) -> Void)?) {
            self.image = image
            self.rect = rect
            self.below = below
            self.above = above
        }
    }

    /// Pixels per point used for ink images: 4 is 288 dpi, sharp when printed and when zoomed in.
    public static let inkScale: CGFloat = 4
    /// Longest side of an ink image in pixels; very large pages get a lower scale.
    public static let maxInkPixels: CGFloat = 8192

    /// The scale to render ink covering `rect` with, at most `inkScale` (3 when memory is low:
    /// a full Letter page at 4x is a 31 MB bitmap, at 3x 17 MB).
    public static func inkScale(for rect: CGRect, lowMemory: Bool = false) -> CGFloat {
        let longest = max(rect.width, rect.height)
        let top = lowMemory ? 3 : inkScale
        guard longest > 0 else { return top }
        return min(top, maxInkPixels / longest)
    }

    /// Writes the PDF to `url`. `ink(i)` is asked once per page, in order, so only one ink image needs
    /// to be alive at a time. `assetRoot` is the notebook package folder, for pdf paper.
    /// Draws a page's paper (turned by `rotation`) in page points, y down.
    public static func drawPaper(_ paper: Paper, size: Size, rotation: Int, in ctx: CGContext, assetRoot: URL?,
                                 minimumLineWidth: CGFloat = 0) {
        let turns = PageRotation.normalized(rotation)
        guard turns != 0 else {
            return PaperRenderer.drawPage(paper, pageSize: size, in: ctx, minimumLineWidth: minimumLineWidth,
                                          assetRoot: assetRoot)
        }
        ctx.saveGState()
        ctx.concatenate(PageRotation.paperTransform(turns: turns, turnedSize: size))
        PaperRenderer.drawPage(paper, pageSize: PageRotation.rotatedSize(size, turns: turns), in: ctx,
                               minimumLineWidth: minimumLineWidth, assetRoot: assetRoot)
        ctx.restoreGState()
    }

    /// Writes the PDF to `url`. `ink(i)` is asked once per page, in order, so only one ink image needs
    /// to be alive at a time. `assetRoot` is the notebook package folder, for pdf paper. Without
    /// `includeBackground` pages are white with only the ink and objects (Export option
    /// `Include Page Background` off). `shouldContinue` is asked before each page (Cancel).
    public static func write(to url: URL, pages: [Page], title: String? = nil, assetRoot: URL?,
                             includeBackground: Bool = true, shouldContinue: (Int) -> Bool = { _ in true },
                             ink: (Int) throws -> Ink?) throws {
        var info: [CFString: Any] = [kCGPDFContextCreator: "Betternotes"]
        if let title { info[kCGPDFContextTitle] = title }
        guard !pages.isEmpty,
              let ctx = CGContext(url as CFURL, mediaBox: nil, info as CFDictionary) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        defer { ctx.closePDF() }
        let targets = Set(pages.flatMap { $0.links.compactMap { if case .page(let i) = $0.target { i } else { nil } } })
        for (i, page) in pages.enumerated() {
            guard shouldContinue(i) else { throw CancellationError() }
            let w = CGFloat(page.size.w), h = CGFloat(page.size.h)
            var media = CGRect(x: 0, y: 0, width: w, height: h)
            let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &media, count: MemoryLayout<CGRect>.size) as CFData]
            ctx.beginPDFPage(pageInfo as CFDictionary)
            ctx.saveGState()
            // PDF space is y up; the renderers draw y down in page points.
            ctx.translateBy(x: 0, y: h)
            ctx.scaleBy(x: 1, y: -1)
            if includeBackground {
                drawPaper(page.paper, size: page.size, rotation: page.rotation, in: ctx, assetRoot: assetRoot)
            }
            if let ink = try ink(i) {
                if let below = ink.below { ctx.saveGState(); ctx.clip(to: media); below(ctx); ctx.restoreGState() }
                if let image = ink.image, ink.rect.width > 0, ink.rect.height > 0 {
                    ctx.saveGState()
                    ctx.clip(to: media)
                    // Images draw y up: flip back inside the ink rect.
                    ctx.translateBy(x: ink.rect.minX, y: ink.rect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.interpolationQuality = .high
                    ctx.draw(image, in: CGRect(origin: .zero, size: ink.rect.size))
                    ctx.restoreGState()
                }
                if let above = ink.above { ctx.saveGState(); ctx.clip(to: media); above(ctx); ctx.restoreGState() }
            }
            ctx.restoreGState()
            // Links in default PDF space (y up), outside the flipped drawing state.
            if targets.contains(i) { ctx.addDestination(destinationName(i) as CFString, at: CGPoint(x: 0, y: h)) }
            for link in page.links {
                let r = link.rect.intersection(CGRect(x: 0, y: 0, width: w, height: h))
                guard !r.isNull, r.width > 0, r.height > 0 else { continue }
                let pdfRect = CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
                switch link.target {
                case .url(let u): ctx.setURL(u as CFURL, for: pdfRect)
                case .page(let t): if pages.indices.contains(t) { ctx.setDestination(destinationName(t) as CFString, for: pdfRect) }
                }
            }
            ctx.endPDFPage()
        }
    }
}
