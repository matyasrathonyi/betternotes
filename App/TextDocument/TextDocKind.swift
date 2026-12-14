import UIKit
import NibFormat
import NibStore
import NibTextExchange

/// The document's kind, chosen in its own tab menu: Document (Word-style, Markdown typed stays as typed), Hybrid (the
/// same rich document, Markdown typing formats as you type) or Markdown (a `.md` note, LibraryStore+KindSwitch.swift).
/// Document and Hybrid are `markdownTyping` in the document (`TextDocument.markdownTyping`; a document without it
/// follows Settings > Editor > Markdown Typing); switching between them changes no text and is not an undo step.
extension TextDocumentViewController {
    enum RichKind { case document, hybrid }

    /// Markdown typing in this document now: its own mode, else the Settings switch.
    var markdownTypingActive: Bool { markdownTypingMode ?? Self.markdownTypingOn }

    var richKind: RichKind { markdownTypingActive ? .hybrid : .document }

    /// Document or Hybrid: stored in the document and saved; typing follows at once.
    func setRichKind(_ kind: RichKind) {
        guard canEdit, !isClosing else { return }
        let value = kind == .hybrid
        // The kind already shown changes nothing: a document following the Settings switch keeps following it.
        guard markdownTypingActive != value else { return }
        markdownTypingMode = value
        applyMarkdownTypingSetting()
        markEdited()
    }

    /// A restored version's kind (TextDocVersions.swift): the restore's own undo puts the old one back.
    func applyRestoredKind(_ mode: Bool?) {
        guard mode != markdownTypingMode else { return }
        markdownTypingMode = mode
        applyMarkdownTypingSetting()
    }

    var kindMenuItems: [UIMenuElement] {
        let enabled = canEdit && !isClosing
        func item(_ title: String, _ subtitle: String, _ kind: RichKind, _ id: String) -> UIAction {
            let action = UIAction(title: title, subtitle: subtitle, attributes: enabled ? [] : .disabled,
                                  state: richKind == kind ? .on : .off) { [weak self] _ in self?.setRichKind(kind) }
            action.accessibilityIdentifier = id
            return action
        }
        let store = (host as? EditorTabsController)?.store
        let inLibrary = store?.canSwitchKind(url) ?? false
        let markdownOK = enabled && inLibrary && editingMode == .editing && !PackageFiles.isLocked(url)
        let markdown = UIAction(title: "Markdown", subtitle: inLibrary ? "A .md note, formatting as Markdown"
                                    : "Only for documents in the library",
                                attributes: markdownOK ? [] : .disabled, state: .off) { [weak self] _ in
            self?.confirmSwitchToMarkdown()
        }
        markdown.accessibilityIdentifier = "tabMenu.kind.markdown"
        return [UIMenu(title: "Kind", options: [.displayInline, .singleSelection], children: [
            item("Document", "Word-style formatting", .document, "tabMenu.kind.document"),
            item("Hybrid", "Markdown formats as you type", .hybrid, "tabMenu.kind.hybrid"),
            markdown,
        ])]
    }

    // MARK: To Markdown

