import Foundation
import NibImportWording
import UniformTypeIdentifiers
import NibFormat
import NibStore

/// Import from the New menu (`Import`, `Image`) and from other apps (share sheet, Files "Open in").
///
/// Design: the source is never modified; every file is
/// read coordinated (an iCloud Drive or provider file downloads first) and off the main thread; a
/// failed file leaves nothing half-made and does not stop the other files; PDFs are copied once and
/// render lazily, images are downscaled once with their metadata dropped.
extension LibraryStore {
    /// What the importer offers: PDFs, images, Nib notebooks, notebooks for the notebook import, Word and Markdown files.
    static let importTypes: [UTType] = [.pdf, .image, .nibNotebook, .importNotebookDocument, .wordDocument, .markdownText]

    enum ImportKind {
        case pdf, image, notebook
        /// A notebook document for the notebook import (LibraryImport.swift).
        case notebookDocument
        /// A ZIP: a backup or folder export for the notebook import, told apart from a Nib backup by its contents.
        case archive
        /// Markdown or Word: a text document (LibraryStore+TextImport.swift).
        case text
    }

    static func importKind(of url: URL) -> ImportKind? {
        let ext = url.pathExtension.lowercased()
        if ext == NibFormat.packageExtension { return .notebook }
        if ext == "goodnotes" { return .notebookDocument }
        // Before the type checks: a .docx is a ZIP to the system.
        if ["docx", "md", "markdown", "mdown", "mkd"].contains(ext) { return .text }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .importNotebookDocument) { return .notebookDocument }
        if type.conforms(to: .zip) { return .archive }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        return nil
    }

    /// Imports files picked in Files, in the order picked. Each PDF and each notebook becomes its
    /// own notebook, each Word or Markdown file a text document; images picked together become one notebook with a page per image, named after
    /// the first. Returns the notebooks made.
    @discardableResult
    /// `animated`: the new tiles fade in (`reload(animated:)`); not when an editor opens the import right after.
    /// `reloading` false: the caller reloads (and prewarms the covers) once after several calls (the share inbox).
    func importFiles(_ urls: [URL], in folder: String, animated: Bool = false, reloading: Bool = true) async -> [URL] {
        let start = ContinuousClock.now
        var made: [URL] = []
        var images: [URL] = []
        var notebookDocuments: [URL] = []
        for url in urls {
            switch Self.importKind(of: url) {
            case .pdf:
                if let created = await importPDF(from: url, in: folder, reloading: false) { made.append(created) }
            case .notebook:
                if let created = await importNotebook(from: url, in: folder) { made.append(created) }
            case .image:
                images.append(url)
            case .notebookDocument:
                notebookDocuments.append(url)
            case .text:
                if let created = await importTextFile(from: url, in: folder) { made.append(created) }
            case .archive:
                errorMessage = ImportWording.useImportPage
            case nil:
                errorMessage = "\u{201C}\(url.lastPathComponent)\u{201D} is not a PDF, an image, a Word or Markdown file or a Betternotes notebook."
            }
        }
        if !images.isEmpty, let created = await importImageFiles(images, in: folder) { made.append(created) }
        if !notebookDocuments.isEmpty { made += await importLibrary(notebookDocuments, in: folder) }
        if reloading {
            await reload(animated: animated)
            FieldPerf.mark("listed")
            prewarmCovers(made)
        }
        LibraryPerf.report("import.files", ms: LibraryPerf.milliseconds(since: start),
                           detail: "files=\(urls.count) notebooks=\(made.count)")
        return made
    }

    /// Photos picked with `Image` (or images shared into Nib): one notebook, one page per image.
    @discardableResult
    func importImages(_ items: [(data: Data, name: String)], title: String, in folder: String) async -> URL? {
        let start = ContinuousClock.now
        do {
            let pdf = try await Task.detached(priority: .userInitiated) {
                try ImageImport.pdf(fromImageData: items)
            }.value
            let url = try await createFromPDF(pdf, title: title, in: folder)
            LibraryPerf.report("import.images", ms: LibraryPerf.milliseconds(since: start), detail: "images=\(items.count)")
            return url
        } catch {
            report(error)
            return nil
        }
    }

    /// Scan Documents and Take Photo from the New panel: a PDF made from the scanned sheets or the
    /// photo (`ImageImport`, one page each) becomes a notebook in `folder`.
    @discardableResult
    func importPDFData(_ pdf: Data, title: String, in folder: String) async -> URL? {
        FieldPerf.beginCreate("scan", keepsKind: true)
        do {
            let url = try await createFromPDF(pdf, title: title, in: folder)
            return url
        } catch {
            report(error)
            return nil
        }
    }

    /// A file another app handed to Nib (share sheet, Files "Open in Nib", a tapped notebook). A
    /// notebook or Markdown note already in the library opens; anything else is imported into Documents and opened.
    /// Notebook documents and ZIPs go to the notebook import: one notebook into `folder` (the open
    /// folder) and opened, several or a library ZIP as one batch with a report.
    func openIncoming(_ url: URL, in seam: EditorSeam, folder: String = "") async {
        if isInLibrary(url), !isInInbox(url),
           url.pathExtension.lowercased() == NibFormat.packageExtension || NibFormat.isMarkdown(url) {
            // A Markdown note in the library opens in place (it is its own file); one from outside is imported.
            open(url: url, in: seam)
            return
        }
        if let kind = Self.importKind(of: url), kind == .notebookDocument || kind == .archive {
            LibraryImportCenter.shared.receive(url, folder: folder, store: self, seam: seam)
            return
        }
        let made = await importFiles([url], in: "")
        // Files the system copied into its Inbox for Nib (`SharedFileInbox`) are Nib's own copies: once imported,
        // they go.
        if isInInbox(url) {
            let inbox = url
            await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: inbox) }.value
            await reload()
        }
        if let first = made.first {
            open(url: first, in: seam)
            // iPhone capture: a word that the file arrived, over the item that opened.
            CaptureToast.show(made.count == 1 ? "Added to your library" : "Added \(made.count) items to your library")
        }
    }

    // MARK: Steps

    /// The cover of each new notebook is rendered and stored right after the import, off the main
    /// thread, so the grid never renders a PDF page for it (perf research change 2).
    func prewarmCovers(_ urls: [URL]) {
        for url in urls {
            let path = relativePath(of: url)
            guard let item = items.first(where: { $0.entry.relativePath == path }), let info = item.info,
                  info.cover?.kind != .color else { continue }
            LibraryCoverCache.shared.prewarm(CoverRequest(info: info, package: item.url))
        }
    }

    private func isInLibrary(_ url: URL) -> Bool {
        let base = root.documents.resolvingSymlinksInPath().standardizedFileURL.path
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base + "/")
    }

    private func isInInbox(_ url: URL) -> Bool { Self.isInboxCopy(url, root: root) }

    /// The system's copies of files shared to Nib (`SharedFileInbox`: `tmp/<bundle id>-Inbox` in the app container).
    /// Never the library's own folder, nor the container's `Documents/Inbox`: in a device-only library that is a
    /// folder of the person's, and a file opened in place from it must stay.
    nonisolated static var sharedFileContainer: SharedFileInbox.Container {
        SharedFileInbox.Container(temporary: FileManager.default.temporaryDirectory,
                                  bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.matyasrathonyi.nib")
    }

    /// True for the system's copy of a shared file: Nib's own copy, deleted once imported. Files opened in place
    /// (anywhere else, a library folder named Inbox included) are never deleted.
    nonisolated static func isInboxCopy(_ url: URL, root: StorageRoot) -> Bool {
        SharedFileInbox.isSystemCopy(url, in: sharedFileContainer)
    }

    private func importImageFiles(_ urls: [URL], in folder: String) async -> URL? {
        var items: [(data: Data, name: String)] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try await io.read(url, timeout: .seconds(120)) { u in try Data(contentsOf: u, options: .mappedIfSafe) }
                items.append((data, url.lastPathComponent))
            } catch {
                report(error)
            }
        }
        guard !items.isEmpty else { return nil }
        let title = urls[0].deletingPathExtension().lastPathComponent
        let ready = items
        do {
            let pdf = try await Task.detached(priority: .userInitiated) {
                try ImageImport.pdf(fromImageData: ready)
            }.value
            return try await createFromPDF(pdf, title: title.isEmpty ? "Imported Image" : title, in: folder)
        } catch {
            report(error)
            return nil
        }
    }

    private func createFromPDF(_ pdf: Data, title: String, in folder: String) async throws -> URL {
        let gather = await gathered()
        let package = try await NotebookPackage.create(fromPDF: pdf, in: folderURL(folder), title: title,
                                                       root: root, gather: gather, knownNames: knownNames(in: folder),
                                                       createdBy: Self.createdBy)
        FieldPerf.mark("package")
        FieldPerf.set("pages", Double(await package.manifest.pages.count))
        let url = await package.url
        let manifest = await package.manifest
        try await package.close()
        FieldPerf.mark("firstSave")
        await made(url, id: manifest.id, title: manifest.title, prewarmsCover: true, waitsForEditor: true)
        return url
    }

    /// Copies a `.nibnote` package into `folder` under a free name. Keeps its manifest id unless the
    /// library already has a notebook with that id (then it is a copy with a new id, like Duplicate).
    private func importNotebook(from source: URL, in folder: String) async -> URL? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let target = folderURL(folder)
        let base = NameRules.sanitize(source.deletingPathExtension().lastPathComponent)
        let existing = knownNames(in: folder).union(NameRules.existingNames(in: target))
        let name = NameRules.uniqueName(base: base.isEmpty ? "Imported Notebook" : base,
                                        ext: NibFormat.packageExtension, existing: existing)
        let dest = target.appending(path: name, directoryHint: .isDirectory)
        do {
            _ = await gathered()
            try await NotebookCopy.importPackage(source, to: dest, existingIDs: Set(items.compactMap(\.notebookID)),
                                                 root: root, io: io)
            return dest
        } catch {
            report(error)
            return nil
        }
    }
}

extension UTType {
    /// Nib's notebook package (Config/Info.plist, UTExportedTypeDeclarations).
    static let nibNotebook = UTType(exportedAs: "com.matyasrathonyi.nib.notebook", conformingTo: .package)
}
