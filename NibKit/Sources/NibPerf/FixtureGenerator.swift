import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import NibFormat
import NibRender
import NibStore

/// What a performance fixture contains. Same spec and seed, same library: titles, folders, covers,
/// papers, page counts, PDF content and ink are drawn from a seeded generator (package and page ids are
/// fresh UUIDs, as for any new notebook).
public struct FixtureSpec: Sendable, Hashable {
    public var name: String
    /// Ordinary notebooks, spread over the root and the folders.
    public var notebooks: Int
    public var folders: Int
    public var pagesPerNotebook: Int
    /// One extra notebook with this many template pages (0 for none), titled `Big Notebook`.
    public var bigNotebookPages: Int
    /// One extra notebook made from a generated PDF with this many pages (0 for none), titled `Big PDF`.
    public var pdfPages: Int
    /// Strokes per page when an ink provider is given (0 for none).
    public var strokesPerPage: Int
    /// One extra notebook of this many pages with `imagesPerPage` image objects each (0 for none), titled
    /// `Image Notebook`: camera-size JPEG photos and large PNG screenshots, every one different.
    public var imagePages: Int
    public var imagesPerPage: Int
    public var seed: UInt64

    public init(name: String, notebooks: Int, folders: Int = 0, pagesPerNotebook: Int = 1, bigNotebookPages: Int = 0,
                pdfPages: Int = 0, strokesPerPage: Int = 0, imagePages: Int = 0, imagesPerPage: Int = 0,
                seed: UInt64 = 13) {
        self.name = name
        self.notebooks = notebooks
        self.folders = folders
        self.pagesPerNotebook = pagesPerNotebook
        self.bigNotebookPages = bigNotebookPages
        self.pdfPages = pdfPages
        self.strokesPerPage = strokesPerPage
        self.imagePages = imagePages
        self.imagesPerPage = imagesPerPage
        self.seed = seed
    }

    /// Budget fixtures (slice-plan "Performance budget"):
    /// - `smoke`: 12 notebooks, 2 folders, a 40-page notebook, a 30-page PDF (tests, quick checks)
    /// - `library-200`: cold launch budget (200 notebooks, 10 folders)
    /// - `library-500`: library scroll, memory and search budgets (500 notebooks, 20 folders)
    /// - `notebook-300`: sidebar thumbnails budget (one 300-page inked notebook)
    /// - `pdf-900`: open and memory budgets (one 900-page PDF)
    /// - `pdf-500`: import budget reference (one 500-page PDF)
    /// - `images-7x8`: image-heavy open (one 7-page notebook with 8 photos and screenshots per page, like the
    ///   benchmark's 7-page, 53-image notebook)
    /// - `empty`: nothing, so `-NibFixture empty` only wipes the test library (a test that reuses a named library)
    /// - `notebook-dense`: dense pages (one 12-page notebook, 2,000 PencilKit strokes a page; accessibility tree cost)
    public static let presets: [FixtureSpec] = [
        FixtureSpec(name: "smoke", notebooks: 12, folders: 2, pagesPerNotebook: 2, bigNotebookPages: 40, pdfPages: 30,
                    strokesPerPage: 12),
        FixtureSpec(name: "library-200", notebooks: 200, folders: 10, pagesPerNotebook: 2, strokesPerPage: 20),
        FixtureSpec(name: "library-500", notebooks: 500, folders: 20, pagesPerNotebook: 1, strokesPerPage: 10),
        FixtureSpec(name: "notebook-300", notebooks: 0, bigNotebookPages: 300, strokesPerPage: 60),
        FixtureSpec(name: "notebook-dense", notebooks: 0, bigNotebookPages: 12, strokesPerPage: 2000),
        FixtureSpec(name: "pdf-900", notebooks: 0, pdfPages: 900),
        FixtureSpec(name: "pdf-500", notebooks: 0, pdfPages: 500),
        FixtureSpec(name: "images-7x8", notebooks: 0, strokesPerPage: 20, imagePages: 7, imagesPerPage: 8),
        FixtureSpec(name: "empty", notebooks: 0),
    ]

