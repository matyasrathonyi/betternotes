import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import NibInkFile
import UniformTypeIdentifiers
import NibInkFile

extension EditorViewController {
    // MARK: Share and export

    /// The Share button's menu (a system pull-down menu on tap, long press and secondary
    /// click). Built fresh on every open, so the DEBUG round trip item appears after the first Nib Ink
    /// export. `Send a Copy` (This Page, Whole Notebook, Print), then `Present on a Display`.
    func shareMenuItems() -> [UIMenuElement] {
        guard !isClosing, session != nil else { return [] }
        let items = shareSendItems()
        let send: [UIMenuElement] = items.prefix(2).map(\.action) + [
            UIMenu.nib("share.print", "Print", image: NibIcon.image("printer"), children: sharePrintItems().map(\.action)),
        ] + items.dropFirst(2).map(\.action)
        return [UIMenu(title: "Send a Copy", options: .displayInline, children: send), presentationMenu()]
    }

    /// One entry of Share: the menu above and, in a bar too narrow for Share, the More panel's Share page.
    struct ShareItem {
        var id: String
        var title: String
        var symbol: String?
        var run: () -> Void
        var action: UIAction { UIAction.nib(id, title, image: symbol.flatMap { NibIcon.image($0) }) { run() } }
    }

    /// `Send a Copy`: This Page, Whole Notebook, and the DEBUG round trip after the first Nib Ink export.
    func shareSendItems() -> [ShareItem] {
        let current = min(stack.currentIndex, max(pages.count - 1, 0))
        var items = [
            ShareItem(id: "share.thisPage", title: "This Page", symbol: "arrow.up.doc") { [weak self] in
                self?.showExportSheet(.page(current), from: nil)
            },
            ShareItem(id: "share.wholeNotebook", title: "Whole Notebook", symbol: "notebook") { [weak self] in
                self?.showExportSheet(.all, from: nil)
            },
        ]
        #if DEBUG
        if EditorTestHooks.isEnabled, lastNibInkExport != nil {
            items.append(ShareItem(id: "share.importNibInk", title: "Import Last Nib Ink Export (Debug)", symbol: nil) {
                [weak self] in self?.importLastNibInk()
            })
        }
        #endif
        return items
    }

    /// `Print`: This Page, Whole Notebook.
    func sharePrintItems() -> [ShareItem] {
        let current = min(stack.currentIndex, max(pages.count - 1, 0))
        return [
            ShareItem(id: "share.print.page", title: "This Page", symbol: nil) { [weak self] in self?.printPages(.page(current)) },
            ShareItem(id: "share.print.all", title: "Whole Notebook", symbol: nil) { [weak self] in self?.printPages(.all) },
        ]
    }

    /// The Mac's File > Export (Shift-Command-E) while the notebook is open (`LibraryView` sends it up the
    /// responder chain): Send a Copy of the whole notebook, as Share > Whole Notebook.
    @objc func nibExportDocument(_ sender: Any?) {
        guard !isClosing, session != nil else { return }
        showExportSheet(.all, from: nil)
    }

    /// The Study Set's Share panel keeps the editor's old panel width.
    static let sharePanelSize = CGSize(width: 320, height: 420)

    /// The Export sheet for `range`. Export runs off the main thread with page progress; closing the
    /// sheet while it runs cancels it. Done: the system share sheet (a save panel on the Mac).
    /// `formats` is three cards for a page from the sidebar (PDF, Image, own format);
    /// Send This Page and Send Whole Notebook keep Nib Ink in the fourth slot.
    func showExportSheet(_ range: NotebookExport.Range, from source: UIView?, title: String? = nil,
                         formats: [NotebookExport.Options.Format] = NotebookExport.Options.Format.allCases) {
        guard let session else { return }
        var name = NameRules.sanitize(session.title)
        if case .page(let i) = range { name += " - Page \(i + 1)" }
        let standard = if case .page = range { "Send This Page" } else { "Send Whole Notebook" }
        let title = title ?? standard
        let sheet = ExportSheetController(title: title, options: NotebookExport.Options(), defaultFilename: name,
                                          style: chromeStyle, formats: formats)
        let handwritingCache = search.handwritingCacheDirectory
        sheet.onExport = { [weak self, weak sheet] options in
            guard let self, let sheet else { return }
            let cancel = NotebookExport.CancelFlag()
            sheet.onCancel = { cancel.cancel() }
            Task {
                let started = CACurrentMediaTime()
                do {
                    let urls = try await NotebookExport.run(
                        session: session, range: range, options: options, directory: EditorTestHooks.exportDirectory,
                        handwritingCache: handwritingCache, cancel: cancel, progress: { [weak sheet] done, total in sheet?.setProgress(done: done, total: total) })
                    let ms = (CACurrentMediaTime() - started) * 1000
                    PagePerfLog.event("export", String(format: "%.0f ms, %d pages, %@", ms,
                                                   range.count(of: session.pages.count), "\(options.format)"),
                                  ms: ms, as: "export.\(options.format)")
                    if options.format == .nibInk, let url = urls.first { self.lastNibInkExport = url }
                    sheet.dismiss(animated: true) { [weak self] in
                        if EditorTestHooks.exportDirectory == nil { self?.share(urls) }
                    }
                } catch is CancellationError {
                    sheet.finish()
                } catch {
                    sheet.finish()
                    self.showError("Betternotes could not export this notebook: \(error.localizedDescription)")
                }
            }
        }
        presentOnTop(sheet)
    }

