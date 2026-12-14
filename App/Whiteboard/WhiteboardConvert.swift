import UIKit
import CryptoKit
import NibInkFile
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibInk

/// New whiteboards and text documents from the library, and Convert to Whiteboard: a
/// new whiteboard with the notebook's pages side by side on a dot grid; the
/// notebook is not changed.
extension LibraryStore {
    /// `+ New > Whiteboard`: an `Untitled Whiteboard` with one board, opened in a new tab.
    func createWhiteboard(in folder: String, seam: EditorSeam) async {
        do {
            let gather = await gathered()
            let pkg = try await WhiteboardPackage.create(in: folderURL(folder), title: "Untitled Whiteboard", root: root,
                                                         gather: gather, knownNames: knownNames(in: folder), createdBy: Self.createdBy)
            let url = await pkg.url
            let manifest = await pkg.manifest
            await made(url, id: manifest.id, title: manifest.title)
            open(url: url, in: seam, isNew: true)
        } catch {
            report(error)
        }
    }

    /// `+ New > Markdown Note`: an empty `Untitled.md` in the folder, opened in a new tab (the title is the file name;
    /// Rename changes it).
    func createMarkdownNote(in folder: String, seam: EditorSeam) async {
        do {
            _ = await gathered()
            let url = try await MarkdownNotes.create(in: folderURL(folder), title: "Untitled", io: io)
            await made(url, id: NotebookSummary.markdownID(url), title: LibraryEntry.displayName(of: url.lastPathComponent))
            open(url: url, in: seam, isNew: true)
        } catch {
            report(error)
        }
    }

    /// `+ New > Document` or `Hybrid Document`: an `Untitled Text Doc`, opened in a new tab.
    /// `markdownTyping`: false a rich-text document, true a Hybrid one, nil the Settings switch decides.
    func createTextDocument(in folder: String, seam: EditorSeam, markdownTyping: Bool? = nil) async {
        do {
            let gather = await gathered()
            // The New Document Font setting, read once: the document keeps it (TextDocFont).
            var document = TextDocument.empty(defaultFont: TextDocFont.family)
            document.markdownTyping = markdownTyping
            let pkg = try await TextDocumentPackage.create(in: folderURL(folder), document: document, root: root, gather: gather,
                                                           knownNames: knownNames(in: folder), createdBy: Self.createdBy)
            let url = await pkg.url
            let manifest = await pkg.manifest
            await made(url, id: manifest.id, title: manifest.title)
            open(url: url, in: seam, isNew: true)
        } catch {
            report(error)
        }
    }
}

@MainActor
enum WhiteboardConvert {
    static let gap: Double = 48

    /// `Convert Notebook to Whiteboard?` / Cancel / `Yes, convert`, then the new
    /// whiteboard opens in a tab.
    static func ask(url: URL, title: String, store: LibraryStore, seam: EditorSeam, from presenter: UIViewController? = nil) {
        // The whiteboard would be a plain copy of a locked notebook's pages: refuse instead.
        if PackageFiles.isLocked(url) {
            let alert = UIAlertController(title: "Remove the Lock First",
                                          message: "\u{201C}\(title)\u{201D} is locked. Remove its lock to convert it to a whiteboard; you can lock the whiteboard afterwards.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, from: presenter)
            return
        }
        let alert = UIAlertController(title: "Convert Notebook to Whiteboard?",
                                      message: "This will create a new Whiteboard with all the pages. Your original file will remain unchanged.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let yes = UIAlertAction(title: "Yes, convert", style: .default) { _ in
            Task {
                do {
                    let made = try await convert(url: url, title: title, store: store)
                    await store.reload()
                    store.open(url: made, in: seam)
                } catch {
                    store.report(error)
                }
            }
        }
        alert.addAction(yes)
        alert.preferredAction = yes
        present(alert, from: presenter)
    }

    private static func present(_ alert: UIAlertController, from presenter: UIViewController?) {
        guard let top = presenter ?? topController() else { return }
        var p = top
        while let next = p.presentedViewController, !next.isBeingDismissed { p = next }
        p.present(alert, animated: true)
    }

    static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        return window?.rootViewController
    }

