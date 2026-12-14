#if DEBUG
import UIKit
import NibFormat
import NibStore
import NibRender
import NibInk
import NibInkFile
import NibStroke

/// DEBUG only: `-NibSeedLibrary store -NibStoreDemo <dir>` (with `-NibStorageRoot`) wipes that library and writes the
/// App Store screenshot library from the demo files in `<dir>`:
/// handwritten pages, a typeset article with notes, a whiteboard brainstorm, a study set and covered notebooks with
/// plain titles. The UI test `StoreShots` passes the repo's folder (the simulator reads the Mac's files).
@MainActor
enum StoreSeed {
    static func write(_ root: StorageRoot) async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibStoreDemo"), i + 1 < args.count else {
            NSLog("[NibSeed] store needs -NibStoreDemo <dir>")
            return
        }
        let fm = FileManager.default
        for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
        try? root.prepareLocalFolders()
        do {
            try await Writer(root: root, demo: URL(fileURLWithPath: args[i + 1])).write()
            NSLog("[NibSeed] seeded store library")
        } catch {
            NSLog("[NibSeed] seeding store failed: \(error)")
        }
    }

    struct Writer {
        let root: StorageRoot
        let demo: URL

        func ink(_ name: String) throws -> Data { try Data(contentsOf: demo.appending(path: "\(name).nibink")) }

        func paper(_ template: Paper.Template, _ spacing: Double, margin: Double? = nil, _ bg: String, _ line: String) -> Paper {
            var p = Paper.template(template, spacing: spacing, margin: margin, rgba: RGBA(hex: bg)!)
            p.lineRGBA = RGBA(hex: line)!
            return p
        }

        /// A notebook whose pages hold the named demo ink files (nil: a blank page). Returns its id.
        @discardableResult
        func notebook(_ title: String, paper: Paper, cover: Cover?, pages: [String?]) async throws -> String {
            let package = try await NotebookPackage.create(in: root.documents, title: title, root: root,
                                                           defaults: NotebookDefaults(pageSize: .letter, paper: paper),
                                                           cover: cover, createdBy: LibraryStore.createdBy,
                                                           attachPresenter: false)
            var ids = await package.manifest.pages.filter { !$0.paper.isCover }.map(\.id)
            while ids.count < pages.count { ids.append(try await package.addPage(after: ids.last)) }
            for (k, name) in pages.enumerated() {
                guard let name else { continue }
                let data = try ink(name)
                _ = try await package.stagePage(ids[k], ink: (data, PageInk.contentVersion), objects: nil, editGeneration: 1)
                if k == 0, let page = await package.manifest.pages.first(where: { $0.id == ids[0] }) {
                    try await thumbnail(package, page: page, drawing: try PageInk.decode(data).model)
                }
            }
            let id = await package.manifest.id
            _ = try await package.close()
            return id
        }

        func thumbnail(_ package: NotebookPackage, page: Page, drawing: NibDrawing?) async throws {
            let url = await package.url
            guard let image = await PageThumbnailRenderer.render(paper: page.paper, size: page.size, drawing: drawing,
                                                                 objects: nil, pixelWidth: 400, assetRoot: url),
                  let png = image.pngData() else { return }
            try await package.writeThumbnail(png, for: page.id)
        }

        /// Written oldest first: with Last Modified sorting the last one leads the grid.
        func write() async throws {
            let lined = paper(.lined, 32, margin: 64, "#FFFFFFFF", "#C9D6E8FF")
            let plain = Paper.template(.lined, spacing: 28, margin: 64)
            let covers: [(String, CoverCatalog.Design, CoverCatalog.Variant)] = [
                ("Recipes", CoverCatalog.spread, CoverCatalog.coral),
                ("Travel Journal", CoverCatalog.transfer, CoverCatalog.jade),
                ("Weekly Planner", CoverCatalog.highway, CoverCatalog.slate),
                ("Book Club", CoverCatalog.bow, CoverCatalog.lemon),
                ("Chemistry Lab", CoverCatalog.jog, CoverCatalog.midnight),
            ]
            for (title, design, variant) in covers {
                try await notebook(title, paper: plain, cover: design.cover(variant), pages: [nil])
            }
            let history = try await notebook("World History", paper: lined, cover: CoverCatalog.bundle.cover(CoverCatalog.ruby),
                                             pages: ["history", nil])
            let spanish = try await notebook("Spanish", paper: lined, cover: CoverCatalog.junction.cover(CoverCatalog.harbor),
                                             pages: ["spanish", nil])
            try markdown("Reading List", StoreText.readingList)
            try markdown("Mitochondria", StoreText.mitochondria)
            try markdown("Photosynthesis", StoreText.photosynthesis)
            let offsite = try await document("Team Offsite", StoreText.offsite)
            let study = try await studySet()
            let board = try await whiteboard()
            let article = try await pdfNotebook("Sleep and Memory")
            try markdown("Lisbon Packing", StoreText.packing)
            let algebra = try await notebook("Algebra", paper: paper(.grid, 20, "#FFFFFFFF", "#DCE3EAFF"), cover: nil,
                                             pages: ["algebra", nil])
            let lisbon = try await document("Lisbon in May", StoreText.lisbon)
            try markdown("Cell Respiration", StoreText.respiration)
            let biology = try await notebook("Biology", paper: lined, cover: nil, pages: ["biology", nil, nil])
            _ = (history, spanish, study, board)

            try FavoritesFile(notebooks: [biology, algebra]).save(to: root.support.appending(path: "favorites.json"))
            var recents = RecentDocuments()
            let now = Date()
            for (k, id) in [spanish, article, algebra, board, biology].enumerated() {
                recents.record(id, at: now.addingTimeInterval(Double(k)))
            }
            try recents.save(to: root.support.appending(path: "recent-documents.json"))

            // Tags on the packages (Markdown notes carry theirs in their frontmatter): a synced favourites file as
            // another device would have written it.
            let at = Int64(now.timeIntervalSince1970 * 1000)
            let tagged: [(String, [String])] = [(biology, ["biology"]), (study, ["biology", "exam"]), (algebra, ["exam"]),
                                                (lisbon, ["travel"]), (offsite, ["work"]), (article, ["reading"])]
            var tags: [String: [String: FavoriteMark]] = [:]
            for (id, names) in tagged {
                tags[FavoriteKey.document(id).raw] = Dictionary(uniqueKeysWithValues: names.map { ($0, FavoriteMark(on: true, at: at)) })
            }
            let log = FavoritesLog(device: "store-seed", tags: tags)
            try FileManager.default.createDirectory(at: root.favorites, withIntermediateDirectories: true)
            try NibJSON.encode(log).write(to: FavoritesFiles.fileURL(folder: root.favorites, device: "store-seed"), options: .atomic)
        }

        /// A Markdown note, as a plain `.md` file in the library (its tags in its frontmatter).
        func markdown(_ title: String, _ text: String) throws {
            let url = root.documents.appending(path: "\(title).md")
            try Data(text.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }

        @discardableResult
        func document(_ title: String, _ blocks: [TextBlock]) async throws -> String {
            let doc = TextDocument(blocks: blocks)
            let package = try await TextDocumentPackage.create(in: root.documents, title: title, document: doc,
                                                               root: root, createdBy: LibraryStore.createdBy)
            // The library card, drawn as the Document editor draws it (TextDocumentViewController.writePreview).
            let size = CGSize(width: 612, height: 792)
            let image = UIGraphicsImageRenderer(size: size).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                TextExport.exportString(doc, assetRoot: nil, light: true)
                    .draw(with: CGRect(x: 48, y: 56, width: size.width - 96, height: size.height - 80),
                          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            }
            let thumb = image.preparingThumbnail(of: CGSize(width: 306, height: 396)) ?? image
            if let png = thumb.pngData() { try await package.writeThumbnail(png) }
            return await package.manifest.id
        }

        func pdfNotebook(_ title: String) async throws -> String {
            let pdf = try Data(contentsOf: demo.appending(path: "article.pdf"))
            let package = try await NotebookPackage.create(fromPDF: pdf, in: root.documents, title: title, root: root,
                                                           createdBy: LibraryStore.createdBy)
            if let first = await package.manifest.pages.first {
                let data = try ink("article-notes")
                _ = try await package.stage(page: first.id, data: data, contentVersion: PageInk.contentVersion, editGeneration: 1)
                try await thumbnail(package, page: first, drawing: try PageInk.decode(data).model)
            }
            let id = await package.manifest.id
            _ = try await package.close()
            return id
        }

        func whiteboard() async throws -> String {
            var meta = BoardMeta(title: "Board 1")
            let drawing = try PageInk.decode(ink("board")).model
            // Opens with the whole brainstorm in view between the toolbar (about 100 pt) and the zoom control on an
            // iPad Pro 11 in landscape (1210 x 834 pt).
            var ib = CGRect.null
            for s in drawing.strokes { for p in s.points { ib = ib.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) } }
            // The board view starts below the bars (about 95 pt), so the centre of what shows is about 355 pt down;
            // the zoom fits the whole brainstorm in the 1210 x 700 pt left below the bars, with a margin.
            let zoom = Double(min(0.8, 1130 / ib.width, 640 / ib.height))
            meta.viewport = BoardViewport(x: (ib.midX - 605 / zoom).rounded(), y: (ib.midY - 380 / zoom).rounded(), zoom: zoom)
            let seed = BoardSeed(meta: meta, ink: BoardInkStore.tiles(drawing, tileSize: meta.tileSize))
            let pkg = try await WhiteboardPackage.create(in: root.documents, title: "Science Fair", seeds: [seed], root: root,
                                                         createdBy: LibraryStore.createdBy)
            // The library card: the board's ink fitted into a 4:3 picture.
            let strokes = drawing.strokes
            var box = CGRect.null
            for s in strokes { for p in s.points { box = box.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) } }
            let frame = box.insetBy(dx: -60, dy: -60)
            let w = max(frame.width, frame.height * 4 / 3), h = w * 3 / 4
            let rect = CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
            if let image = LineWashRender.image(of: strokes, rect: rect, scale: 800 / w, background: InkColor(r: 1, g: 1, b: 1)),
               let png = UIImage(cgImage: image).pngData(), let first = await pkg.boardList.first {
                try await pkg.writeThumbnail(png, board: first.id)
            }
            let id = await pkg.manifest.id
            return id
        }

        func studySet() async throws -> String {
            let pairs: [(String, String)] = [
                ("Mitochondrion", "Makes ATP, the cell's energy"), ("Ribosome", "Builds proteins from mRNA"),
                ("Nucleus", "Holds the cell's DNA"), ("Chloroplast", "Runs photosynthesis in plant cells"),
                ("Cell membrane", "Controls what enters and leaves"), ("Golgi apparatus", "Packs and ships proteins"),
            ]
            // Every front handwritten (store-demo writes card-<term>.nibink), every back typed.
            var files: [String: Data] = [:]
            var cards: [StudyCard] = try pairs.map { pair in
                let data = try ink("card-" + pair.0.lowercased().replacingOccurrences(of: " ", with: "-"))
                let path = CardInk.path(for: data)
                files[path] = data
                return StudyCard(front: CardSide(ink: path), back: CardSide(text: pair.1))
            }
            let data = try ink("card-osmosis")
            let path = CardInk.path(for: data)
            // First: a study session opens on the handwritten card, and the library cover shows it.
            cards.insert(StudyCard(front: CardSide(ink: path), back: CardSide(text: "Water moving across a membrane toward more solute")),
                         at: 0)
            let s = StudyScheduler()
            let now = Date()
            // Known: the second to fourth (not due today).
            for k in [1, 2, 3] {
                cards[k].review = s.review(s.review(nil, .knewIt, at: now.addingTimeInterval(-3 * 86400)), .knewIt,
                                           at: now.addingTimeInterval(-86400))
            }
            let set = StudySet(cards: cards)
            let pkg = try await StudySetPackage.create(in: root.documents, title: "Biology Terms", set: set, files: files.merging([path: data]) { a, _ in a },
                                                       root: root, createdBy: LibraryStore.createdBy)
            // The cover draws the handwritten front from its picture, as the set's editor passes it.
            var pictures: [String: UIImage] = [:]
            if let face = LineWashRender.image(of: try PageInk.decode(data).model.strokes,
                                               rect: CGRect(x: 0, y: 0, width: StudyCard.faceSize.w, height: StudyCard.faceSize.h), scale: 2) {
                pictures[path] = UIImage(cgImage: face, scale: 2, orientation: .up)
            }
            try? await pkg.writeThumbnail(StudySetCover.png(title: "Biology Terms", set: set, pictures: pictures))
            let id = await pkg.manifest.id
            return id
        }
    }
}

