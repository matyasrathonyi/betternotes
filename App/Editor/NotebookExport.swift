import UIKit
import Synchronization
import NibFormat
import NibStore
import NibRender
import NibEditing
import NibInk
import NibStroke
import NibSearch
import NibInkFile
import PDFKit
import CoreText
import NibInkFile

/// Flattened PDF export of an open notebook (Share > Export This Page / Export All, PDF, Flattened).
///
/// Paper is vector (template lines, or the imported PDF page itself). Ink is vector too: each page's strokes, read
/// from Nib's own page model (`NibDrawing`), go into the page as paths (`EngineInk.drawVector`; the pencil's graphite
/// as an image at 300 dpi). Text boxes and images are drawn below or above the ink as on screen.
enum NotebookExport {
    enum Range: Equatable {
        case all
        case page(Int)
        /// Pages picked in the sidebar's Select Pages mode, exported in page order.
        case pages([Int])

        func count(of total: Int) -> Int { NotebookExport.indices(self, count: total).count }
    }

    /// The Export sheet's choices.
    struct Options: Sendable, Equatable {
        /// `nib` is the `.nibnote` package (Nib's own-format card); `nibInk` is open ink JSON
        /// (FORMAT.md section 7), the fourth card.
        enum Format: Sendable, Equatable, CaseIterable { case pdf, image, nib, nibInk }
        var format: Format = .pdf
        /// Without extension; empty means the notebook title.
        var filename = ""
        var includeBackground = true
        var includeAnnotation = true
        /// Sticky notes are part of the export unless switched off.
        var includeStickyNotes = true
        var imagesAsZip = false
        /// PDF Data Format: Flattened (ink drawn into the page, the default) or
        /// Editable (each stroke a PDF ink annotation that other PDF apps can move, recolour or delete).
        var pdfEditable = false
        /// Enable Handwriting Recognition (on by default): the handwriting's
        /// recognised text is written under the ink as invisible PDF text, so the PDF is searchable and
        /// its text can be selected. Read on device (Vision, the search index's cache when it has one).
        var recognizeHandwriting = true
        /// Include Comments for the Nib format (off by default): off, the
        /// copy's objects files lose every comment (`PageObjects.removingComments`).
        var includeComments = false
    }

    /// Cancel for a running export: checked before every page.
    nonisolated final class CancelFlag: Sendable {
        private let flag = Atomic<Bool>(false)
        func cancel() { flag.store(true, ordering: .relaxed) }
        var isCancelled: Bool { flag.load(ordering: .relaxed) }
    }

    /// Pages done so far and the total, reported on the main actor.
    typealias Progress = @MainActor @Sendable (_ done: Int, _ total: Int) -> Void

    private struct Job: Sendable {
        var url: URL
        var title: String
        var assetRoot: URL
        var pages: [PDFExporter.Page]
        var inks: [InkSource]
        var objects: [PageObjects?]
        var includeBackground = true
        var includeAnnotation = true
        /// Editable: the ink is left out of the page drawing and added as annotations afterwards.
        var editable = false
        /// Recognised lines with boxes, per page (empty when off).
        var texts: [[RecognizedInk.Line]] = []
    }

    /// `o` without its sticky notes (Include Sticky Notes off).
    nonisolated static func withoutStickyNotes(_ o: PageObjects?) -> PageObjects? {
        guard var o else { return nil }
        for k in o.layers.indices {
            o.layers[k].items.removeAll { if case .text(let t) = $0 { t.isSticky } else { false } }
        }
        return o
    }

    /// Runs an export with the sheet's options and returns the file (or files) to share. Everything
    /// heavy runs off the main thread; `progress` counts pages; `cancel` stops before the next page
    /// and the half-written output is deleted.
    static func run(session: NotebookSession, range: Range, options: Options, directory: URL? = nil,
                    handwritingCache: URL? = nil,
                    cancel: CancelFlag, progress: @escaping Progress) async throws -> [URL] {
        // Field log: one `export` event per document (pages, total, per page median from the progress calls).
        let clock = FieldExportClock(format: "\(options.format)", pages: range.count(of: session.pages.count))
        do {
            let urls = try await runFormat(session: session, range: range, options: options, directory: directory,
                                           handwritingCache: handwritingCache, cancel: cancel) { done, total in
                clock.progress(done: done, total: total)
                progress(done, total)
            }
            clock.finish("done")
            return urls
        } catch {
            clock.finish(error is CancellationError ? "cancelled" : "failed")
            throw error
        }
    }

