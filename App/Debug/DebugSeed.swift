#if DEBUG
import UIKit
import NibFormat
import NibStore
import NibRender
import NibEditing
import NibInk
import NibStroke
import NibInkFile

/// DEBUG only: `-NibSeedLibrary <name>` (with `-NibStorageRoot`) wipes that library and writes a
/// deterministic sample library before the library loads, for UI screenshots and tests. Never runs
/// without a forced storage root, so a real library is never touched.
@MainActor
enum DebugSeed {
    static let argument = "-NibSeedLibrary"

    static var requestedName: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: argument), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Called by `StorageSession.start()` for a forced local root, before the `LibraryStore` exists.
    static func seedIfRequested(_ root: StorageRoot?) async {
        guard let root, let name = requestedName else { return }
        // The page and PDF speed fixtures (`-NibSeedLibrary perf-pages`); `perf` is the library set.
        if name == "perf-pages" { return await PerfFixtures.write(root) }
        // Import phase 4a: a notebook with a PDF cover, page labels and link areas.
        if name == "phase4a" { return await seedLinkedNotes(root) }
        // App Store screenshots: `-NibSeedLibrary store -NibStoreDemo <dir>` (StoreSeed).
        if name == "store" { return await StoreSeed.write(root) }
        // Open at match: one item of each kind with "quokkafind" away from its start (OpenAtMatchUITests).
        if name == "open-at-match" { return await OpenAtMatchSeed.write(root) }
        // Old PencilKit pages (`-NibSeedLibrary ink-convert`; the conversion is gone, the name stays).
        if name == "ink-convert" {
            let fm = FileManager.default
            for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
            try? root.prepareLocalFolders()
            do {
                try await OldInk(root: root).write()
                NSLog("[NibSeed] seeded ink-convert library")
            } catch {
                NSLog("[NibSeed] seeding failed: \(error)")
            }
            return
        }
        guard name == "showcase" || name == "perf" || name == "routes" else {
            NSLog("[NibSeed] unknown seed library \(name)")
            return
        }
        let fm = FileManager.default
        for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
        try? root.prepareLocalFolders()
        do {
            if name == "perf" {
                // `-NibSeedLibrary perf [-NibSeedCount N]`: N notebooks (default 200) with first-page
                // thumbnails and 10 folders, for the library speed measurements.
                let args = ProcessInfo.processInfo.arguments
                let count = args.firstIndex(of: "-NibSeedCount").flatMap { i in
                    i + 1 < args.count ? Int(args[i + 1]) : nil } ?? 200
                try await ShowcaseSeed(root: root).writePerf(count: count)
                NSLog("[NibSeed] seeded perf library with \(count) notebooks")
                return
            }
            if name == "routes" {
                // Notebooks with Route covers, plus two with old cover ids (they draw as Route covers).
                try await ShowcaseSeed(root: root).writeRoutes()
                NSLog("[NibSeed] seeded routes library")
                return
            }
            try await ShowcaseSeed(root: root).write()
            NSLog("[NibSeed] seeded showcase library")
        } catch {
            NSLog("[NibSeed] seeding failed: \(error)")
        }
    }

    // MARK: Old PencilKit ink

    /// "Old Ink": a notebook as Nib wrote it before its own ink file (format version 2): three pages whose ink is
    /// `ink/<id>.pkdrawing`, PencilKit data (`LegacyInkFixtures.pencilKitDrawing`, real bytes PencilKit wrote, kept as
    /// data so no fixture links PencilKit). Since `.nibink` (no converter) these pages open blank and writable and the
    /// `.pkdrawing` files are never touched: the old-notebook fixture (`NibInkWiringUITests`). Written as raw files, as
    /// an older build left them. Deterministic.
    final class OldInk {
        let root: StorageRoot
        init(root: StorageRoot) { self.root = root }

        func write() async throws {
            let package = try await NotebookPackage.create(in: root.documents, title: "Old Ink", root: root,
                                                           defaults: NotebookDefaults(pageSize: .letter, paper: .blank),
                                                           cover: nil, createdBy: LibraryStore.createdBy,
                                                           attachPresenter: false)
            var ids = await package.manifest.pages.filter { !$0.paper.isCover }.map(\.id)
            while ids.count < 3 { ids.append(try await package.addPage(after: ids.last)) }
            let url = await package.url
            _ = try await package.close()
            var legacy: Set<String> = []
            for id in ids.prefix(3) {
                let path = "\(NibFormat.inkFolder)/\(id.rawValue).\(NibFormat.legacyInkExtension)"
                try FileManager.default.createDirectory(at: url.appending(path: NibFormat.inkFolder),
                                                        withIntermediateDirectories: true)
                try LegacyInkFixtures.pencilKitDrawing.write(to: url.appending(path: path), options: .atomic)
                legacy.insert(id.rawValue)
            }
            // The manifest as a version 2 writer left it: `.pkdrawing` paths, `inked`, PencilKit content versions.
            let manifestURL = url.appending(path: NibFormat.manifestFileName)
            guard var m = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any],
                  var pages = m["pages"] as? [[String: Any]] else { return }
            for i in pages.indices {
                guard let id = pages[i]["id"] as? String, legacy.contains(id) else { continue }
                pages[i]["ink"] = "\(NibFormat.inkFolder)/\(id).\(NibFormat.legacyInkExtension)"
                pages[i]["inked"] = true
                pages[i]["inkContentVersion"] = LegacyInkFixtures.pencilKitContentVersion
            }
            m["pages"] = pages
            m["formatVersion"] = 2
            m["minReaderFormatVersion"] = 0
            try JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys])
                .write(to: manifestURL, options: .atomic)
        }
    }

    // MARK: Showcase library

    final class ShowcaseSeed {
        let root: StorageRoot
        /// Rendered page content for thumbnails, filled by `fill`.
        private var drawings: [String: (NibDrawing, PageObjects?)] = [:]

        init(root: StorageRoot) { self.root = root }

        func folder(_ path: String) -> URL {
            path.isEmpty ? root.documents : root.documents.appending(path: path, directoryHint: .isDirectory)
        }

        /// Items are written oldest first, so with Last Modified sorting the notebooks come first and
        /// folders last.
        func write() async throws {
            let fm = FileManager.default
            for (name, hex) in [("Archive", "#5BBF6AFF"), ("Work", "#4A9DF7FF"), ("School", "#F7964AFF")] {
                let url = folder(name)
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
                try FolderStyle(rgba: RGBA(hex: hex)!).write(to: url)
            }
            _ = try await notebook("Literature", in: "School", paper: .template(.lined, spacing: 25, margin: 72),
                                   cover: nil, pages: [.words(lines: 10, color: .black)])
            _ = try await notebook("History", in: "School", paper: .template(.lined, spacing: 25, margin: 72),
                                   cover: .color(RGBA(hex: "#B5A28AFF")!), pages: [.words(lines: 8, color: .black)])
            _ = try await notebook("Quarterly Plan", in: "Work", paper: paper(.grid, 20, "#FFFFFFFF", "#D6D6D6FF"),
                                   cover: .color(RGBA(hex: "#232946FF")!), pages: [.words(lines: 6, color: .blue)])

            // Recently Deleted.
            let old = try await notebook("Old Draft", in: "", paper: .template(.dotted, spacing: 20),
                                         cover: .color(RGBA(hex: "#2F2F33FF")!), pages: [.words(lines: 5, color: .black)])
            _ = try await TrashStore(root: root).trash(old.url)

            let sketch = try await notebook("Sketchbook", in: "", paper: .blank, size: Size(w: 841.89, h: 595.28),
                                            cover: .color(RGBA(hex: "#7B4B94FF")!), pages: [.sketch, .blank])
            let cornell = try await notebook("Cornell Notes", in: "", paper: .template(.cornell, spacing: 24),
                                             cover: nil, pages: [.words(lines: 9, color: .black), .blank])
            let journal = try await notebook("Journal", in: "", paper: paper(.lined, 25, "#2B2B2EFF", "#4A4A50FF"),
                                             cover: .color(RGBA(hex: "#2E5E4EFF")!),
                                             pages: [.words(lines: 8, color: .white), .blank])
            let research = try await pdfNotebook("Research Paper")
            let meeting = try await notebook("Meeting Notes", in: "", paper: .template(.dotted, spacing: 20),
                                             cover: .color(RGBA(hex: "#F07167FF")!),
                                             pages: [.words(lines: 7, color: .black), .words(lines: 4, color: .blue)])
            let math = try await notebook("Math", in: "", paper: paper(.grid, 20, "#F9F7E9FF", "#D9D5C0FF"),
                                          cover: nil, pages: [.math, .words(lines: 5, color: .black), .blank])
            let biology = try await notebook("Biology", in: "", paper: paper(.lined, 20, "#FFFFFFFF", "#C9D6E8FF"),
                                             cover: nil,
                                             pages: [.biologyNotes, .biologyObjects, .words(lines: 12, color: .blue), .blank],
                                             bookmarks: [0, 2], outline: true)
            _ = (sketch, cornell, journal)

            try FavoritesFile(notebooks: [biology.id, math.id]).save(to: root.support.appending(path: "favorites.json"))
            var recents = RecentDocuments()
            let now = Date()
            // Five recents: the search page fills its five-cover row.
            for (i, id) in [cornell.id, research.id, meeting.id, math.id, biology.id].enumerated() {
                recents.record(id, at: now.addingTimeInterval(Double(i)))
            }
            try recents.save(to: root.support.appending(path: "recent-documents.json"))
        }

        /// The speed fixture: `count` notebooks at the root, every third with a colour cover, the
        /// others with a written first page and its thumbnail; ten folders.
        /// `-NibSeedLibrary routes`: ten notebooks, each with a different Route cover, and two with cover ids of
        /// the old catalogue (`journey`, `bright`), which resolve to Route covers. Oldest first.
        func writeRoutes() async throws {
            let picks: [(String, CoverCatalog.Design, CoverCatalog.Variant)] = [
                ("Physics", CoverCatalog.junction, CoverCatalog.metro),
                ("Chemistry", CoverCatalog.bundle, CoverCatalog.harbor),
                ("Spanish", CoverCatalog.jog, CoverCatalog.midnight),
                ("Travel", CoverCatalog.transfer, CoverCatalog.jade),
                ("Recipes", CoverCatalog.bow, CoverCatalog.lemon),
                ("Budget", CoverCatalog.highway, CoverCatalog.slate),
                ("Reading", CoverCatalog.spread, CoverCatalog.coral),
                ("Garden", CoverCatalog.bend, CoverCatalog.graphite),
                ("Ideas", CoverCatalog.crossing, CoverCatalog.jade),
                ("Lectures", CoverCatalog.overpass, CoverCatalog.tangerine),
            ]
            for (title, design, variant) in picks {
                _ = try await notebook(title, in: "", paper: .template(.lined, spacing: 25, margin: 72),
                                       cover: design.cover(variant), pages: [.words(lines: 6, color: .black)])
            }
            _ = try await notebook("Old Cover A", in: "", paper: .template(.dotted, spacing: 20),
                                   cover: .design("journey", variant: "navy", rgba: RGBA(hex: "#1E2240FF")!),
                                   pages: [.words(lines: 5, color: .black)])
            _ = try await notebook("Old Cover B", in: "", paper: .template(.dotted, spacing: 20),
                                   cover: .design("bright", variant: "sky", rgba: RGBA(hex: "#4FD3F2FF")!),
                                   pages: [.words(lines: 5, color: .blue)])
        }

        func writePerf(count: Int) async throws {
            let fm = FileManager.default
            for i in 0..<10 {
                let url = folder("Folder \(i + 1)")
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
                try FolderStyle(rgba: RGBA(hex: ["#F7964AFF", "#4A9DF7FF", "#5BBF6AFF"][i % 3])!).write(to: url)
            }
            let covers = ["#F07167FF", "#2E5E4EFF", "#7B4B94FF", "#232946FF", "#B5A28AFF"]
            for i in 0..<count {
                let cover: Cover? = i % 3 == 0 ? .color(RGBA(hex: covers[i % covers.count])!) : nil
                _ = try await notebook("Notebook \(i + 1)", in: "", paper: paper(.lined, 20, "#FFFFFFFF", "#C9D6E8FF"),
                                       cover: cover, pages: [.words(lines: 4 + i % 8, color: i % 2 == 0 ? .black : .blue)])
            }
            // `-NibSeedPDF N`: N three-page PDF notebooks "PDF 1" ... (PDF paper; cover speed runs).
            let args = ProcessInfo.processInfo.arguments
            let pdfs = args.firstIndex(of: "-NibSeedPDF").flatMap { i in i + 1 < args.count ? Int(args[i + 1]) : nil } ?? 0
            for i in 0..<pdfs {
                let package = try await NotebookPackage.create(fromPDF: PerfFixtures.pdf(pages: 3), in: root.documents,
                                                               title: "PDF \(i + 1)", root: root)
                _ = try await package.close()
            }
        }

        func paper(_ template: Paper.Template, _ spacing: Double, _ bg: String, _ line: String) -> Paper {
            var p = Paper.template(template, spacing: spacing, margin: template == .lined ? 72 : nil, rgba: RGBA(hex: bg)!)
            p.lineRGBA = RGBA(hex: line)!
            return p
        }

        struct Made { let url: URL; let id: String }

        enum Content {
            case blank, words(lines: Int, color: UIColor), biologyNotes, biologyObjects, math, sketch
        }

        func notebook(_ title: String, in path: String, paper: Paper, size: Size = .letter, cover: Cover?,
                      pages: [Content], bookmarks: [Int] = [], outline: Bool = false) async throws -> Made {
            let package = try await NotebookPackage.create(in: folder(path), title: title, root: root,
                                                           defaults: NotebookDefaults(pageSize: size, paper: paper),
                                                           cover: cover, createdBy: LibraryStore.createdBy,
                                                           attachPresenter: false)
            // The cover page (page 1 of a notebook with a cover) stays as it is; content goes after it.
            var ids = await package.manifest.pages.filter { !$0.paper.isCover }.map(\.id)
            while ids.count < pages.count { ids.append(try await package.addPage(after: ids.last)) }
            try await fill(package, ids: ids, contents: pages, size: size)
            for i in bookmarks where ids.indices.contains(i) { try await package.setBookmark(true, for: ids[i]) }
            if outline, ids.count >= 3 {
                try await package.setOutline([
                    OutlineEntry(title: "Cells", pageId: ids[0]),
                    OutlineEntry(title: "Organelles", pageId: ids[1], children: [
                        OutlineEntry(title: "Mitochondria", pageId: ids[1]),
                    ]),
                    OutlineEntry(title: "Genetics", pageId: ids[2]),
                ])
            }
            try await thumbnails(package, ids: [ids[0]] + bookmarks.compactMap { ids.indices.contains($0) ? ids[$0] : nil })
            let made = Made(url: await package.url, id: await package.manifest.id)
            _ = try await package.close()
            return made
        }

        func pdfNotebook(_ title: String) async throws -> Made {
            let package = try await NotebookPackage.create(fromPDF: Self.samplePDF(), in: root.documents, title: title,
                                                           root: root, createdBy: LibraryStore.createdBy)
            let pages = await package.manifest.pages
            if let first = pages.first {
                var s: [EngineStroke] = []
                let yellow = UIColor(red: 1, green: 0.9, blue: 0.2, alpha: 1)
                s.append(Ink.line(from: CGPoint(x: 72, y: 168), to: CGPoint(x: 400, y: 168), tool: .highlighter, color: yellow, width: 14))
                s.append(Ink.line(from: CGPoint(x: 72, y: 222), to: CGPoint(x: 330, y: 222), tool: .highlighter, color: yellow, width: 14))
                s.append(contentsOf: Ink.words(origin: CGPoint(x: 420, y: 330), width: 130, lines: 2,
                                               lineHeight: 22, color: .systemRed, seed: 7))
                s.append(Ink.ellipse(CGRect(x: 66, y: 300, width: 250, height: 60), color: .systemRed))
                let d = Ink.drawing(s)
                try await package.stage(page: first.id, data: PageInk.encode(d).data,
                                        contentVersion: PageInk.contentVersion, editGeneration: 1)
                try await thumbnail(package, page: first, drawing: d, objects: nil)
            }
            let made = Made(url: await package.url, id: await package.manifest.id)
            _ = try await package.close()
            return made
        }

        func fill(_ package: NotebookPackage, ids: [PageID], contents: [Content], size: Size) async throws {
            for (i, content) in contents.enumerated() {
                let id = ids[i]
                var d: [EngineStroke] = []
                var objects: PageObjects?
                switch content {
                case .blank:
                    continue
                case .words(let lines, let color):
                    d = Ink.words(origin: CGPoint(x: 80, y: 110), width: size.w - 150, lines: lines,
                                          lineHeight: 40, color: color, seed: UInt64(i + 3) * 31 + UInt64(lines))
                case .biologyNotes:
                    d = Ink.words(origin: CGPoint(x: 80, y: 96), width: 260, lines: 1, lineHeight: 40,
                                          color: .black, seed: 1, scale: 1.7)
                    d.append(Ink.line(from: CGPoint(x: 78, y: 112), to: CGPoint(x: 360, y: 114),
                                              color: .black, width: 2.5))
                    d += Ink.words(origin: CGPoint(x: 80, y: 180), width: 440, lines: 5, lineHeight: 40,
                                           color: .black, seed: 2)
                    d.append(Ink.line(from: CGPoint(x: 76, y: 216), to: CGPoint(x: 420, y: 216),
                                              tool: .highlighter, color: UIColor(red: 1, green: 0.92, blue: 0.3, alpha: 1), width: 16))
                    d += Ink.words(origin: CGPoint(x: 100, y: 420), width: 300, lines: 3, lineHeight: 40,
                                           color: .systemBlue, seed: 9)
                    d.append(Ink.ellipse(CGRect(x: 420, y: 470, width: 120, height: 120), color: .systemRed))
                    d.append(Ink.line(from: CGPoint(x: 340, y: 520), to: CGPoint(x: 415, y: 525),
                                              color: .systemRed, width: 2.5))
                case .biologyObjects:
                    d = Ink.words(origin: CGPoint(x: 80, y: 96), width: 220, lines: 1, lineHeight: 40,
                                          color: .black, seed: 4, scale: 1.6)
                    d += Ink.words(origin: CGPoint(x: 80, y: 520), width: 440, lines: 4, lineHeight: 40,
                                           color: .black, seed: 5)
                    var o = PageObjects.empty(pageId: id)
                    let text = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 80, y: 140, w: 300, h: 70)),
                                          text: "Mitochondria: the powerhouse of the cell. Makes ATP.",
                                          style: TextStyle(size: 17))
                    try PageObjectEditing.insert(.text(text), into: &o, placement: .aboveInk)
                    let png = Self.cellImage()
                    let asset = try await package.importAsset(png, ext: "png")
                    let image = ImageObject(header: ObjectHeader(z: "a0", frame: Rect(x: 330, y: 230, w: 220, h: 220)),
                                            asset: asset, pixelSize: Size(w: 600, h: 600))
                    try PageObjectEditing.insert(.image(image), into: &o)
                    objects = o
                case .math:
                    d = Ink.words(origin: CGPoint(x: 80, y: 100), width: 200, lines: 1, lineHeight: 40,
                                          color: .black, seed: 11, scale: 1.6)
                    d += Ink.words(origin: CGPoint(x: 90, y: 180), width: 300, lines: 4, lineHeight: 48,
                                           color: .black, seed: 12)
                    // Axes and a parabola.
                    d.append(Ink.line(from: CGPoint(x: 120, y: 620), to: CGPoint(x: 480, y: 620), color: .black, width: 2))
                    d.append(Ink.line(from: CGPoint(x: 300, y: 420), to: CGPoint(x: 300, y: 700), color: .black, width: 2))
                    d.append(Ink.curve(color: .systemBlue) { t in
                        let x = -1 + 2 * t
                        return CGPoint(x: 300 + x * 150, y: 640 - (1 - x * x) * 190)
                    })
                case .sketch:
                    for k in 0..<6 {
                        let r = CGFloat(40 + k * 22)
                        d.append(Ink.ellipse(CGRect(x: 420 - r, y: 300 - r * 0.7, width: r * 2, height: r * 1.4),
                                                     color: [UIColor.systemPurple, .systemTeal, .systemOrange][k % 3]))
                    }
                }
                let ink = Ink.drawing(d)
                if !d.isEmpty || objects != nil {
                    try await package.stagePage(id, ink: (PageInk.encode(ink).data, PageInk.contentVersion),
                                                objects: objects, editGeneration: 1)
                }
                drawings[id.rawValue] = (ink, objects)
            }
        }

        func thumbnails(_ package: NotebookPackage, ids: [PageID]) async throws {
            let pages = await package.manifest.pages
            for id in Set(ids) {
                guard let page = pages.first(where: { $0.id == id }) else { continue }
                let content = drawings[id.rawValue]
                try await thumbnail(package, page: page, drawing: content?.0, objects: content?.1)
            }
        }

        /// The page's thumbnail.
        func thumbnail(_ package: NotebookPackage, page: Page, drawing: NibDrawing?, objects: PageObjects?) async throws {
            let url = await package.url
            guard let image = await PageThumbnailRenderer.render(paper: page.paper, size: page.size, drawing: drawing,
                                                                 objects: objects, pixelWidth: 400, assetRoot: url),
                  let png = image.pngData() else { return }
            try await package.writeThumbnail(png, for: page.id)
        }

        /// A three-page article: title, paragraphs, a figure box.
        static func samplePDF() -> Data {
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            return UIGraphicsPDFRenderer(bounds: bounds).pdfData { c in
                let body = "Cells are the basic unit of life. Every organism is made of one or more cells, and every cell comes from an existing cell. The membrane separates the inside of the cell from its surroundings and controls what passes through. Inside, organelles divide the work: the nucleus keeps the genetic material, ribosomes build proteins, and mitochondria release energy from food. "
                for n in 1...3 {
                    c.beginPage()
                    let title = n == 1 ? "On the Structure of Cells" : "Section \(n)"
                    (title as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [
                        .font: UIFont.systemFont(ofSize: 26, weight: .bold), .foregroundColor: UIColor.black])
                    ("A sample paper for Nib, page \(n) of 3" as NSString).draw(at: CGPoint(x: 72, y: 112), withAttributes: [
                        .font: UIFont.italicSystemFont(ofSize: 13), .foregroundColor: UIColor.darkGray])
                    let style = NSMutableParagraphStyle()
                    style.lineSpacing = 5
                    (String(repeating: body, count: 2) as NSString).draw(
                        in: CGRect(x: 72, y: 150, width: 468, height: 260),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black,
                                         .paragraphStyle: style])
                    let figure = CGRect(x: 72, y: 430, width: 468, height: 200)
                    UIColor(white: 0.93, alpha: 1).setFill()
                    UIBezierPath(rect: figure).fill()
                    UIColor.systemTeal.setFill()
                    UIBezierPath(ovalIn: figure.insetBy(dx: 150, dy: 30)).fill()
                    ("Figure \(n). A cell." as NSString).draw(at: CGPoint(x: 72, y: 640), withAttributes: [
                        .font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.darkGray])
                    (String(body.prefix(220)) as NSString).draw(
                        in: CGRect(x: 72, y: 670, width: 468, height: 80),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black])
                }
            }
        }

        /// A 600 x 600 cell diagram for the image object.
        static func cellImage() -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600), format: format).pngData { c in
                UIColor(red: 0.93, green: 0.97, blue: 0.95, alpha: 1).setFill()
                c.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
                UIColor(red: 0.55, green: 0.8, blue: 0.6, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 40, y: 70, width: 520, height: 460)).fill()
                UIColor(red: 0.45, green: 0.35, blue: 0.7, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 230, y: 220, width: 150, height: 140)).fill()
                UIColor(red: 0.95, green: 0.55, blue: 0.3, alpha: 1).setFill()
                for r in [CGRect(x: 110, y: 180, width: 90, height: 45), CGRect(x: 400, y: 380, width: 95, height: 48),
                          CGRect(x: 140, y: 390, width: 80, height: 40)] {
                    UIBezierPath(roundedRect: r, cornerRadius: 22).fill()
                }
            }
        }
    }

    // MARK: Ink

    /// Deterministic handwriting-like strokes (prolate cycloid loops), so the pages look written on.
    enum Ink {
        struct LCG {
            var state: UInt64
            mutating func next() -> Double {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Double(state >> 11) / Double(1 << 53)
            }
        }

        /// When every seeded stroke was made.
        static let date = Date(timeIntervalSince1970: 1_790_000_000)

        /// A page's strokes as Nib's model (`.nibink` through `PageInk.encode`).
        static func drawing(_ strokes: [EngineStroke]) -> NibDrawing { NibDrawing(strokes: strokes, createdAt: date) }

        /// A Nib Ink stroke along `points`: `tool` (the ball pen unless the highlighter or the pencil), `width` wide, in
        /// `color` (light appearance).
        static func stroke(_ points: [CGPoint], tool: EngineTool = .ballPen, color: UIColor, width: CGFloat) -> EngineStroke {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
            let radius = max(0.3, Double(width) / 2)
            let pts = points.enumerated().map { i, p in
                StrokePoint(x: Double(p.x), y: Double(p.y), t: Double(i) * 0.008, r: radius, force: 1)
            }
            return EngineStroke(tool: tool, color: InkColor(r: Double(r), g: Double(g), b: Double(b), a: Double(a)),
                                width: 2 * radius / BallPen.widthFactor, points: pts)
        }

        static func line(from a: CGPoint, to b: CGPoint, tool: EngineTool = .ballPen, color: UIColor,
                         width: CGFloat) -> EngineStroke {
            let n = 24
            return stroke((0..<n).map { i in
                let t = CGFloat(i) / CGFloat(n - 1)
                return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }, tool: tool, color: color, width: width)
        }

        static func ellipse(_ r: CGRect, color: UIColor) -> EngineStroke {
            let n = 80
            return stroke((0...n).map { i in
                let a = CGFloat(i) / CGFloat(n) * 2 * .pi * 1.03 - .pi / 2
                return CGPoint(x: r.midX + cos(a) * r.width / 2, y: r.midY + sin(a) * r.height / 2)
            }, color: color, width: 2.5)
        }

        static func curve(color: UIColor, _ f: (CGFloat) -> CGPoint) -> EngineStroke {
            let n = 60
            return stroke((0...n).map { f(CGFloat($0) / CGFloat(n)) }, color: color, width: 2.5)
        }

        /// Lines of "words": each word one stroke of loops of varying height.
        static func words(origin: CGPoint, width: CGFloat, lines: Int, lineHeight: CGFloat, color: UIColor,
                          seed: UInt64, scale: CGFloat = 1) -> [EngineStroke] {
            var rng = LCG(state: seed &* 2654435761 &+ 17)
            var strokes: [EngineStroke] = []
            for line in 0..<lines {
                var x = origin.x
                let baseline = origin.y + CGFloat(line) * lineHeight
                let lineEnd = origin.x + width * CGFloat(0.65 + rng.next() * 0.35)
                while x < lineEnd - 30 * scale {
                    let letters = 2 + Int(rng.next() * 6)
                    var pts: [CGPoint] = []
                    let step: CGFloat = 9 * scale
                    for l in 0..<letters {
                        let h = (rng.next() < 0.25 ? 20 : 10) * scale * CGFloat(0.85 + rng.next() * 0.3)
                        for k in 0..<12 {
                            let th = (CGFloat(l) + CGFloat(k) / 12) * 2 * .pi
                            let px = x + step * th / (2 * .pi) - 4 * scale * sin(th)
                            let py = baseline - h * (1 - cos(th)) / 2
                            pts.append(CGPoint(x: px, y: py))
                        }
                    }
                    pts.append(CGPoint(x: x + step * CGFloat(letters) + 2, y: baseline))
                    strokes.append(stroke(pts, color: color, width: 2.4 * min(scale, 1.3)))
                    x += step * CGFloat(letters) + 14 * scale
                }
            }
            return strokes
        }
    }
}
#endif
