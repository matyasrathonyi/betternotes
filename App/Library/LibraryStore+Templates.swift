import Foundation
import NibFormat
import NibMarkdown
import NibStore
import NibTextExchange

/// Templates for typed notes (`NoteTemplates`): New from Template makes a Markdown Note
/// or a Document from a built-in template or from a file in the library's `Templates` folder; Save as Template copies
/// a Markdown Note or a Document into that folder. Templates are ordinary library files, so they sync, and the
/// folder of `.md` files works as Obsidian's Templates folder. Nothing new is stored.
extension LibraryStore {
    /// The library's `Templates` folder (it may not exist yet).
    var templatesFolder: URL { folderURL(NoteTemplates.folderName) }

    /// The user's templates: Markdown files, and unlocked packages that hold a Document (a notebook or a board saved
    /// there by hand is not offered). A package iCloud has not downloaded yet is asked for and offered once it is.
    func userTemplates() -> [NoteTemplates.UserTemplate] {
        NoteTemplates.userTemplates(in: templatesFolder).filter { t in
            if t.isMarkdown { return true }
            guard FileManager.default.fileExists(atPath: t.url.path) else {
                try? FileManager.default.startDownloadingUbiquitousItem(at: t.url)
                return false
            }
            return !PackageFiles.isLocked(t.url) && DocumentKind.of(package: t.url) == .textDocument
        }
    }

    /// A built-in template as a new Markdown Note (`asDocument` false) or Document in `folder`, opened in a new tab.
    func create(from template: NoteTemplates.BuiltIn, asDocument: Bool, in folder: String, seam: EditorSeam) async {
        let now = Date()
        let title = NoteTemplates.fill(template.title, title: template.name, now: now)
        await create(title: title, asDocument: asDocument, in: folder, seam: seam) { NoteTemplates.fill(template.markdown, title: $0, now: now) }
    }

    /// A user template as a new note in `folder`: a Markdown template becomes a Markdown Note or a Document (its
    /// placeholders filled); a Document template is copied as a new Document (new id), named after the template.
    func create(from template: NoteTemplates.UserTemplate, asDocument: Bool, in folder: String, seam: EditorSeam) async {
        do {
            if template.isMarkdown {
                let data = try await io.read(template.url, timeout: .seconds(60)) { u in try Data(contentsOf: u) }
                guard let file = MarkdownFileText(data: data) else {
                    errorMessage = "\u{201C}\(template.name)\u{201D} is not a text file, so it cannot be used as a template."
                    return
                }
                let now = Date()
                await create(title: template.name, asDocument: asDocument, in: folder, seam: seam) {
                    NoteTemplates.fill(file.text, title: $0, now: now)
                }
                return
            }
            _ = await gathered()
            let target = folderURL(folder)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let title = NameRules.uniqueName(base: template.name, ext: nil, existing: Set(children(of: folder).map(\.title)))
            let fileName = NameRules.uniqueName(base: NameRules.sanitize(title), ext: NibFormat.packageExtension,
                                                existing: NameRules.existingNames(in: target))
            let url = try await NotebookCopy.duplicate(template.url, to: target.appending(path: fileName, directoryHint: .isDirectory),
                                                       title: title, root: root, io: io)
            await reload(animated: true)
            open(url: url, in: seam, isNew: true)
        } catch {
            report(error)
        }
    }

    /// `markdown`: the text for the note's final name (`{{title}}`; a Markdown note gets ` 2` on a clash,
    /// since the placeholder is the file's name).
    private func create(title: String, asDocument: Bool, in folder: String, seam: EditorSeam,
                        markdown: (String) -> String) async {
        do {
            let gather = await gathered()
            if asDocument {
                let document = MarkdownImport.document(from: markdown(title), fallbackTitle: title)
                let pkg = try await TextDocumentPackage.create(in: folderURL(folder), title: title, document: document, root: root,
                                                               gather: gather, knownNames: knownNames(in: folder),
                                                               createdBy: Self.createdBy)
                let url = await pkg.url
                let manifest = await pkg.manifest
                await made(url, id: manifest.id, title: manifest.title)
                open(url: url, in: seam, isNew: true)
            } else {
                let target = folderURL(folder)
                let base = NameRules.sanitize(title).isEmpty ? "Untitled" : NameRules.sanitize(title)
                let name = NameRules.uniqueName(base: base, ext: NibFormat.markdownExtension, existing: NameRules.existingNames(in: target))
                let stem = (name as NSString).deletingPathExtension
                let url = try await MarkdownNotes.create(in: target, title: stem, text: markdown(stem), io: io)
                await made(url, id: NotebookSummary.markdownID(url), title: LibraryEntry.displayName(of: url.lastPathComponent))
                open(url: url, in: seam, isNew: true)
            }
        } catch {
            report(error)
        }
    }

    /// Save as Template: a copy of the Markdown Note or Document in the `Templates` folder, under its own name
    /// (` 2` on a clash); the original is not changed. Returns the copy's name.
    @discardableResult
    func saveAsTemplate(_ item: LibraryItem) async -> String? {
        do {
            // The library's cloud listing first, so an existing `Templates` folder and its names are known; the
            // folder is made the way New Folder makes one (coordinated).
            _ = await gathered()
            var folder = templatesFolder
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) {
                folder = try await scanner.createFolder(named: NoteTemplates.folderName, in: folderURL(""))
            } else if !isDir.boolValue {
                errorMessage = "A file named \u{201C}\(NoteTemplates.folderName)\u{201D} is in the way: rename it to save templates."
                return nil
            }
            let made: URL
            if item.entry.isMarkdown {
                let data = try await io.read(item.url, timeout: .seconds(60)) { u in try Data(contentsOf: u) }
                made = try await MarkdownNotes.create(in: folder, title: item.title, data: data, io: io)
            } else {
                guard DocumentKind.of(package: item.url) == .textDocument, !PackageFiles.isLocked(item.url) else { return nil }
                let title = NameRules.uniqueName(base: item.title, ext: nil,
                                                 existing: Set(NoteTemplates.userTemplates(in: folder).map(\.name)))
                let fileName = NameRules.uniqueName(base: NameRules.sanitize(title), ext: NibFormat.packageExtension,
                                                    existing: NameRules.existingNames(in: folder))
                made = try await NotebookCopy.duplicate(item.url, to: folder.appending(path: fileName, directoryHint: .isDirectory),
                                                        title: title, root: root, io: io)
            }
            await reload(animated: true)
            return made.deletingPathExtension().lastPathComponent
        } catch {
            report(error)
            return nil
        }
    }
}