    public static func preset(_ name: String) -> FixtureSpec? { presets.first { $0.name == name } }
}

/// What generation made, and how long it took.
public struct FixtureReport: Sendable, CustomStringConvertible {
    public var notebooks = 0
    public var folders = 0
    public var pages = 0
    public var seconds = 0.0
    public var titles: [String] = []

    public var description: String {
        String(format: "%d notebooks, %d folders, %d pages in %.1f s", notebooks, folders, pages, seconds)
    }
}

/// Encoded ink for one page: `(seed, strokes, page size)` to `(data, contentVersion)`. NibKit has no
/// PencilKit, so the app passes one (App/System/PerfHarness.swift); host tests pass none.
public typealias FixtureInk = @Sendable (_ seed: UInt64, _ strokes: Int, _ pageSize: Size) -> (data: Data, contentVersion: Int)?

/// A small deterministic random number generator (SplitMix64).
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

public enum FixtureGenerator {
    static let subjects = ["Biology", "Chemistry", "Physics", "History", "Literature", "Calculus", "Statistics",
                           "Economics", "Psychology", "German", "Spanish", "Philosophy", "Art History", "Anatomy",
                           "Algorithms", "Geography", "Music Theory", "Law", "Sociology", "Astronomy"]
    static let kinds = ["Lecture", "Notes", "Homework", "Exam Prep", "Lab", "Reading", "Summary", "Project"]

    /// The notebook titles a spec produces, in creation order (deterministic).
    public static func titles(_ spec: FixtureSpec) -> [String] {
        var rng = SeededRandom(seed: spec.seed)
        return (0..<spec.notebooks).map { i in
            let s = subjects[Int(rng.next() % UInt64(subjects.count))]
            let k = kinds[Int(rng.next() % UInt64(kinds.count))]
            return String(format: "%@ %@ %03d", s, k, i + 1)
        }
    }

    /// Writes the fixture into `root.documents` (which should be empty; nothing is deleted here).
    public static func generate(_ spec: FixtureSpec, root: StorageRoot, ink: FixtureInk? = nil,
                                createdBy: CreatedBy? = CreatedBy(app: "Nib fixtures")) async throws -> FixtureReport {
        let clock = ContinuousClock.now
        var report = FixtureReport()
        let fm = FileManager.default
        try fm.createDirectory(at: root.documents, withIntermediateDirectories: true)
        var rng = SeededRandom(seed: spec.seed ^ 0xF01D)

        var folders: [URL] = []
        for i in 0..<spec.folders {
            let url = root.documents.appending(path: "\(subjects[i % subjects.count]) \(i / subjects.count + 1)",
                                               directoryHint: .isDirectory)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            let palette = ["#7DBDF8FF", "#FF9F45FF", "#5AD35DFF", "#FF5F5FFF", "#CFA4F7FF", "#FFCD22FF"]
            let style = #"{"rgba":"\#(palette[i % palette.count])"}"#
            try Data(style.utf8).write(to: url.appending(path: ".nibfolder.json"))
            folders.append(url)
        }
        report.folders = folders.count

        let size = PaperCatalog.standard.portrait
        for (i, title) in titles(spec).enumerated() {
            // Every third notebook goes into a folder.
            let folder = (!folders.isEmpty && i % 3 == 2) ? folders[i % folders.count] : root.documents
            let style = PaperCatalog.styles[Int(rng.next() % UInt64(PaperCatalog.styles.count))]
            let color = style.colors[Int(rng.next() % UInt64(style.colors.count))]
            let design = CoverCatalog.designs[Int(rng.next() % UInt64(CoverCatalog.designs.count))]
            let variant = design.variants[Int(rng.next() % UInt64(design.variants.count))]
            let cover: Cover? = rng.next() % 5 == 0 ? nil : design.cover(variant)
            report.pages += try await notebook(title, in: folder, root: root, pages: spec.pagesPerNotebook, size: size,
                                               paper: PaperCatalog.paper(style, color: color), cover: cover,
                                               ink: ink, strokes: spec.strokesPerPage, seed: spec.seed &+ UInt64(i),
                                               createdBy: createdBy)
            report.notebooks += 1
            report.titles.append(title)
        }

        if spec.bigNotebookPages > 0 {
            report.pages += try await notebook("Big Notebook", in: root.documents, root: root,
                                               pages: spec.bigNotebookPages, size: size,
                                               paper: PaperCatalog.paper(PaperCatalog.ruledNarrow, color: PaperCatalog.yellow),
                                               cover: CoverCatalog.junction.cover(CoverCatalog.junction.variants[0]),
                                               ink: ink, strokes: spec.strokesPerPage, seed: spec.seed &+ 0xB16,
                                               createdBy: createdBy)
            report.notebooks += 1
            report.titles.append("Big Notebook")
        }

        if spec.pdfPages > 0 {
            let pdf = makePDF(pages: spec.pdfPages, size: PaperCatalog.letter.portrait, seed: spec.seed)
            let package = try await NotebookPackage.create(fromPDF: pdf, in: root.documents, title: "Big PDF", root: root,
                                                           createdBy: createdBy)
            _ = try await package.close()
            report.pages += spec.pdfPages
            report.notebooks += 1
            report.titles.append("Big PDF")
        }
        if spec.imagePages > 0 {
            report.pages += try await imageNotebook(root: root, pages: spec.imagePages, perPage: spec.imagesPerPage,
                                                    size: size, ink: ink, strokes: spec.strokesPerPage, seed: spec.seed,
                                                    createdBy: createdBy)
            report.notebooks += 1
            report.titles.append("Image Notebook")
        }
        report.seconds = Double(Perf.milliseconds(ContinuousClock.now - clock)) / 1000
        return report
    }

