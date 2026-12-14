import UIKit
import NibFormat
import NibStore
import NibInk
import NibTextExchange

/// Library Export for whiteboards and text documents (the document menu's Export row): a whiteboard
/// becomes one PDF with a page per board, a text document its PDF, without opening an editor. The
/// library has already unlocked a locked document before this runs.
@MainActor
enum DocumentKindExport {
    /// One board rendered offscreen: its content with a 48 pt margin, at most 4096 px on the long side.
    static func image(_ content: BoardContent, assetRoot: URL, pattern: Bool = true) -> UIImage {
        let view = BoardCanvasView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        view.setExtent(content.meta.extent)
        view.background = content.meta.background
        view.assetRoot = assetRoot
        view.setBoardDrawing(BoardInkStore.read(content))
        view.setItems(content.objects)
        return image(of: view, pattern: pattern)
    }

    static func image(of view: BoardCanvasView, pattern: Bool) -> UIImage {
        var r = view.contentBounds
        if r.isNull { r = CGRect(x: -512, y: -384, width: 1024, height: 768) }
        r = r.insetBy(dx: -48, dy: -48)
        let scale = min(1, 4096 / max(r.width, r.height))
        return view.render(r, scale: scale, pattern: pattern)
    }

    /// Every board of the whiteboard at `url`, one PDF page each (page size follows the board).
    static func whiteboardPDF(_ url: URL) async throws -> Data {
        let pkg = try await WhiteboardPackage.open(url)
        var pages: [UIImage] = []
        for board in await pkg.boardList {
            pages.append(image(try await pkg.loadBoard(board.id), assetRoot: url))
        }
        guard let first = pages.first?.size else { return Data() }
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: first)).pdfData { ctx in
            for img in pages {
                ctx.beginPage(withBounds: CGRect(origin: .zero, size: img.size), pageInfo: [:])
                img.draw(at: .zero)
            }
        }
    }

    /// A text document as a Word file, without opening an editor: comments and suggestions kept, as the editor's
    /// Export as Word does (dragging a text document from the Mac library to Finder, `LibraryFinder`).
    static func textDocx(_ url: URL) async throws -> Data {
        let pkg = try await TextDocumentPackage.open(url)
        let doc = await pkg.document
        return DocxExport.docx(from: doc) { block in
            guard let asset = block.asset, ZipArchive.safePath(asset) != nil,
                  let bytes = try? PackageFiles.read(url.appending(path: asset)) else { return nil }
            let ext = (asset as NSString).pathExtension.lowercased()
            return DocxExport.Image(data: bytes, fileExtension: ext.isEmpty ? "png" : ext, pixelSize: block.pixelSize)
        }
    }

    static func textPDF(_ url: URL) async throws -> Data {
        let pkg = try await TextDocumentPackage.open(url)
        // Pending suggested edits are left out, as the editor's own Export as PDF does.
        let doc = await pkg.document.withoutSuggestions
        return TextPDF.pdf(doc, assetRoot: url, title: doc.title.isEmpty ? nil : doc.title)
    }

    /// Writes the PDF and shows the share sheet (a save panel on the Mac); in UI tests the file
    /// goes to `-NibExportDirectory` instead.
    static func present(url: URL, title: String, kind: DocumentKind, report: @escaping (String) -> Void) {
        if kind == .markdown {
            // A Markdown note is already a file anyone can read: it is sent as it is.
            if EditorTestHooks.exportDirectory == nil { share(url) }
            return
        }
        Task {
            do {
                let data = kind == .whiteboard ? try await whiteboardPDF(url) : try await textPDF(url)
                let folder = EditorTestHooks.exportDirectory
                    ?? FileManager.default.temporaryDirectory.appending(path: "Export-\(UUID().uuidString)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appending(path: "\(NameRules.sanitize(title)).pdf")
                try data.write(to: file, options: .atomic)
                if EditorTestHooks.exportDirectory == nil { share(file) }
            } catch {
                report("Betternotes could not export \u{201C}\(title)\u{201D}: \(error.localizedDescription)")
            }
        }
    }

    static func share(_ file: URL) {
        guard let top = LibraryExport.topController() else { return }
        #if targetEnvironment(macCatalyst)
        top.present(UIDocumentPickerViewController(forExporting: [file], asCopy: true), animated: true)
        #else
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController, let view = top.view {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        top.present(sheet, animated: true)
        #endif
    }
}
