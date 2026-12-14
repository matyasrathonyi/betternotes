import SwiftUI
import QuartzCore
import ImageIO
import UniformTypeIdentifiers
import NibFormat
import NibRender
import NibStore

/// What a library cover shows: the notebook's first page (`thumbs/<id>.png` from the editor, which
/// already holds paper and ink), or, before the editor wrote one, the first page's paper rendered
/// once off the main thread and kept as a small PNG in `Application Support/Nib/Covers/`.
nonisolated struct CoverRequest: Sendable, Hashable {
    var package: URL
    var notebookID: String?
    var pageID: PageID?
    var paper: Paper
    var pageSize: Size
    var modified: Date?
    /// Pixel width to decode or render at (twice the widest cover cell).
    var pixelWidth: Int

    var key: String {
        "\(package.path)|\(pageID?.rawValue ?? "")|\(modified?.timeIntervalSinceReferenceDate ?? 0)|\(pixelWidth)"
    }

    init(package: URL, notebookID: String?, pageID: PageID?, paper: Paper, pageSize: Size, modified: Date?,
         pixelWidth: Int) {
        self.package = package
        self.notebookID = notebookID
        self.pageID = pageID
        self.paper = paper
        self.pageSize = pageSize
        self.modified = modified
        self.pixelWidth = pixelWidth
    }

    /// The pixels per point covers are decoded at: twice the default cover, more while the library's tiles are bigger
    /// (`LibraryStore.tileStep`). One value for every request (the grid, the launch and import prewarms, the editor's
    /// close), so they share the decoded covers and the disk cache's one file per notebook.
    nonisolated(unsafe) static var gridScale: CGFloat = 2

    /// The cover of a notebook as the library grid shows it.
    init(info: NotebookInfo, package: URL, scale: CGFloat = CoverRequest.gridScale) {
        let landscape = info.firstPageSize.w > info.firstPageSize.h
        let points = landscape ? LibraryGridCell.landscapeCoverMax.width : LibraryGridCell.coverMax.width
        self.init(package: package, notebookID: info.id, pageID: info.firstPageID, paper: info.firstPaper,
                  pageSize: info.firstPageSize, modified: info.modifiedAt, pixelWidth: Int((points * scale).rounded(.up)))
    }
}

/// Decoded covers. Every decode and paper render runs off the
/// main thread; the memory cache is capped by bytes (32 MB, about 100 covers at 252 px) and emptied
/// on a memory warning; the disk cache keeps one small PNG per notebook and drops the rest.
@MainActor
final class LibraryCoverCache {
    static let shared = LibraryCoverCache()

    static let memoryLimit = 32 * 1024 * 1024
    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    /// Covers written for notebooks without a thumbnail yet. Set by `LibraryStore`.
    var directory: URL?