/// The typed demo content of the store library: invented, no real people or brands.
enum StoreText {
    static func b(_ type: TextBlockType, _ text: String = "", checked: Bool? = nil, rows: [[String]]? = nil,
                  bold: Int = 0) -> TextBlock {
        TextBlock(type: type, text: text, runs: bold > 0 ? [TextRun(start: 0, length: bold, bold: true)] : [],
                  checked: checked, rows: rows)
    }

    static let lisbon: [TextBlock] = [
        b(.title, "Lisbon in May"),
        b(.subtitle, "Five days, two of us, mostly on foot"),
        b(.heading1, "Plan"),
        b(.table, rows: [["Day", "Daytime", "Evening"],
                         ["Thu", "Arrive, Alfama walk", "Dinner by the river"],
                         ["Fri", "Tile museum, castle", "Fado night"],
                         ["Sat", "Day trip to Sintra", "Back by 8"],
                         ["Sun", "Belem and the monastery", "Sunset viewpoint"],
                         ["Mon", "Market breakfast", "Fly home"]]),
        b(.heading1, "Before we go"),
        b(.check, "Book the Sintra train for Saturday", checked: true),
        b(.check, "Reserve a table for the fado night", checked: true),
        b(.check, "Download offline maps", checked: false),
        b(.check, "Swap some cash for the market", checked: false),
        b(.heading1, "Notes"),
        b(.paragraph, "Hills everywhere: comfortable shoes, and the trams fill up after ten, so start early. Most museums close on Monday."),
        b(.bullet, "Budget about 90 a day each, food included"),
        b(.bullet, "The castle queue is shortest right at opening"),
        b(.bullet, "Ask the hotel about late checkout on Monday"),
    ]