    private static func runFormat(session: NotebookSession, range: Range, options: Options, directory: URL?,
                                  handwritingCache: URL?, cancel: CancelFlag, progress: @escaping Progress) async throws -> [URL] {
        var name = NameRules.sanitize(options.filename.trimmingCharacters(in: .whitespaces))
        if options.filename.trimmingCharacters(in: .whitespaces).isEmpty {
            name = NameRules.sanitize(session.title)
            if case .page(let i) = range { name += " - Page \(i + 1)" }
        }
        switch options.format {
        case .pdf:
            return [try await makePDF(session: session, range: range, directory: directory, name: name,
                                      includeBackground: options.includeBackground,
                                      includeAnnotation: options.includeAnnotation,
                                      includeStickyNotes: options.includeStickyNotes,
                                      editable: options.pdfEditable,
                                      handwriting: options.recognizeHandwriting && options.includeAnnotation
                                        ? HandwritingText(cache: handwritingCache, caches: !PackageFiles.isLocked(await session.package.url))
                                        : nil,
                                      cancel: cancel, progress: progress)]
        case .image:
            return try await makeImages(session: session, range: range, options: options, name: name,
                                        directory: directory, cancel: cancel, progress: progress)
        case .nib:
            return [try await makePackageCopy(session: session, name: name, directory: directory,
                                              includeComments: options.includeComments)]
        case .nibInk:
            let custom = options.filename.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name
            return [try await makeNibInk(session: session, range: range, directory: directory, name: custom)]
        }
    }

    /// Writes the PDF into a fresh temporary folder (or `directory`) and returns its URL.
    static func makePDF(session: NotebookSession, range: Range, directory: URL? = nil, name: String? = nil,
                        includeBackground: Bool = true, includeAnnotation: Bool = true, includeStickyNotes: Bool = true,
                        editable: Bool = false, handwriting: HandwritingText? = nil,
                        cancel: CancelFlag = CancelFlag(), progress: Progress? = nil) async throws -> URL {
        let all = session.pages
        let indices = indices(range, count: all.count)
        guard !indices.isEmpty else { throw CocoaError(.fileWriteUnknown) }

        var pages: [PDFExporter.Page] = []
        var objects: [PageObjects?] = []
        let inks = includeAnnotation ? await inkSources(session: session, indices: indices) : indices.map { _ in .none }
        for i in indices {
            let page = all[i]
            pages.append(PDFExporter.Page(size: page.size, paper: page.paper, rotation: page.rotation))
            var o = includeAnnotation ? page.objects : nil
            if includeAnnotation, o == nil, page.objectsState == .notLoaded { o = try? await session.package.loadObjects(page.id) }
            if !includeStickyNotes { o = withoutStickyNotes(o) }
            objects.append(o.flatMap { PageObjectEditing.hasObjects($0) ? $0 : nil })
            if cancel.isCancelled { throw CancellationError() }
        }
        // Import phase 4a: link areas become PDF link annotations (a page link only when that page is exported).
        let exportIndex = Dictionary(indices.enumerated().map { (all[$0.element].id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        for k in pages.indices { pages[k].links = PDFExporter.links(objects[k]) { exportIndex[$0] } }

        let folder = try exportFolder(directory)
        var fileName = name ?? NameRules.sanitize(session.title)
        if name == nil, case .page(let i) = range { fileName += " - Page \(i + 1)" }
        var texts: [[RecognizedInk.Line]] = []
        if let handwriting { texts = try await handwriting.lines(inks, cancel: cancel) }
        let job = Job(url: folder.appending(path: fileName + ".pdf"), title: session.title,
                      assetRoot: await session.package.url, pages: pages, inks: inks, objects: objects,
                      includeBackground: includeBackground, includeAnnotation: includeAnnotation,
                      editable: editable && includeAnnotation, texts: texts)
        let total = pages.count
        do {
            try await Task.detached(priority: .userInitiated) {
                try write(job, shouldContinue: { i in
                    if let progress { Task { @MainActor in progress(i, total) } }
                    return !cancel.isCancelled
                })
                if job.editable { try addInkAnnotations(job) }
            }.value
        } catch {
            try? FileManager.default.removeItem(at: job.url)
            throw error
        }
        if let progress { progress(total, total) }
        return job.url
    }

    /// One PNG per page at 2 px per point; a folder of them, or one zip (Export Images as Zip File).
    private static func makeImages(session: NotebookSession, range: Range, options: Options, name: String,
                                   directory: URL?, cancel: CancelFlag, progress: @escaping Progress) async throws -> [URL] {
        let indices = indices(range, count: session.pages.count)
        guard !indices.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let folder = try exportFolder(directory)
        let target = indices.count > 1 || options.imagesAsZip
            ? folder.appending(path: name, directoryHint: .isDirectory) : folder
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let assetRoot = await session.package.url
        var urls: [URL] = []
        for (n, i) in indices.enumerated() {
            if cancel.isCancelled { try? FileManager.default.removeItem(at: target); throw CancellationError() }
            let page = session.pages[i]
            let source = options.includeAnnotation ? await inkSources(session: session, indices: [i])[0] : .none
            var objects = options.includeAnnotation ? page.objects : nil
            if options.includeAnnotation, objects == nil, page.objectsState == .notLoaded {
                objects = try? await session.package.loadObjects(page.id)
            }
            if !options.includeStickyNotes { objects = withoutStickyNotes(objects) }
            let file = target.appending(path: indices.count == 1 ? "\(name).png" : String(format: "Page %03d.png", i + 1))
            guard let pixelWidth = Size.pixelCount(page.size.w * 2) else { throw CocoaError(.fileWriteUnknown) }
            let include = (options.includeBackground, options.includeAnnotation)
            try await Task.detached(priority: .userInitiated) {
                let drawing = source.ink()
                guard let image = PageThumbnailRenderer.renderNow(
                    paper: page.paper, size: page.size, rotation: page.rotation, drawing: drawing, objects: objects,
                    pixelWidth: pixelWidth, assetRoot: assetRoot, includePaper: include.0, includeAnnotation: include.1),
                    let png = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: file, options: .atomic)
            }.value
            urls.append(file)
            progress(n + 1, indices.count)
        }
        guard options.imagesAsZip else { return urls }
        let zip = try await zipFolder(target, name: name, into: folder)
        try? FileManager.default.removeItem(at: target)
        return [zip]
    }

    /// A zip of `folder`, made by the system's coordinated read for uploading (no zip code of our own).
    private static func zipFolder(_ folder: URL, name: String, into parent: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            var result: Result<URL, any Error> = .failure(CocoaError(.fileWriteUnknown))
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordError) { zipped in
                let out = parent.appending(path: name + ".zip")
                do {
                    try? FileManager.default.removeItem(at: out)
                    try FileManager.default.copyItem(at: zipped, to: out)
                    result = .success(out)
                } catch {
                    result = .failure(error)
                }
            }
            if let coordError { throw coordError }
            return try result.get()
        }.value
    }