    init() {
        memory.totalCostLimit = Self.memoryLimit
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.memory.removeAllObjects() }
        }
    }

    /// A cover already decoded (no work at all: the cell draws it in its first frame).
    func cached(_ request: CoverRequest) -> UIImage? {
        memory.object(forKey: request.key as NSString)
    }

    /// A cover decoded ahead of its cell (`LibraryLaunchCovers`, the launch's first screenful).
    func insert(_ image: UIImage, for request: CoverRequest) {
        guard let cg = image.cgImage else { return }
        memory.setObject(image, forKey: request.key as NSString, cost: cg.bytesPerRow * cg.height)
    }

    func image(_ request: CoverRequest) async -> UIImage? {
        let key = request.key
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let running = inFlight[key] { return await running.value }
        let directory = self.directory
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            let state = LibraryPerf.signposter.beginInterval("library.cover")
            defer { LibraryPerf.signposter.endInterval("library.cover", state) }
            return Self.load(request, directory: directory)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image, let cg = image.cgImage {
            memory.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        }
        return image
    }

    /// Imports and new notebooks: render and store the cover now, so the grid never waits for it.
    func prewarm(_ request: CoverRequest) {
        Task {
            _ = await image(request)
            FieldPerf.mark("cover")
        }
    }

    /// A notebook was locked: its decoded and stored covers go (they show its first page).
    func forget(notebookID: String) {
        memory.removeAllObjects()
        LibraryLaunchCovers.forget(notebookID: notebookID)
        guard let directory else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where Self.notebookID(ofCoverFile: file) == notebookID {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Drops stored covers of notebooks that are no longer in the library.
    func prune(keeping ids: Set<String>) {
        guard let directory else { return }
        Task.detached(priority: .background) {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where !ids.contains(Self.notebookID(ofCoverFile: file)) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: Off the main thread

    nonisolated static func load(_ request: CoverRequest, directory: URL?) -> UIImage? {
        // A Markdown note: its first lines on a page, drawn each time (cheap; no cover file, its id is a path).
        if NibFormat.isMarkdown(request.package) { return MarkdownCover.image(request.package, pixelWidth: request.pixelWidth) }
        if let id = request.pageID {
            let thumb = request.package.appending(path: Page.thumbnailPath(for: id))
            if let image = decode(thumb, pixelWidth: request.pixelWidth) { return image }
        }
        // The id is read from the notebook's manifest: only a plain name becomes part of a cover file's name.
        let id = request.notebookID.flatMap { ContainedPath.isName($0) ? $0 : nil }
        let stored = directory.flatMap { dir in id.map { coverFile(in: dir, notebookID: $0, request: request) } }
        if let stored, let image = decode(stored, pixelWidth: request.pixelWidth) { return image }
        // No thumbnail yet (an imported PDF never opened, a new notebook): the paper, once.
        guard let cg = PaperRenderer.makeImage(request.paper, pageSize: request.pageSize, pixelWidth: request.pixelWidth,
                                               minimumLineWidth: 0.5, assetRoot: request.package) else { return nil }
        if let stored, let id {
            write(cg, to: stored, replacingOlderCoversOf: id)
        }
        return UIImage(cgImage: cg)
    }

    /// Decoded at display size, ready to draw (no decode on the main thread at first display).
    nonisolated private static func decode(_ url: URL, pixelWidth: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(Double(pixelWidth) * 1.6),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    nonisolated private static func coverFile(in directory: URL, notebookID: String, request: CoverRequest) -> URL {
        let stamp = Int((request.modified?.timeIntervalSinceReferenceDate ?? 0) * 1000)
        return directory.appending(path: "\(notebookID)_\(stamp)_\(request.pixelWidth).png")
    }

    nonisolated private static func notebookID(ofCoverFile url: URL) -> String {
        String(url.deletingPathExtension().lastPathComponent.split(separator: "_").first ?? "")
    }

    nonisolated private static func write(_ image: CGImage, to url: URL, replacingOlderCoversOf id: String) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        where notebookID(ofCoverFile: old) == id && old != url {
            try? fm.removeItem(at: old)
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

/// A notebook cover in the library: a book shape (spine left, page edges right, soft
/// shadow), a colour cover drawn in code, or the first page image from `LibraryCoverCache`. Until
/// the image arrives the cover shows its paper colour.
///
/// Scrolling cost: the cover gets its size from the cell instead of measuring itself,
/// and its shadow is a flat offset shape, not a blurred shadow (a blur is an offscreen render pass
/// for every visible cover on every frame).
struct LibraryCover: View {
    let title: String
    let info: NotebookInfo?
    let url: URL
    /// The cover's size in points (the cell knows it from the first page's aspect).
    let size: CGSize
    var showsTitle = true
    @State private var image: UIImage?
    /// The field log counted this cover when it appeared (drawn in its first frame), not when its task ran.
    @State private var countedAtAppear = false

    init(title: String, info: NotebookInfo?, url: URL, size: CGSize, showsTitle: Bool = true) {
        self.title = title
        self.info = info
        self.url = url
        self.size = size
        self.showsTitle = showsTitle
        // A cover already decoded draws in the cell's first frame.
        if let info, info.cover?.kind != .color || info.coverHasMarks == true, !info.locked {
            _image = State(initialValue: LibraryCoverCache.shared.cached(CoverRequest(info: info, package: url)))
        }
    }

    /// The largest cover of this page aspect that fits `box`.
    static func size(for info: NotebookInfo?, fitting box: CGSize) -> CGSize {
        let s = info?.firstPageSize ?? .letter
        let aspect = s.h > 0 ? CGFloat(s.w / s.h) : 612.0 / 792.0
        let w = min(box.width, box.height * aspect)
        return CGSize(width: w, height: w / aspect)
    }

    private var request: CoverRequest? {
        // A locked notebook never shows its pages, not even a cached cover. A cover page with
        // writing on it shows as the page, so it needs the page image too.
        guard let info, info.cover?.kind != .color || info.coverHasMarks == true, !info.locked else { return nil }
        return CoverRequest(info: info, package: url)
    }

    var body: some View {
        let _ = FrameMonitor.count("cover")
        let edge = PageBlockEdge.width(for: size.width)
        let faceWidth = size.width - edge
        let shape = NotebookCover.shape(faceWidth)
        let block = PageBlockEdge.shape(size.width)
        face
            .frame(width: faceWidth, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .overlay { if let variant = rimVariant { CoverRim(variant: variant, shape: shape) } }
            .frame(width: size.width, height: size.height, alignment: .leading)
            // The stacked page edge peeks out on the right, under the cover.
            .background(PageBlockEdge(edge: edge))
            .background(block.fill(Color.black.opacity(0.16)).offset(y: 2))
        .onAppear {
            if let id = request?.notebookID { LibraryLaunchCovers.noteCover(notebookID: id) }
            // Drawn in the cell's first frame: counted now (a task can start a few frames later on a busy launch).
            if request == nil {
                FieldPerf.coverPlain()
                countedAtAppear = true
            } else if image != nil {
                FieldPerf.coverRequested(cached: true)
                countedAtAppear = true
            }
        }
        .task(id: request) {
            let counted = countedAtAppear
            countedAtAppear = false
            guard let request else {
                image = nil
                if !counted { FieldPerf.coverPlain() }
                return
            }
            if let hit = LibraryCoverCache.shared.cached(request) {
                if !counted { FieldPerf.coverRequested(cached: true) }
                image = hit
                return
            }
            FrameMonitor.count("coverMiss")
            FieldPerf.coverRequested(cached: false)
            let asked = CACurrentMediaTime()
            image = await LibraryCoverCache.shared.image(request)
            FieldPerf.coverLoaded(after: CACurrentMediaTime() - asked)
        }
    }

    /// The colourway whose rim the cover gets: only while the face shows the design art.
    private var rimVariant: CoverCatalog.Variant? {
        guard info?.locked != true, !(info?.coverHasMarks == true && image != nil) else { return nil }
        return CoverCatalog.resolve(info?.cover)?.1
    }

    @ViewBuilder private var face: some View {
        if info?.locked == true {
            LockedCoverFace(width: size.width)
        } else if info?.coverHasMarks == true, let image {
            // The cover page as it looks, ink written on it included (the editor's page
            // thumbnail, cover art and ink in one image). Until it loads, the design below.
            Image(uiImage: image).resizable().interpolation(.medium).scaledToFill()
        } else if let (design, variant) = CoverCatalog.resolve(info?.cover) {
            // A designed cover (the Route family; old design ids draw as their Route design), drawn off
            // the main thread and shared by every notebook with that design and size. No title, as on
            // NotebookCover.
            CoverDesignThumbnail(design: design, variant: variant)
        } else if let cover = info?.cover, cover.kind == .color, let rgba = cover.rgba {
            CoverArt(rgba: rgba, title: title, showsTitle: showsTitle)
        } else if let image {
            Image(uiImage: image).resizable().interpolation(.medium).scaledToFill()
        } else if let info {
            Color(rgba: info.firstPaper.rgba ?? PaperRenderer.defaultPaperColor)
        } else {
            Color(.secondarySystemBackground)
                .overlay(Image(nib: "notebook").foregroundStyle(.secondary))
        }
    }
}

/// The block of pages behind a notebook cover, seen at its right edge.
/// 5.5 pt of light grey edge (#D9 to #F4 with fine page lines, a
/// darker last line) beside a 126 pt cover, the same height as the cover, its right corners
/// rounder than the cover's. Nib's own drawing: a few thin page lines on a light block.
struct PageBlockEdge: View {
    let edge: CGFloat

    /// 5.5 pt at the grid's 126 pt cover, in proportion elsewhere (list and search covers).
    static func width(for coverWidth: CGFloat) -> CGFloat { max(1.5, (coverWidth * 0.0437).rounded(toStep: 0.5)) }

    static func shape(_ width: CGFloat) -> UnevenRoundedRectangle {
        let r = max(2.5, width * 0.07)
        return UnevenRoundedRectangle(topLeadingRadius: r * 0.3, bottomLeadingRadius: r * 0.3,
                                      bottomTrailingRadius: r, topTrailingRadius: r)
    }

    /// One Canvas, no GeometryReader (a cell draws its cover in one pass).
    var body: some View {
        Canvas { ctx, size in
            let block = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 0)
            let clip = PageBlockEdge.shape(size.width).path(in: CGRect(origin: .zero, size: size))
            ctx.clip(to: clip)
            ctx.fill(block, with: .color(Color(white: 0.89)))
            // Page lines about a point apart across the visible edge, the outermost darker.
            let count = max(1, Int(edge / 1.3))
            for i in 0..<count {
                let x = size.width - edge + CGFloat(i + 1) * edge / CGFloat(count + 1)
                let line = Path(CGRect(x: x - 0.35, y: 0, width: 0.7, height: size.height))
                ctx.fill(line, with: .color(Color(white: i.isMultiple(of: 2) ? 0.96 : 0.82)))
            }
            ctx.stroke(clip, with: .color(Color(white: 0.57)), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}

private extension CGFloat {
    func rounded(toStep step: CGFloat) -> CGFloat { (self / step).rounded() * step }
}
