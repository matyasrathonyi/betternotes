import UIKit
import NibStore
import NibFormat
import NibRender
import NibEditing
import NibInk
import NibInkFile

/// Renders a page small: paper, objects below the ink, ink, objects above the ink.
///
/// Everything runs off the main thread at utility priority: the paper from immutable
/// values, the ink as vectors from the page's model (`NibDrawing`, value types, safe off the main queue) inside a light
/// trait collection, and the objects and the composite.
enum PageThumbnailRenderer {
    static func render(paper: Paper, size: Size, rotation: Int = 0, drawing: NibDrawing?, objects: PageObjects? = nil,
                       pixelWidth: Int, assetRoot: URL?) async -> UIImage? {
        await Task.detached(priority: .utility) {
            renderNow(paper: paper, size: size, rotation: rotation, drawing: drawing, objects: objects,
                      pixelWidth: pixelWidth, assetRoot: assetRoot)
        }.value
    }

    nonisolated static func renderNow(paper: Paper, size: Size, rotation: Int, drawing: NibDrawing?,
                                      objects: PageObjects?, pixelWidth: Int, assetRoot: URL?,
                                      includePaper: Bool = true, includeAnnotation: Bool = true) -> UIImage? {
        guard size.w > 0, size.h > 0, pixelWidth > 0 else { return nil }
        let turns = PageRotation.normalized(rotation)
        let unturned = PageRotation.rotatedSize(size, turns: turns)
        let scale = CGFloat(pixelWidth) / CGFloat(size.w)
        guard let unturnedWidth = Size.pixelCount(Double(CGFloat(unturned.w) * scale)),
              let paperImage = PaperRenderer.makeImage(paper, pageSize: unturned, pixelWidth: unturnedWidth,
                                                       minimumLineWidth: 0.6, assetRoot: assetRoot) else { return nil }
        let pixels = CGSize(width: CGFloat(pixelWidth), height: max(1, (CGFloat(size.h) * scale).rounded()))
        let pageRect = CGRect(x: 0, y: 0, width: size.w, height: size.h)
        let ink = includeAnnotation ? drawing.flatMap { $0.isEmpty ? nil : $0 } : nil
        let items = includeAnnotation ? (objects.map(PageObjectEditing.drawable) ?? []) : []
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = includePaper
        return UIGraphicsImageRenderer(size: pixels, format: format).image { c in
            let r = CGRect(origin: .zero, size: pixels)
            let ctx = c.cgContext
            ctx.saveGState()
            if !includePaper {
                // Image export without the page background: transparent behind the ink.
            } else if turns != 0 {
                // Page points to pixels, then the paper's turn (FORMAT.md section 2).
                ctx.scaleBy(x: scale, y: scale)
                ctx.concatenate(PageRotation.paperTransform(turns: turns, turnedSize: size))
                ctx.scaleBy(x: 1 / scale, y: 1 / scale)
                UIImage(cgImage: paperImage).draw(in: CGRect(x: 0, y: 0, width: paperImage.width, height: paperImage.height))
            } else {
                UIImage(cgImage: paperImage).draw(in: r)
            }
            ctx.restoreGState()
            PageObjectsRenderer.draw(items.filter { !$0.aboveInk }.map(\.item), in: ctx, scale: scale,
                                     assetRoot: assetRoot)
            if let ink {
                // Engine strokes as vectors straight onto the paper (the highlighter multiplies what is
                // under it, which an ink image laid over the paper cannot).
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    EngineInk.draw(ink.strokes, rect: pageRect, scale: scale, in: ctx)
                }
            }
            PageObjectsRenderer.draw(items.filter(\.aboveInk).map(\.item), in: ctx, scale: scale,
                                     assetRoot: assetRoot)
            if includeAnnotation { TapeDrawing.draw(TapeEditing.strips(in: objects), in: ctx, scale: scale, assetRoot: assetRoot) }
        }
    }
}