    /// The own-format export: a copy of the open `.nibnote` package after a save, so
    /// everything stays editable in Nib and readable without it (FORMAT.md). The copy keeps the
    /// notebook's id; caches such as thumbnails go along (small, regenerable).
    /// Without comments: each copied objects file with a comment is read, stripped and written
    /// back through `PackageFiles`, so a locked notebook's copy stays sealed with its own key (the copy
    /// keeps `lock.json`; the open session has the key in memory). Any failure deletes the copy and
    /// throws: a copy that should have lost its comments is never handed out with them.
    private static func makePackageCopy(session: NotebookSession, name: String, directory: URL?,
                                        includeComments: Bool = true) async throws -> URL {
        await session.flush()
        let source = await session.package.url
        let folder = try exportFolder(directory)
        let out = folder.appending(path: name + ".nibnote", directoryHint: .isDirectory)
        try await Task.detached(priority: .userInitiated) {
            var copyError: (any Error)?
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordError) { src in
                do { try FileManager.default.copyItem(at: src, to: out) } catch { copyError = error }
            }
            if let coordError { throw coordError }
            if let copyError { throw copyError }
            if !includeComments {
                do { try stripComments(in: out) } catch {
                    try? FileManager.default.removeItem(at: out)
                    throw error
                }
            }
        }.value
        return out
    }

    /// Removes every object comment from the package at `package` (an export copy, never the original).
    nonisolated static func stripComments(in package: URL) throws {
        let manifestData = try PackageFiles.read(package.appending(path: NibFormat.manifestFileName))
        let manifest = try NibJSON.decode(Manifest.self, from: manifestData)
        for page in manifest.pages {
            // Never a file outside the export copy (a path from the manifest that leads out of it).
            guard let file = ContainedPath.url(page.objects ?? Page.objectsPath(for: page.id), in: package),
                  FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { continue }
            let data = try PackageFiles.read(file)
            guard !data.isEmpty else { continue }
            let objects = try NibJSON.decode(PageObjects.self, from: data)
            guard let stripped = objects.removingComments() else { continue }
            try PackageFiles.sealed(NibJSON.encode(stripped), for: file).write(to: file, options: .atomic)
        }
    }

    static func indices(_ range: Range, count: Int) -> [Int] {
        switch range {
        case .all: Array(0..<count)
        case .page(let i): (0..<count).contains(i) ? [i] : []
        case .pages(let list): Array(Set(list.filter { (0..<count).contains($0) })).sorted()
        }
    }

    /// Where a page's ink comes from during an export, read one page at a time (the
    /// export never holds every page's ink at once).
    enum InkSource: Sendable {
        case none
        /// The page is open in the session (its newest version, saved or not).
        case ink(NibDrawing)
        /// Not loaded in this session, so nothing unsaved: the file on disk is current.
        case file(URL)

        /// The page's ink, nil when it has none or its file cannot be read (it exports blank).
        nonisolated func ink() -> NibDrawing? {
            switch self {
            case .none: return nil
            case .ink(let d): return d.isEmpty ? nil : d
            case .file: return storedBytes().flatMap { (try? NibDrawing(fileData: $0)).flatMap { $0.isEmpty ? nil : $0 } }
            }
        }

        /// The ink file's bytes as stored (opened when the package is locked), not decoded. Nil for
        /// pages that are not read from a file.
        nonisolated func storedBytes() -> Data? {
            guard case .file(let url) = self else { return nil }
            var data: Data?
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { u in
                data = try? PackageFiles.read(u)
            }
            return data
        }
    }

    /// Each page's ink source; pages that cannot be read export blank.
    private static func inkSources(session: NotebookSession, indices: [Int]) async -> [InkSource] {
        let root = await session.package.url
        let manifest = await session.package.manifest
        return indices.map { i in
            let page = session.pages[i]
            if let d = page.ink { return .ink(d) }
            guard let entry = manifest.page(page.id), entry.inked else { return .none }
            switch page.state {
            case .notLoaded, .loaded, .needsReload: return .file(root.appending(path: entry.ink))
            default: return .none
            }
        }
    }

    /// A page's ink for the open ink export: the model of a page open in the session, else its `.nibink` file's bytes
    /// (decoded off the main actor), nil for an empty page or one that cannot be read.
    private enum StoredInk: Sendable {
        case model(NibDrawing)
        case file(Data)

        nonisolated func ink() throws -> NibDrawing {
            switch self {
            case .model(let d): d
            case .file(let data): try NibDrawing(fileData: data)
            }
        }
    }

    private static func inkData(session: NotebookSession, indices: [Int]) async -> [StoredInk?] {
        var inks: [StoredInk?] = []
        for i in indices {
            let page = session.pages[i]
            if let ink = page.ink {
                inks.append(ink.isEmpty ? nil : .model(ink))
            } else {
                switch try? await session.package.loadPage(page.id) {
                case .ink(let data): inks.append(.file(data))
                default: inks.append(nil)
                }
            }
        }
        return inks
    }

    /// `directory`, or a fresh temporary folder (earlier exports have been shared or saved by now).
    private static func exportFolder(_ directory: URL?) throws -> URL {
        let folder: URL
        if let directory {
            folder = directory
        } else {
            let exports = FileManager.default.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: exports)
            folder = exports.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: Open ink

    /// Open ink export (FORMAT.md section 7): one `nib.ink` v1 document per page. A page exports as
    /// `<title> - Page N.json`; the whole notebook as a folder `<title> (Nib Ink)` holding
    /// `Page 001.json`, `Page 002.json`, ... in page order. Returns the file or folder URL.
    /// `name` (the sheet's filename) replaces the whole file or folder name when given.
    static func makeNibInk(session: NotebookSession, range: Range, directory: URL? = nil,
                           name custom: String? = nil) async throws -> URL {
        let indices = indices(range, count: session.pages.count)
        guard !indices.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let inks = await inkData(session: session, indices: indices)
        let folder = try exportFolder(directory)
        let name = NameRules.sanitize(session.title)
        let target: URL
        let files: [URL]
        if case .page(let i) = range {
            target = folder.appending(path: custom.map { $0 + ".json" } ?? InkExportNaming.pageFile(title: name, pageIndex: i))
            files = [target]
        } else {
            target = folder.appending(path: custom ?? InkExportNaming.folder(title: name), directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            files = InkExportNaming.folderFiles(pageCount: indices.count).map { target.appending(path: $0) }
        }
        let jobs = Array(zip(files, inks))
        try await Task.detached(priority: .userInitiated) {
            for (url, stored) in jobs {
                let drawing = try stored?.ink() ?? NibDrawing()
                try drawing.nibInkDocument.jsonData().write(to: url, options: .atomic)
            }
        }.value
        return target
    }

    private nonisolated static func write(_ job: Job, shouldContinue: (Int) -> Bool = { _ in true }) throws {
        let light = UITraitCollection(userInterfaceStyle: .light)
        try PDFExporter.write(to: job.url, pages: job.pages, title: job.title, assetRoot: job.assetRoot,
                              includeBackground: job.includeBackground, shouldContinue: shouldContinue) { i in
            // The page's strokes as vector paths, in the order the page shows them (FORMAT.md section 14); objects are
            // drawn as vectors around them in page order, so text stays text in the PDF.
            let engine = (job.editable ? nil : job.inks[i].ink())?.strokes ?? []
            let items = job.objects[i].map(PageObjectEditing.drawable) ?? []
            let text = job.texts.indices.contains(i) ? job.texts[i] : []
            let below = items.filter { !$0.aboveInk }.map(\.item), above = items.filter(\.aboveInk).map(\.item)
            let tape = TapeEditing.strips(in: job.objects[i])
            guard !engine.isEmpty || !items.isEmpty || !tape.isEmpty || !text.isEmpty else { return nil }
            let root = job.assetRoot
            func pass(_ list: [PageItem], tape: [TapeStrip] = []) -> ((CGContext) -> Void)? {
                list.isEmpty && tape.isEmpty ? nil : { ctx in
                    // Units of 1/4 pt: text and shapes stay vector, images decode at 288 dpi.
                    let k = PDFExporter.inkScale
                    ctx.scaleBy(x: 1 / k, y: 1 / k)
                    light.performAsCurrent {
                        PageObjectsRenderer.draw(list, in: ctx, scale: k, offset: .zero, assetRoot: root)
                        TapeDrawing.draw(tape, in: ctx, scale: k, assetRoot: root)
                    }
                }
            }
            let top = pass(above, tape: tape)
            let invisible: ((CGContext) -> Void)? = text.isEmpty ? top : { ctx in
                // Under the objects drawn above the ink.
                drawInvisibleText(text, in: ctx)
                if let top { ctx.saveGState(); top(ctx); ctx.restoreGState() }
            }
            let objectsBelow = pass(below)
            let belowInk: ((CGContext) -> Void)? = engine.isEmpty ? objectsBelow : { ctx in
                if let objectsBelow { ctx.saveGState(); objectsBelow(ctx); ctx.restoreGState() }
                EngineInk.drawVector(engine, in: ctx)
            }
            return PDFExporter.Ink(image: nil, rect: .zero, below: belowInk, above: invisible)
        }
    }

    // MARK: Editable PDF data and handwriting recognition

    /// Recognised handwriting for a PDF's text layer: the search index's cache first (same key as
    /// `NotebookSearchController`), else Vision on device. Lines without a box (a cached result of an older
    /// recogniser) cannot be placed and are left out.
    struct HandwritingText: Sendable {
        var cache: URL?
        var caches: Bool

        func lines(_ inks: [InkSource], cancel: CancelFlag) async throws -> [[RecognizedInk.Line]] {
            let store = cache.map { HandwritingStore(directory: $0) }
            let caches = caches
            return try await Task.detached(priority: .userInitiated) { () -> [[RecognizedInk.Line]] in
                let recognizer = HandwritingRecognizer()
                var out: [[RecognizedInk.Line]] = []
                for source in inks {
                    if cancel.isCancelled { throw CancellationError() }
                    // Speed U4: a page on disk is keyed on its file bytes, so a cache hit decodes and
                    // encodes nothing. A page open in the session (maybe unsaved) keys on its encoding,
                    // as in-notebook search does.
                    let bytes: Data, decode: (Data) -> NibDrawing?, encode: (NibDrawing) -> Data
                    switch source {
                    case .none:
                        out.append([])
                        continue
                    case .ink(let d):
                        guard !d.isEmpty else { out.append([]); continue }
                        let encoded = PageInk.encode(d).data
                        bytes = encoded
                        decode = { _ in d }
                        encode = { _ in encoded }
                    case .file:
                        guard let stored = source.storedBytes(), !stored.isEmpty else { out.append([]); continue }
                        bytes = stored
                        decode = { (try? NibDrawing(fileData: $0)).flatMap { $0.isEmpty ? nil : $0 } }
                        encode = { PageInk.encode($0).data }
                    }
                    let outcome = await HandwritingCacheLookup.resolve(
                        bytes: bytes, recognizer: recognizer.configuration, store: store, caches: caches,
                        decode: decode, encode: encode, recognize: { await recognizer.recognize($0) })
                    out.append((outcome.ink?.lines ?? []).filter { $0.box != nil })
                }
                return out
            }.value
        }
    }

    /// Each line as invisible text (PDF text render mode 3) stretched over its box, in page points
    /// with y down: found by PDF search and selectable, never drawn.
    nonisolated static func drawInvisibleText(_ lines: [RecognizedInk.Line], in ctx: CGContext) {
        for line in lines {
            guard let b = line.box, b.w > 1, b.h > 1 else { continue }
            let size = CGFloat(b.h) * 0.8
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attributed = NSAttributedString(string: line.text, attributes: [.font: font])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            guard width > 0 else { continue }
            ctx.saveGState()
            ctx.setTextDrawingMode(.invisible)
            ctx.translateBy(x: CGFloat(b.x), y: CGFloat(b.y + b.h * 0.8))
            ctx.scaleBy(x: CGFloat(b.w) / width, y: -1)
            ctx.textMatrix = .identity
            ctx.textPosition = .zero
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }
    }

    /// Editable PDF data: the written PDF gets each page's strokes as ink annotations,
    /// one annotation per colour and width, in PDF space (y up). Highlighter ink keeps its
    /// transparency.
    private nonisolated static func addInkAnnotations(_ job: Job) throws {
        guard let document = PDFDocument(url: job.url) else { throw CocoaError(.fileReadCorruptFile) }
        for (i, source) in job.inks.enumerated() {
            guard let drawing = source.ink(), let page = document.page(at: i) else { continue }
            let h = CGFloat(job.pages[i].size.h)
            let bounds = page.bounds(for: .mediaBox)
            var groups: [String: (color: UIColor, width: CGFloat, paths: [UIBezierPath])] = [:]
            var order: [String] = []
            for e in drawing.strokes {
                // Each stroke's own centre line and line width (2r). A masked stroke: only the runs of its centre line
                // inside the mask (an annotation is a line and a width).
                let pts = e.pagePoints
                guard !pts.isEmpty else { continue }
                let path = UIBezierPath()
                var open = false, runLength = 0
                for p in pts {
                    guard e.pageMask?.contains(p.point) ?? true else {
                        if open, runLength == 1 { path.addLine(to: path.currentPoint) }
                        open = false
                        continue
                    }
                    let q = CGPoint(x: p.x, y: h - p.y)
                    if open { path.addLine(to: q); runLength += 1 } else { path.move(to: q); open = true; runLength = 1 }
                }
                if open, runLength == 1 { path.addLine(to: path.currentPoint) }
                guard !path.isEmpty else { continue }
                let width = max(0.25, (pts.map(\.r).reduce(0, +) / Double(pts.count)) * 2)
                // A highlighter stroke keeps the transparency it draws with (`HighlighterInk.ink`, alpha 0.5).
                let c = e.tool == .highlighter ? HighlighterInk.ink(e.color) : e.color
                let color = UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
                var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, a: CGFloat = 0
                color.getRed(&r, green: &g, blue: &bl, alpha: &a)
                let w = (width * 4).rounded() / 4
                let key = String(format: "%.3f %.3f %.3f %.2f %.2f", r, g, bl, a, w)
                if groups[key] == nil { order.append(key); groups[key] = (color, w, []) }
                groups[key]?.paths.append(path)
            }
            for key in order {
                guard let group = groups[key] else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
                annotation.color = group.color
                let border = PDFBorder()
                border.lineWidth = group.width
                annotation.border = border
                for path in group.paths { annotation.add(path) }
                page.addAnnotation(annotation)
            }
        }
        guard document.write(to: job.url) else { throw CocoaError(.fileWriteUnknown) }
    }
}
