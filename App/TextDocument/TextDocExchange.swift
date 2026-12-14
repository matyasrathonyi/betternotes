import NibFormat
import NibStore
import NibTextExchange
import UIKit

/// Export as Markdown and as Word (.docx) from the Share menu, next to Export as PDF (NibTextExchange does the work),
/// and the Mac's File > Export As (PDF, PDF with Suggestions, Word, Markdown) straight to a folder through the save
/// panel (`SavePanel`).
///
/// Markdown: a document without images is one `.md` file. With images, a folder holding the `.md` and the image files
/// beside it (the Markdown points to them by name), so Save to Files keeps them together.
extension TextDocumentViewController {
    var exchangeMenuActions: [UIAction] {
        [
            UIAction(title: "Export as Markdown", image: NibIcon.image("doc.plaintext")) { [weak self] _ in self?.exportMarkdown() },
            UIAction(title: "Export as Word", image: NibIcon.image("doc.text")) { [weak self] _ in self?.exportWord() },
        ]
    }

    var exportTitle: String {
        let doc = currentDocument()
        let title = doc.title.isEmpty ? (host?.tabs.tab(tabID)?.title ?? "Text Doc") : doc.title
        let clean = NameRules.sanitize(title)
        return clean.isEmpty ? "Text Doc" : clean
    }