    /// Builds the whiteboard next to the notebook. Returns its URL.
    static func convert(url: URL, title: String, store: LibraryStore, only: Set<PageID>? = nil) async throws -> URL {
        // Keep editors: never beside a kept, orphaned or opening package of it (`OpenPackages`); beside the shown
        // editor's own, as before (Convert from its tab menu or Select Pages).
        if KeepEditors.isOn {
            let pinned = KeptEditorPool.releaseEverywhere(file: url)
            if !pinned.isEmpty { throw KeptNotebookBusy(unsaved: pinned) }
            if OpenPackages.shared.count(inside: url) > 0 { _ = await ClosingPackages.shared.waitUntilClosed(url) }
            // An orphan (its save keeps failing): named with its way out (open it: Stop Saving).
            if !OpenPackages.shared.orphans(inside: url).isEmpty {
                throw KeptNotebookBusy(orphans: [url.deletingPathExtension().lastPathComponent])
            }
        }
        let notebook = try await NotebookPackage.open(url, root: store.root, attachPresenter: false,
                                                      exclusive: KeepEditors.isOn, allowing: KeptEditorPool.shownHolders)
        defer { Task { _ = try? await notebook.close() } }
        let manifest = await notebook.manifest
        // Select Pages > More > Convert to Whiteboard converts only the chosen pages.
        let pages = manifest.pages.filter { only?.contains($0.id) ?? true }
        let maxW = pages.map(\.size.w).max() ?? 612
        let estimate = Int64(pages.count) * 1_500_000
        try FreeSpace.check(estimate, at: url.deletingLastPathComponent())

        var ink = NibDrawing()
        var items: [PageItem] = []
        var assets: [String: Data] = [:]
        let lowest = try? FractionalIndex.keys(between: nil, and: "a0", count: max(1, pages.count))
        for (i, page) in pages.enumerated() {
            let x = Double(i) * (maxW + gap)
            // The paper (template, PDF or image page) as an image under everything.
            if let png = paperPNG(page, assetRoot: url) {
                let path = "\(NibFormat.assetsFolder)/\(sha(png)).png"
                assets[path] = png
                items.append(.image(ImageObject(header: ObjectHeader(z: lowest?[i] ?? "Zz", frame: Rect(x: x, y: 0, w: page.size.w, h: page.size.h),
                                                                     meta: ["convertedPage": .number(Double(i + 1))]),
                                                asset: path, pixelSize: Size(w: page.size.w * 2, h: page.size.h * 2))))
            }
            if case .ink(let data)? = try? await notebook.loadPage(page.id), let drawing = try? NibDrawing(fileData: data) {
                ink.append(contentsOf: drawing.transformed(using: CGAffineTransform(translationX: x, y: 0)))
            }
            if let objects = try? await notebook.loadObjects(page.id) {
                for item in objects.layers.flatMap(\.items) {
                    if case .ink = item { continue }
                    if case .unknown = item { continue }
                    if case .image(let im) = item, assets[im.asset] == nil,
                       let d = try? PackageFiles.read(url.appending(path: im.asset)) { assets[im.asset] = d }
                    items.append(BoardItems.moved(item, by: CGVector(dx: x, dy: 0)))
                }
            }
        }
        let meta = BoardMeta(title: "Board 1", background: BoardBackground(pattern: .dots, color: .white),
                             viewport: nil)
        let tiles = BoardInkStore.tiles(ink, tileSize: meta.tileSize)
        var objects: [BoardTile: [PageItem]] = [:]
        for item in items {
            guard let f = BoardItems.frame(item) else { continue }
            objects[BoardTile(containing: Double(f.midX), Double(f.midY), tileSize: meta.tileSize), default: []].append(item)
        }
        let seed = BoardSeed(meta: meta, ink: tiles, objects: objects, assets: assets)
        let folderPath = (store.relativePath(of: url) as NSString).deletingLastPathComponent
        let gather = await store.gathered()
        let made = try await WhiteboardPackage.create(in: url.deletingLastPathComponent(), title: "\(title) - Whiteboard",
                                                      seeds: [seed], root: store.root, gather: gather,
                                                      knownNames: store.knownNames(in: folderPath), createdBy: LibraryStore.createdBy)
        return await made.url
    }

    /// The page's paper at 2x as PNG.
    static func paperPNG(_ page: Page, assetRoot: URL) -> Data? {
        let size = CGSize(width: page.size.w, height: page.size.h)
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            PaperRenderer.draw(page.paper, pageSize: page.size, in: ctx.cgContext, rect: CGRect(origin: .zero, size: size),
                               assetRoot: assetRoot)
        }
        return image.pngData()
    }

    /// Content addressing is SHA-256 (FORMAT.md section 1).
    private static func sha(_ data: Data) -> String { SHA.hex(data) }
}

enum SHA {
    static func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

extension EditorViewController {
    /// The tab menu's Convert to Whiteboard: saves the notebook, then asks.
    func convertToWhiteboard() {
        guard let tabs = host as? EditorTabsController, let tab = tabs.seam.tabs.tab(tabID) else { return }
        session?.flushBlocking(timeout: 2)
        WhiteboardConvert.ask(url: tabs.store.url(of: tab), title: tab.title, store: tabs.store, seam: tabs.seam, from: self)
    }
}
