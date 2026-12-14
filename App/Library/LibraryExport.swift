import UIKit
import NibStore

/// Library Export: the same Export sheet the editor's Share > Export All opens
/// (`ExportSheetController`), run through
/// `NotebookExport` with a short-lived `NotebookSession` per notebook. The library never shows an
/// editor for this; the session is closed again after its notebook is written.
///
/// A notebook that is open in another window's editor is exported from its saved state (that
/// window autosaves within a few seconds of the last stroke).
@MainActor
enum LibraryExport {
    /// Presents the sheet for `notebooks` over the frontmost window. Done: the system share sheet
    /// (a save panel on the Mac) with every exported file.
    static func present(_ notebooks: [(url: URL, title: String)], root: StorageRoot?,
                        report: @escaping (String) -> Void) {
        guard !notebooks.isEmpty, let top = topController() else { return }
        let single = notebooks.count == 1
        let name = single ? NameRules.sanitize(notebooks[0].title) : ""
        let style = top.view.window?.traitCollection.userInterfaceStyle ?? .dark
        let sheet = ExportSheetController(title: "Send a Copy", options: NotebookExport.Options(),
                                          defaultFilename: single ? name : "\(notebooks.count) Notebooks",
                                          style: style == .light ? .light : .dark)
        sheet.onExport = { [weak sheet] options in
            guard let sheet else { return }
            let cancel = NotebookExport.CancelFlag()
            sheet.onCancel = { cancel.cancel() }
            Task {
                do {
                    var files: [URL] = []
                    for notebook in notebooks {
                        if cancel.isCancelled { throw CancellationError() }
                        var perNotebook = options
                        // A typed filename names a single export; several notebooks keep their titles.
                        if !single { perNotebook.filename = "" }
                        files += try await export(notebook.url, root: root, options: perNotebook, cancel: cancel) {
                            [weak sheet] done, total in sheet?.setProgress(done: done, total: total)
                        }
                    }
                    sheet.dismiss(animated: true) {
                        if EditorTestHooks.exportDirectory == nil { share(files) }
                    }
                } catch is CancellationError {
                    sheet.finish()
                } catch {
                    sheet.finish()
                    report("Betternotes could not export this notebook: \(error.localizedDescription)")
                }
            }
        }
        top.present(sheet, animated: true)
    }

    /// One notebook to files in `directory`, without the sheet (a library item dragged to Finder on the Mac).
    static func exportFiles(_ url: URL, root: StorageRoot?, options: NotebookExport.Options,
                            directory: URL) async throws -> [URL] {
        try await export(url, root: root, options: options, directory: directory, cancel: NotebookExport.CancelFlag()) { _, _ in }
    }

    /// One notebook: open, export every page with the sheet's options, close.
    private static func export(_ url: URL, root: StorageRoot?, options: NotebookExport.Options,
                               directory: URL? = EditorTestHooks.exportDirectory,
                               cancel: NotebookExport.CancelFlag,
                               progress: @escaping NotebookExport.Progress) async throws -> [URL] {
        // Keep editors: kept editors of it go first, and the export's session is the only one open on it (one writer per
        // notebook, `OpenPackages`): beside a shown, kept or orphaned one it refuses (`PackageBusy`, or the pinned one).
        if KeepEditors.isOn {
            let pinned = KeptEditorPool.releaseEverywhere(file: url)
            if !pinned.isEmpty { throw KeptNotebookBusy(unsaved: pinned) }
            if OpenPackages.shared.count(inside: url) > 0 { _ = await ClosingPackages.shared.waitUntilClosed(url) }
            // An orphan (its save keeps failing): named with its way out (open it: Stop Saving).
            if !OpenPackages.shared.orphans(inside: url).isEmpty {
                throw KeptNotebookBusy(orphans: [url.deletingPathExtension().lastPathComponent])
            }
        }
        let session = try await NotebookSession.open(url: url, root: root, exclusive: KeepEditors.isOn)
        // Speed U7 (a): the same handwriting cache as library search and the editor's search and
        // export (`<support>/Handwriting`), so pages already read are not recognised again.
        let support = root?.support ?? URL.applicationSupportDirectory.appending(path: "Nib", directoryHint: .isDirectory)
        do {
            let files = try await NotebookExport.run(session: session, range: .all, options: options,
                                                     directory: directory,
                                                     handwritingCache: support.appending(path: "Handwriting", directoryHint: .isDirectory),
                                                     cancel: cancel, progress: progress)
            _ = await session.close()
            return files
        } catch {
            _ = await session.close()
            throw error
        }
    }

    private static func share(_ urls: [URL]) {
        guard !urls.isEmpty, let top = topController() else { return }
        #if targetEnvironment(macCatalyst)
        top.present(UIDocumentPickerViewController(forExporting: urls, asCopy: true), animated: true)
        #else
        let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let popover = sheet.popoverPresentationController, let view = top.view {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        top.present(sheet, animated: true)
        #endif
    }

    /// The topmost controller of the key window of the active scene (the window the tap came from).
    static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
            ?? scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = (scene?.keyWindow ?? scene?.windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