    /// A new temporary folder for one export (UI tests: `-NibExportDirectory`).
    private func exportFolder() -> URL {
        let folder = EditorTestHooks.exportDirectory
            ?? FileManager.default.temporaryDirectory.appending(path: "textdoc-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    enum ExportFormat { case pdf, pdfWithSuggestions, word, markdown }

    /// File > Export As on the Mac: the file written whole, then the save panel; its temporary folder goes when the
    /// panel closes. UI tests (`-NibExportDirectory`): the file stays there and no panel shows.
    func saveExport(_ format: ExportFormat) {
        let made: URL? = switch format {
        case .pdf: pdfFile(withSuggestions: false)
        case .pdfWithSuggestions: pdfFile(withSuggestions: true)
        case .word: wordFile()
        case .markdown: markdownFile()
        }
        guard let made, EditorTestHooks.exportDirectory == nil else { return }
        // The `textdoc-<uuid>` folder that holds the file (or the Markdown folder).
        var scratch = made.deletingLastPathComponent()
        if !scratch.lastPathComponent.hasPrefix("textdoc-") { scratch = scratch.deletingLastPathComponent() }
        SavePanel.present(made, removing: scratch.lastPathComponent.hasPrefix("textdoc-") ? scratch : nil, from: self)
    }

    private func assetData(_ block: TextBlock) -> Data? {
        guard let asset = block.asset, ZipArchive.safePath(asset) != nil else { return nil }
        return try? PackageFiles.read(url.appending(path: asset))
    }

    /// File > Export on the Mac: the PDF, the first of the Share button's formats (Word and Markdown stay there).
    @objc override func exportFromMenu() { exportPDFFromMenu() }
    /// File > Print on the Mac: as Share > Print.
    @objc override func printFromMenu() { printDocument() }

    func exportMarkdown() {
        guard let file = markdownFile(), EditorTestHooks.exportDirectory == nil else { return }
        presentShare(file)
    }

    func exportWord() {
        guard let file = wordFile(), EditorTestHooks.exportDirectory == nil else { return }
        presentShare(file)
    }

    /// The `.md` file, or a folder holding it and its images; nil after showing why it failed.
    func markdownFile() -> URL? {
        // Markdown has no comments or suggestions: the text without pending suggestions.
        let doc = exportDocument()
        let title = exportTitle
        let images = doc.blocks.filter { $0.type == .image && $0.asset != nil }
        let base = exportFolder()
        var share: URL
        var names: [String: String] = [:]
        if images.isEmpty {
            share = base.appending(path: "\(title).md")
        } else {
            let folder = base.appending(path: title, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (i, block) in images.enumerated() {
                guard let asset = block.asset, let data = assetData(block) else { continue }
                let ext = (asset as NSString).pathExtension.isEmpty ? "png" : (asset as NSString).pathExtension
                let name = "image-\(i + 1).\(ext)"
                if (try? data.write(to: folder.appending(path: name))) != nil { names[asset] = name }
            }
            share = folder
        }
        let markdown = MarkdownExport.markdown(from: doc) { block in block.asset.flatMap { names[$0] } }
        let file = images.isEmpty ? share : share.appending(path: "\(title).md")
        do { try Data(markdown.utf8).write(to: file, options: .atomic) } catch {
            showError("The Markdown file could not be written.")
            return nil
        }
        return share
    }

    /// The `.docx` file; nil after showing why it failed.
    func wordFile() -> URL? {
        // Word keeps comments and suggestions (comment ranges, tracked changes: NibTextExchange DocxReview.swift).
        let doc = currentDocument()
        let data = DocxExport.docx(from: doc) { [self] block in
            guard let bytes = assetData(block), let asset = block.asset else { return nil }
            let ext = (asset as NSString).pathExtension.lowercased()
            return DocxExport.Image(data: bytes, fileExtension: ext.isEmpty ? "png" : ext, pixelSize: block.pixelSize)
        }
        let file = exportFolder().appending(path: "\(exportTitle).docx")
        do { try data.write(to: file, options: .atomic) } catch {
            showError("The Word file could not be written.")
            return nil
        }
        return file
    }

    // MARK: Save as Markdown Note

    /// The tab menu's Save as Markdown Note: a new `.md` note beside the document (its images in a new
    /// `<title> images` folder next to it), opened in a tab. The document itself is not changed. A locked document
    /// does not offer it: the note would be plain text beside it.
    var saveAsMarkdownMenuItems: [UIMenuElement] {
        let save = UIAction(title: "Save as Markdown Note", image: NibIcon.image("doc.plaintext"),
                            attributes: isClosing || savingAsMarkdown || PackageFiles.isLocked(url) ? .disabled : []) { [weak self] _ in
            self?.saveAsMarkdownNote()
        }
        save.accessibilityIdentifier = "tabMenu.saveAsMarkdownNote"
        return [save]
    }

    /// One Save as Markdown Note at a time per document.
    private static var savingAsMarkdownURLs: Set<URL> = []
    private var savingAsMarkdown: Bool { Self.savingAsMarkdownURLs.contains(url) }

    func saveAsMarkdownNote() {
        guard let tabs = host as? EditorTabsController, !savingAsMarkdown, !PackageFiles.isLocked(url) else { return }
        let store = tabs.store, seam = tabs.seam
        // Markdown has no comments or suggestions: the text without pending suggestions, as Export as Markdown.
        let doc = exportDocument()
        let title = exportTitle
        let folder = store.libraryFolder(of: url)
        var images: [(name: String, data: Data)] = []
        var names: [String: String] = [:]
        let missed = MissedPictures()
        var missing: Set<String> = []
        func collect(_ blocks: [TextBlock]) {
            for block in blocks {
                if block.type == .image, let asset = block.asset, names[asset] == nil {
                    guard let data = assetData(block) else { missing.insert(asset); continue }
                    let ext = (asset as NSString).pathExtension.isEmpty ? "png" : (asset as NSString).pathExtension
                    let name = "image-\(images.count + 1).\(ext)"
                    names[asset] = name
                    images.append((name, data))
                }
                for column in block.columns ?? [] { collect(column) }
            }
        }
        collect(doc.blocks)
        missed.count = missing.count
        let source = url
        Self.savingAsMarkdownURLs.insert(source)
        Task { [weak self] in
            defer { Self.savingAsMarkdownURLs.remove(source) }
            do {
                let made = try await store.createConvertedMarkdownNote(title: title, images: images, in: folder) { imagesFolder in
                    MarkdownExport.markdown(from: doc) { block in
                        block.asset.flatMap { names[$0] }.map { name in imagesFolder.map { "\($0)/\(name)" } ?? name }
                    }
                }
                store.open(url: made, in: seam)
                missed.tell(on: tabs)
            } catch {
                self?.showError("The document could not be saved as a Markdown note.")
            }
        }
    }

    private func presentShare(_ file: URL) {
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = shareButton
        presentOnTop(share)
    }
}