    /// Pages tiled with images (two columns), even ones photos (3024 x 4032 JPEG), odd ones screenshots
    /// (2388 x 1668 PNG), all different, plus some ink.
    static func imageNotebook(root: StorageRoot, pages: Int, perPage: Int, size: Size, ink: FixtureInk?, strokes: Int,
                              seed: UInt64, createdBy: CreatedBy?) async throws -> Int {
        let package = try await NotebookPackage.create(in: root.documents, title: "Image Notebook", root: root,
                                                       defaults: NotebookDefaults(pageSize: size, paper: .blank),
                                                       createdBy: createdBy)
        var ids = await package.manifest.pages.map(\.id)
        while ids.count < pages { ids.append(try await package.addPage(after: ids.last)) }
        let rows = (perPage + 1) / 2
        let gap = 16.0
        let cellW = (size.w - gap * 3) / 2, cellH = (size.h - gap * Double(rows + 1)) / Double(rows)
        for (n, id) in ids.enumerated() {
            _ = try await package.loadPage(id)
            var objects = try await package.loadObjects(id)
            for k in 0..<perPage {
                let photo = k % 2 == 0
                let index = UInt64(n * perPage + k)
                let (w, h) = photo ? (3024, 4032) : (2388, 1668)
                guard let data = syntheticImage(width: w, height: h, seed: seed &+ index &* 104_729, photo: photo) else { continue }
                let asset = try await package.importAsset(data, ext: photo ? "jpg" : "png")
                let aspect = Double(w) / Double(h)
                var fw = cellW, fh = cellW / aspect
                if fh > cellH { fh = cellH; fw = cellH * aspect }
                let frame = Rect(x: gap + Double(k % 2) * (cellW + gap) + (cellW - fw) / 2,
                                 y: gap + Double(k / 2) * (cellH + gap) + (cellH - fh) / 2, w: fw, h: fh)
                let z = try objects.layers[0].zForNewObject(.belowInk)
                objects.layers[0].items.append(.image(ImageObject(header: ObjectHeader(z: z, frame: frame), asset: asset,
                                                                  pixelSize: Size(w: Double(w), h: Double(h)))))
            }
            try await package.stageObjects(page: id, objects: objects, editGeneration: 1)
            if let ink, strokes > 0, let page = ink(seed &+ UInt64(n) &* 7919, strokes, size) {
                try await package.stage(page: id, data: page.data, contentVersion: page.contentVersion, editGeneration: 1)
            }
        }
        _ = try await package.flush()
        _ = try await package.close()
        return ids.count
    }