    /// Asks first when something will not carry over, naming it; then switches.
    func confirmSwitchToMarkdown() {
        let losses = currentDocument().markdownLosses
        guard !losses.isEmpty else { return switchToMarkdownNote() }
        let list = losses.map { "\u{2022} \($0)" }.joined(separator: "\n")
        let alert = UIAlertController(
            title: "Switch to Markdown?",
            message: "Markdown does not support:\n\n\(list)\n\nThe document is kept. Switch back before you edit the note to get all of it back.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let ok = UIAlertAction(title: "Switch to Markdown", style: .default) { [weak self] _ in self?.switchToMarkdownNote() }
        alert.addAction(ok)
        alert.preferredAction = ok
        alert.view.accessibilityIdentifier = "kindSwitch.confirm"
        presentOnTop(alert)
    }

    /// Saves and closes, then the tab's document becomes a note: the note's original bytes when this document was made
    /// from one and is unedited, else Markdown export of the document as it reads (no pending suggestions).
    func switchToMarkdownNote() {
        guard let tabs = host as? EditorTabsController, canEdit, !isClosing else { return }
        textView.unmarkText()
        let title = exportTitle
        let opened = url, package = package
        tabs.editorSwitchKind(self) { store in
            // Where the package is now (a rename from the tab menu moved it since the editor opened).
            let source = await package?.url ?? opened
            // Its own files still in iCloud (`.name.icloud`): read wrong, they would switch the wrong text.
            var waiting = false
            for path in [TextDocument.path, NibFormat.manifestFileName, MarkdownSource.path, MarkdownSource.infoPath] {
                let file = source.appending(path: path)
                let placeholder = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).icloud")
                if !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: placeholder.path) {
                    waiting = true
                    try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                }
            }
            if waiting { throw StoreError.notDownloaded("document") }
            // The document as its editor saved it on the way out.
            let saved = try? NibJSON.decode(TextDocument.self, from: PackageFiles.read(source.appending(path: TextDocument.path)))
            let notebookID = (try? NibJSON.decode(Manifest.self, from: PackageFiles.read(source.appending(path: NibFormat.manifestFileName))))?.id
            guard let notebookID else { throw StoreError.manifestUnreadable(source.lastPathComponent) }
            if let saved, let original = MarkdownSource.originalNote(in: source, document: saved) {
                // Unedited since it was a note: the same bytes under the same name (links to it keep working).
                let name = original.fileName.map { ($0 as NSString).deletingPathExtension } ?? title
                return try await store.switchToMarkdown(package: source, notebookID: notebookID, title: name, images: []) { _ in
                    original.bytes
                }
            }
            // The document as saved on the way out (with any merge that save made; without pending suggestions). Not
            // readable: nothing is switched (the editor's text could hold changes that were discarded).
            guard let saved else { throw StoreError.manifestUnreadable(TextDocument.path) }
            let text = saved.withoutSuggestions
            // Pictures it shows not downloaded yet would be missing from the note: nothing is switched until they are.
            if Self.picturesNotDownloaded(of: text, package: source) { throw StoreError.notDownloaded("pictures") }
            let (images, names) = Self.markdownImages(of: text, package: source)
            return try await store.switchToMarkdown(package: source, notebookID: notebookID, title: title, images: images) { folder in
                Data(MarkdownExport.markdown(from: text) { block in
                    block.asset.flatMap { names[$0] }.map { name in folder.map { "\($0)/\(name)" } ?? name }
                }.utf8)
            }
        }
    }

    /// Some picture `doc` shows is an iCloud placeholder in `package` (`.name.icloud`); starts those downloads.
    nonisolated static func picturesNotDownloaded(of doc: TextDocument, package: URL) -> Bool {
        var pending = false
        func scan(_ blocks: [TextBlock]) {
            for block in blocks {
                if block.type == .image, let asset = block.asset, ZipArchive.safePath(asset) != nil {
                    let file = package.appending(path: asset)
                    let placeholder = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).icloud")
                    if !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: placeholder.path) {
                        pending = true
                        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                    }
                }
                for column in block.columns ?? [] { scan(column) }
            }
        }
        scan(doc.blocks)
        return pending
    }

    /// The document's pictures as files for the note's image folder (`image-1.png`, ...), by asset.
    nonisolated static func markdownImages(of doc: TextDocument, package: URL) -> ([(name: String, data: Data)], [String: String]) {
        var images: [(name: String, data: Data)] = []
        var names: [String: String] = [:]
        func collect(_ blocks: [TextBlock]) {
            for block in blocks {
                if block.type == .image, let asset = block.asset, names[asset] == nil, ZipArchive.safePath(asset) != nil,
                   let data = try? PackageFiles.read(package.appending(path: asset)) {
                    let ext = (asset as NSString).pathExtension.isEmpty ? "png" : (asset as NSString).pathExtension
                    let name = "image-\(images.count + 1).\(ext)"
                    names[asset] = name
                    images.append((name, data))
                }
                for column in block.columns ?? [] { collect(column) }
            }
        }
        collect(doc.blocks)
        return (images, names)
    }
}