/// Tape strips outside the page view: sidebar thumbnails, image and PDF export. Same
/// look as `TapeLayerView`: the centre line stroked at the strip's width, square ends, round joins,
/// covering (a reveal is view state and never exported). Drawn above the ink and the objects over it.
nonisolated enum TapeDrawing {
    /// Into a UIKit-flipped `ctx` whose units are page points times `scale`, page point `offset` at
    /// the origin.
    static func draw(_ strips: [TapeStrip], in ctx: CGContext, scale: CGFloat, offset: CGPoint = .zero,
                     assetRoot: URL? = nil) {
        for strip in strips where strip.points.count >= 2 && strip.width > 0 {
            if let p = strip.pattern, let root = assetRoot, let image = TapePatternCache.image(root.appending(path: p.asset)) {
                // Format version 3: a patterned strip (its colour under the tiles), with the same soft shadow.
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 0.8 * scale, color: UIColor(white: 0, alpha: 0.12).cgColor)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                let pts = strip.points.map { CGPoint(x: ($0.x - offset.x) * scale, y: ($0.y - offset.y) * scale) }
                TapePatternDrawing.draw(points: pts, width: CGFloat(strip.width) * scale, color: PaperRenderer.cgColor(strip.rgba),
                                        pattern: image, tile: p, in: ctx)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
                continue
            }
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 0.8 * scale, color: UIColor(white: 0, alpha: 0.12).cgColor)
            ctx.setStrokeColor(PaperRenderer.cgColor(strip.rgba))
            ctx.setLineWidth(CGFloat(strip.width) * scale)
            ctx.setLineCap(.butt)
            ctx.setLineJoin(.round)
            func at(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - offset.x) * scale, y: (p.y - offset.y) * scale) }
            ctx.move(to: at(strip.points[0]))
            for p in strip.points.dropFirst() { ctx.addLine(to: at(p)) }
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}

/// In-memory thumbnails for the page sidebar, keyed by page, revision and pixel width.
/// The last image of a page stays visible while a newer revision renders, so edits do not flicker.
///
/// Budget (slice plan): at most 40 MB of decoded images, dropped on a memory warning. Requests are
/// served newest first with at most two renders at a time, so the cells on screen fill in first
/// while scrolling fast through hundreds of pages, and cells that scrolled away are skipped.
@MainActor
final class PageThumbnailCache {
    static let costLimit = 40 * 1024 * 1024
    private let images = NSCache<NSString, UIImage>()
    /// The newest image per page, for display while a fresh one renders; capped like the cache.
    private var latest: [PageID: UIImage] = [:]
    private var latestOrder: [PageID] = []
    private static let latestLimit = 120
    private var inFlight = Set<ThumbnailKey>()
    private struct Job {
        var key: ThumbnailKey
        var render: @Sendable () -> UIImage?
        var done: @MainActor (ThumbnailKey, UIImage) -> Void
        var stillWanted: @MainActor () -> Bool
        /// When it was asked for (`-NibPerfLog` reports request to shown, and the render alone).
        var asked = CACurrentMediaTime()
    }
    private var queue: [Job] = []
    private var running = 0
    private static let maxConcurrent = 2
    private var memoryObserver: NSObjectProtocol?

    init() {
        images.totalCostLimit = Self.costLimit
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.purge() }
            }
    }

    /// Drops every cached image (memory warning, notebook closed).
    func purge() {
        images.removeAllObjects()
        latest.removeAll()
        latestOrder.removeAll()
    }

    func image(for key: ThumbnailKey) -> UIImage? {
        images.object(forKey: key.description as NSString)
    }

    /// The newest image of the page at any revision, for display while a fresh one renders.
    func placeholder(for page: PageID) -> UIImage? { latest[page] }

    /// Renders `key` unless it is cached or already rendering, then calls `done` on the main actor.
    /// `stillWanted` is asked just before the render starts: a cell that scrolled away answers false.
    func request(_ key: ThumbnailKey, paper: Paper, size: Size, rotation: Int = 0, drawing: NibDrawing?,
                 objects: PageObjects?, assetRoot: URL?, stillWanted: @escaping @MainActor () -> Bool = { true },
                 done: @escaping @MainActor (ThumbnailKey, UIImage) -> Void) {
        if let image = image(for: key) { return done(key, image) }
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        let pixelWidth = key.pixelWidth
        queue.append(Job(key: key, render: {
            PageThumbnailRenderer.renderNow(paper: paper, size: size, rotation: rotation, drawing: drawing,
                                            objects: objects, pixelWidth: pixelWidth, assetRoot: assetRoot)
        }, done: done, stillWanted: stillWanted))
        pump()
    }

    private func pump() {
        while running < Self.maxConcurrent, let job = queue.popLast() {
            guard job.stillWanted() else {
                inFlight.remove(job.key)
                continue
            }
            running += 1
            let render = job.render
            let priority = Self.renderPriority(showsImage: placeholder(for: job.key.page) != nil)
            Task { [weak self] in
                // Through the background scheduler: no new thumbnail starts while the pen is down
                // or the page column scrolls. In its own lane, not behind
                // indexing (WorkScheduler.isVisible).
                let result = (try? await WorkScheduler.shared.run(.thumbnails) {
                    await Task.detached(priority: priority) { () -> (UIImage?, Double) in
                        let t = CACurrentMediaTime()
                        let image = render()
                        return (image, (CACurrentMediaTime() - t) * 1000)
                    }.value
                })
                guard let self else { return }
                running -= 1
                inFlight.remove(job.key)
                if let image = result?.0 {
                    store(image, for: job.key)
                    job.done(job.key, image)
                    let total = (CACurrentMediaTime() - job.asked) * 1000
                    PagePerfLog.event("thumb", String(format: "shown %.0f ms (render %.0f ms), %d queued",
                                                      total, result?.1 ?? 0, queue.count),
                                      ms: total, as: "sidebar.thumbnailShown")
                }
                pump()
            }
        }
    }

    /// A blank cell waits for its image, so it renders at user-initiated priority;
    /// a refresh of a cell that already shows an older image runs at utility, below the pen.
    nonisolated static func renderPriority(showsImage: Bool) -> TaskPriority {
        showsImage ? .utility : .userInitiated
    }

    private func store(_ image: UIImage, for key: ThumbnailKey) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        images.setObject(image, forKey: key.description as NSString, cost: cost)
        if latest.updateValue(image, forKey: key.page) == nil { latestOrder.append(key.page) }
        if latestOrder.count > Self.latestLimit {
            let drop = latestOrder.removeFirst()
            latest[drop] = nil
        }
    }

    func forget(_ page: PageID) { latest[page] = nil }
}