    /// A picture with gradients, shapes and fine detail (so a decoder has real work), JPEG or PNG.
    static func syntheticImage(width: Int, height: Int, seed: UInt64, photo: Bool) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var rng = SeededRandom(seed: seed)
        func unit() -> CGFloat { CGFloat(rng.next() % 10_000) / 10_000 }
        let a = CGColor(srgbRed: unit(), green: unit(), blue: unit(), alpha: 1)
        let b = CGColor(srgbRed: unit(), green: unit(), blue: unit(), alpha: 1)
        if let g = CGGradient(colorsSpace: space, colors: [a, b] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: width, y: height), options: [])
        }
        for _ in 0..<(photo ? 60 : 40) {
            ctx.setFillColor(CGColor(srgbRed: unit(), green: unit(), blue: unit(), alpha: 0.4 + unit() * 0.6))
            let r = CGRect(x: unit() * CGFloat(width), y: unit() * CGFloat(height),
                           width: unit() * CGFloat(width) / 3, height: unit() * CGFloat(height) / 3)
            if photo { ctx.fillEllipse(in: r) } else { ctx.fill(r) }
        }
        // Fine lines (text-like rows on screenshots, texture on photos).
        ctx.setStrokeColor(CGColor(gray: photo ? 1 : 0.1, alpha: 0.5))
        ctx.setLineWidth(2)
        var y: CGFloat = 20
        while y < CGFloat(height) {
            ctx.move(to: CGPoint(x: 40, y: y))
            ctx.addLine(to: CGPoint(x: 40 + unit() * CGFloat(width - 80), y: y + (photo ? unit() * 30 : 0)))
            y += photo ? 23 : 31
        }
        ctx.strokePath()
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        let type = (photo ? UTType.jpeg : UTType.png).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, photo ? [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary : nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    static func notebook(_ title: String, in folder: URL, root: StorageRoot, pages: Int, size: Size, paper: Paper,
                         cover: Cover?, ink: FixtureInk?, strokes: Int, seed: UInt64,
                         createdBy: CreatedBy?) async throws -> Int {
        let package = try await NotebookPackage.create(in: folder, title: title, root: root,
                                                       defaults: NotebookDefaults(pageSize: size, paper: paper),
                                                       cover: cover, createdBy: createdBy)
        var ids = await package.manifest.pages.map(\.id)
        while ids.count < pages { ids.append(try await package.addPage(after: ids.last)) }
        if let ink, strokes > 0 {
            for (n, id) in ids.enumerated() {
                if let page = ink(seed &+ UInt64(n) &* 7919, strokes, size) {
                    try await package.stage(page: id, data: page.data, contentVersion: page.contentVersion,
                                            editGeneration: 1)
                }
            }
        }
        _ = try await package.close()
        return ids.count
    }

    /// A PDF of `pages` pages with a heading and body lines on each (vector text-like bars, no fonts),
    /// so it renders quickly and the same way everywhere.
    public static func makePDF(pages: Int, size: Size, seed: UInt64) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: size.w, height: size.h)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        var rng = SeededRandom(seed: seed ^ 0x9DF)
        for p in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
            ctx.fill(CGRect(x: 72, y: size.h - 96, width: 200 + Double(p % 5) * 30, height: 18))
            var y = size.h - 140
            while y > 80 {
                let w = 300 + Double(rng.next() % 160)
                ctx.setFillColor(CGColor(gray: 0.35, alpha: 1))
                ctx.fill(CGRect(x: 72, y: y, width: w, height: 6))
                y -= 16
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