    static let offsite: [TextBlock] = [
        b(.title, "Team Offsite"),
        b(.subtitle, "Thursday, March 12, notes by Priya"),
        b(.heading1, "Decisions"),
        b(.bullet, "Ship the new onboarding in two steps, the first one in April"),
        b(.bullet, "Weekly demo moves to Friday mornings"),
        b(.bullet, "One shared roadmap document instead of three"),
        b(.heading1, "Action items"),
        b(.table, rows: [["What", "Who", "When"],
                         ["Draft the April onboarding plan", "Priya", "Mar 19"],
                         ["Move the demo to Fridays", "Tom", "Mar 13"],
                         ["Merge the roadmaps", "Lena", "Mar 26"]]),
        b(.heading1, "Open questions"),
        b(.paragraph, "Do we need a second design review before April, or is the usual Friday demo enough?"),
    ]

    static let respiration = """
    ---
    tags:
      - biology
      - exam
    course: Biology 101
    ---
    # Cellular respiration

    Cells turn glucose into **ATP**, the energy every cell runs on. Most of it happens in the [[Mitochondria]], in three stages.

    > [!tip] Exam hint
    > Learn how much ATP each stage makes, not every enzyme.

    | Stage | Where | ATP |
    | --- | --- | --- |
    | Glycolysis | Cytoplasm | 2 |
    | Krebs cycle | Mitochondrial matrix | 2 |
    | Electron transport | Inner membrane | about 34 |

    The whole reaction:

    $$C_6H_{12}O_6 + 6O_2 \\rightarrow 6CO_2 + 6H_2O$$

    ## To review
    - [x] Read chapter 7
    - [x] Draw the mitochondrion
    - [ ] Practice questions 1 to 10
    - [ ] Compare with [[Photosynthesis]]

    """

    static let mitochondria = """
    ---
    tags: [biology]
    ---
    # Mitochondria

    The cell's power stations: they run the last two stages of [[Cell Respiration]].

    - Two membranes, the inner one folded into cristae
    - Their own small loop of DNA
    - More of them in muscle cells

    """

    static let photosynthesis = """
    ---
    tags: [biology, exam]
    ---
    # Photosynthesis

    Plants turn light, water and carbon dioxide into glucose and oxygen, in the chloroplasts.

    > [!note]
    > The mirror image of [[Cell Respiration]].

    """

    static let readingList = """
    ---
    tags: [reading]
    ---
    # Reading list

    - [x] The Quiet Orchard
    - [ ] Notes from a Small Harbor
    - [ ] A Field Guide to Clouds

    """

    static let packing = """
    ---
    tags: [travel]
    ---
    # Lisbon packing

    See the plan in Lisbon in May.

    - [x] Passports
    - [x] Walking shoes
    - [ ] Light jacket for the evenings
    - [ ] Charger and adapter
    - [ ] Sunglasses

    """
}
#endif
