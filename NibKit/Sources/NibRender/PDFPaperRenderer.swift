import CoreGraphics
import Foundation
import Synchronization
import NibFormat

/// Open PDF assets shared by every renderer (editor tiles, thumbnails, export).
/// Assets are content-addressed and never modified, so a document opened once stays valid.
/// Core Graphics draws one `CGPDFDocument` from several threads (tiled layers do this), so documents
/// are shared, not copied per thread.
public final class PDFAssetCache: Sendable {
    public static let shared = PDFAssetCache()

    private struct Entry: @unchecked Sendable {
        let document: CGPDFDocument
    }

    private struct State: Sendable {
        var entries: [URL: Entry] = [:]
        /// Least recently used first.
        var order: [URL] = []
    }

    private let state = Mutex(State())
    private let limit: Int

    public init(limit: Int = 6) {
        self.limit = max(1, limit)
    }

    /// The document at `url`, opened on first use. Nil when the file is missing, not a PDF, or locked.
    public func document(at url: URL) -> CGPDFDocument? {
        let key = url.standardizedFileURL
        if let hit = state.withLock({ s -> Entry? in
            guard let e = s.entries[key] else { return nil }
            s.order.removeAll { $0 == key }
            s.order.append(key)
            return e
        }) { return hit.document }

        guard let document = LockedAssets.pdfDocument(at: key) else { return nil }
        if document.isEncrypted && !document.isUnlocked {
            guard document.unlockWithPassword(""), document.isUnlocked else { return nil }
        }
        let entry = Entry(document: document)
        state.withLock { s in
            if s.entries[key] == nil { s.order.append(key) }
            s.entries[key] = entry
            while s.order.count > limit {
                s.entries[s.order.removeFirst()] = nil
            }
        }
        return document
    }

    /// Drops every open document.
    public func removeAll() {
        state.withLock { $0 = State() }
    }

    /// Drops every open document except those at `urls` (memory warning): the pages on
    /// screen keep their document, and with it Core Graphics' decoded images, so their next tiles are
    /// not a cold reopen and decode. Kept documents keep their least recently used order.
    /// Returns how many documents were dropped.
    @discardableResult
    public func removeAll(keeping urls: Set<URL>) -> Int {
        let keep = Set(urls.map(\.standardizedFileURL))
        return state.withLock { s in
            let before = s.order.count
            s.order.removeAll { !keep.contains($0) }
            s.entries = s.entries.filter { keep.contains($0.key) }
            return before - s.order.count
        }
    }

    /// Open documents, least recently used first (tests and logs).
    public var openURLs: [URL] { state.withLock { $0.order } }
}

extension PaperRenderer {
    /// The asset files a paper draws from through `PDFAssetCache` or `ImageAssetCache` (PDF paper, image
    /// paper, a cover's image), resolved against `assetRoot`. Empty for template paper. The editor passes
    /// these for its on-screen pages to the caches' `removeAll(keeping:)`.
    public static func cachedAssetURLs(for paper: Paper, assetRoot: URL) -> [URL] {
        var urls: [URL] = []
        if paper.kind == .pdf || paper.kind == .image, let asset = paper.asset {
            urls.append(assetRoot.appending(path: asset))
        }
        if let asset = paper.coverValue?.asset { urls.append(assetRoot.appending(path: asset)) }
        return urls
    }
}

/// Draws one PDF page as a page's paper: a white sheet, then the page's crop box (or media box),
/// rotated by the page's `/Rotate`, scaled to fit the page and centered. Vector all the way, so a
/// context at any scale (tiles at zoom, thumbnails, a PDF export) gets sharp output.
public enum PDFPaperRenderer {
    /// The box a stored paper asks for: `media` uses the media box, anything else the crop box.
    public static func box(for paper: Paper) -> CGPDFBox {
        paper.box == "media" ? .mediaBox : .cropBox
    }

    /// The page's box size after its rotation, in points. Degenerate boxes fall back to Letter.
    public static func displayedSize(of page: CGPDFPage, box: CGPDFBox = .cropBox) -> CGSize {
        let rect = page.getBoxRect(box).standardized
        guard rect.width >= 1, rect.height >= 1 else { return CGSize(width: 612, height: 792) }
        let quarterTurns = ((Int(page.rotationAngle) % 360 + 360) % 360) / 90
        return quarterTurns % 2 == 1 ? CGSize(width: rect.height, height: rect.width) : rect.size
    }

    /// Maps the PDF page's user space (y up, as PDFKit selection bounds are) to page points (origin
    /// top-left, y down) exactly as `drawPage` places the page: rotated, fitted and centered. Used to
    /// put search highlights over PDF text. Nil for a degenerate page size.
    public static func pageTransform(for page: CGPDFPage, box: CGPDFBox = .cropBox, pageSize: Size) -> CGAffineTransform? {
        let shown = displayedSize(of: page, box: box)
        let scale = min(pageSize.w / shown.width, pageSize.h / shown.height)
        guard scale.isFinite, scale > 0 else { return nil }
        // The same steps as drawPage, innermost first.
        return page.getDrawingTransform(box, rect: CGRect(origin: .zero, size: shown), rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (pageSize.w - shown.width * scale) / 2,
                                             y: (pageSize.h - shown.height * scale) / 2))
            .concatenating(CGAffineTransform(scaleX: 1, y: -1))
            .concatenating(CGAffineTransform(translationX: 0, y: pageSize.h))
    }

    /// Draws in page points: the context maps one page point to one unit, origin top-left, y down.
    /// `pageIndex` is zero-based. A missing page draws the background only.
    public static func drawPage(_ document: CGPDFDocument, pageIndex: Int, box: CGPDFBox = .cropBox,
                                pageSize: Size, background: RGBA = .white, in context: CGContext) {
        let pageRect = CGRect(x: 0, y: 0, width: pageSize.w, height: pageSize.h)
        context.setFillColor(PaperRenderer.cgColor(background))
        context.fill(pageRect)
        guard pageIndex >= 0, pageIndex < document.numberOfPages,
              let page = document.page(at: pageIndex + 1) else { return }

        let shown = displayedSize(of: page, box: box)
        let scale = min(pageRect.width / shown.width, pageRect.height / shown.height)
        guard scale.isFinite, scale > 0 else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: pageRect)
        // To PDF space: y up, the shown page fitted and centered.
        context.translateBy(x: 0, y: pageRect.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: (pageRect.width - shown.width * scale) / 2,
                            y: (pageRect.height - shown.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        // The target rect has the shown size, so this only rotates and moves the box to the origin.
        context.concatenate(page.getDrawingTransform(box, rect: CGRect(origin: .zero, size: shown),
                                                     rotate: 0, preserveAspectRatio: true))
        context.clip(to: page.getBoxRect(box))
        context.interpolationQuality = .high
        context.drawPDFPage(page)
    }
}