extension NotebookSession {
    /// Writes `thumbs/<page id>.png` for the library: the first page (the notebook cover) and the
    /// bookmarked pages (the Favorites page list), each when the user changed that page in this session,
    /// the page joined the list in this session, or the file is missing
    /// (`LibraryThumbnailPlan`). Best effort: the library draws the paper alone without it.
    /// Returns the pages written, with their edit mark (`editMarks`) when rendered.
    @discardableResult
    func writeLibraryThumbnail() async -> [PageID: UInt64] {
        guard !pages.isEmpty, !isReadOnly else { return [:] }
        var written: [PageID: UInt64] = [:]
        let started = CFAbsoluteTimeGetCurrent()
        let url = await package.url
        let bookmarked = await package.manifest.bookmarkedPages.map(\.id)
        let ids = LibraryThumbnailPlan.pages(first: pages[0].id, bookmarked: bookmarked)
        var rendered = 0, before = 0
        defer {
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            PagePerfLog.event("close", String(format: "thumbnails %.0f ms, rendered %d of %d (previous rule: %d)",
                                              ms, rendered, ids.count, before), ms: ms, as: "close.thumbnails")
        }
        for id in ids {
            guard let index = index(of: id), pages.indices.contains(index) else { continue }
            let page = pages[index]
            let exists = FileManager.default.fileExists(atPath: url.appending(path: Page.thumbnailPath(for: id)).path)
            guard page.state != .downloading, page.state != .unreadable else { continue }
            if LibraryThumbnailPlan.neededUnderPreviousRule(sessionEdited: didEdit, fileExists: exists) { before += 1 }
            guard LibraryThumbnailPlan.needsRender(id, changed: changedPages, listedAtOpen: thumbnailPagesAtOpen,
                                                   fileExists: exists) else { continue }
            rendered += 1
            let mark = editMarks[id] ?? 0
            let drawing = await loadedInk(index)
            let objects = self.index(of: id).flatMap { pages[$0].objects }
            guard let image = await PageThumbnailRenderer.render(paper: page.paper, size: page.size,
                                                                 rotation: page.rotation, drawing: drawing, objects: objects, pixelWidth: 400,
                                                                 assetRoot: url),
                  let png = image.pngData() else { continue }
            do {
                try await package.writeThumbnail(png, for: id)
                written[id] = mark
                if id == pages.first?.id { closingCover = (id, image) }
            } catch {}
        }
        return written
    }
}

/// The closed notebook as the library lists it, from a close that succeeded (`NotebookSession.close`): its manifest and
/// dates after `package.close()` and, when the close rendered it, the first page's new thumbnail (the cover).
struct ClosedListing {
    let url: URL
    let manifest: Manifest
    /// `NotebookSummary.newestDate` read right after the close, with the manifest above.
    let date: Date?
    var cover: (page: PageID, image: UIImage)?
}