    /// The Mac's File > Print (Command-P) while the notebook is open (`LibraryView` sends it up the responder chain):
    /// the whole notebook, as Share > Print > Whole Notebook.
    @objc func nibPrintDocument(_ sender: Any?) {
        guard !isClosing, session != nil else { return }
        printPages(.all)
    }

    /// Print > This Page / Whole Notebook: a flattened PDF of the pages in the system print sheet.
    func printPages(_ range: NotebookExport.Range) {
        guard let session else { return }
        spinner.startAnimating()
        Task {
            defer { spinner.stopAnimating() }
            do {
                let url = try await NotebookExport.makePDF(session: session, range: range)
                PrintSheet.present(url, jobName: session.title, from: topBar.anchor(for: topBar.shareButton))
            } catch {
                showError("Betternotes could not print this notebook: \(error.localizedDescription)")
            }
        }
    }

    enum ExportFormat { case pdf, nibInk }

    func export(_ range: NotebookExport.Range, as format: ExportFormat = .pdf) {
        guard let session else { return }
        topBar.shareButton.isEnabled = false
        spinner.startAnimating()
        Task {
            defer {
                spinner.stopAnimating()
                topBar.shareButton.isEnabled = true
            }
            do {
                let directory = EditorTestHooks.exportDirectory
                let url = switch format {
                case .pdf: try await NotebookExport.makePDF(session: session, range: range, directory: directory)
                case .nibInk: try await NotebookExport.makeNibInk(session: session, range: range, directory: directory)
                }
                if format == .nibInk { lastNibInkExport = url }
                if directory == nil { share([url]) }
            } catch {
                showError("Betternotes could not export this notebook: \(error.localizedDescription)")
            }
        }
    }

    #if DEBUG
    /// Round trip check: reads the last nib.ink export back from disk (for a folder, the current page's
    /// file), rebuilds the page's model from it (`NibDrawing.fromNibInk`) and puts it on the current page as one undo
    /// step. The debug status shows `inkrt=<strokes before>><strokes after>,diff=<differing pixels>`.
    func importLastNibInk() {
        guard let session, let url = lastNibInkExport else { return }
        let index = min(stack.currentIndex, max(pages.count - 1, 0))
        guard pages.indices.contains(index) else { return }
        var file = url
        if url.hasDirectoryPath {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
            let files = names.filter { $0.hasSuffix(".json") }.sorted()
            guard files.indices.contains(index) else {
                return showError("No page \(index + 1) in the last Nib Ink export.")
            }
            file = url.appending(path: files[index])
        }
        do {
            let document = try NibInkDocument(jsonData: Data(contentsOf: file))
            let imported = NibDrawing.fromNibInk(document).drawing
            let before = pages[index].ink ?? NibDrawing()
            let diff = EditorTestHooks.differingPixels(before, imported)
            lastInkRoundTrip = "\(before.count)>\(imported.count),diff=\(diff)"
            session.commit(pages[index].id, to: imported, actionName: "Import Ink")
            refresh()
        } catch {
            showError("Betternotes could not import \(file.lastPathComponent): \(error.localizedDescription)")
        }
    }
    #endif

    private func share(_ urls: [URL]) {
        #if targetEnvironment(macCatalyst)
        // A save panel on the Mac.
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        presentOnTop(picker)
        #else
        let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = topBar.anchor(for: topBar.shareButton)
        sheet.popoverPresentationController?.sourceRect = topBar.anchor(for: topBar.shareButton).bounds
        presentOnTop(sheet)
        #endif
    }
}
