import Foundation
import NibFormat
import NibStore
import NibMarkdown

/// Convert to Betternotes Document (a Markdown note's tab menu) and Save as Markdown Note (a text document's tab
/// menu): a new item in the library beside the source, opened in a tab. The source is only read: nothing here
/// changes, moves or deletes it, and no existing file is replaced (names take ` 2`, ` 3` on a clash).
extension LibraryStore {
    /// The library folder holding `url` ("" for the top level). A file outside the library (a note in a vault)
    /// gets the top level: its copy goes into the library, not into the vault.
    func libraryFolder(of url: URL) -> String {
        let base = root.documents.resolvingSymlinksInPath().standardizedFileURL.path
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        guard parent.hasPrefix(base + "/") else { return "" }
        return String(parent.dropFirst(base.count + 1))
    }

    /// A new text document in `folder` holding `document` and the image files of its `assets/` folder.
    /// Cancel stops it until the package is written; after that the package exists and the caller opens it.
    func createConvertedTextDocument(_ document: TextDocument, assets: [String: Data], title: String,
                                     in folder: String) async throws -> URL {
        let gather = await gathered()
        try Task.checkCancellation()
        let pkg = try await TextDocumentPackage.create(in: folderURL(folder), title: title, document: document, assets: assets,
                                                       root: root, gather: gather, knownNames: knownNames(in: folder),
                                                       createdBy: Self.createdBy)
        let url = await pkg.url
        let manifest = await pkg.manifest
        await made(url, id: manifest.id, title: manifest.title, waitsForEditor: true)
        return url
    }

    /// A new Markdown note named `title` in `folder`. With images, they go into a new folder beside it,
    /// `<title> images` (` 2`, ` 3` when that name is taken), and `text` gets that folder's name to point to them.
    /// Names on disk and names the library knows from other devices count as taken; when the iCloud listing has not
    /// arrived yet (timed out), the name also gets a short random suffix, as a new notebook's does, so two devices
    /// never meet. Every write is coordinated. When writing fails, the image files this call wrote and its new folder
    /// are removed again.
    func createConvertedMarkdownNote(title: String, images: [(name: String, data: Data)], in folder: String,
                                     text: (_ imagesFolder: String?) -> String) async throws -> URL {
        try await createConvertedMarkdownNote(title: title, images: images, in: folder) { MarkdownFileText(text: text($0)).data }.note
    }

    /// `createConvertedMarkdownNote` with the note's bytes, returning the image folder it made too.
    func createConvertedMarkdownNote(title: String, images: [(name: String, data: Data)], in folder: String,
                                     bytes: (_ imagesFolder: String?) -> Data) async throws -> (note: URL, images: URL?) {
        let gather = await gathered()
        try Task.checkCancellation()
        let parent = folderURL(folder)
        let taken = knownNames(in: folder).union(NameRules.existingNames(in: parent))
        var clean = NameRules.sanitize(title).isEmpty ? "Untitled" : NameRules.sanitize(title)
        if gather == .timedOut {
            // The suffix always stays: a long title is shortened to make room for it.
            let suffix = " (\(UUID().uuidString.prefix(4).lowercased()))"
            while !clean.isEmpty, NameRules.sanitize(clean + suffix) != clean + suffix { clean.removeLast() }
            clean += suffix
        }
        let noteName = NameRules.uniqueName(base: clean, ext: NibFormat.markdownExtension, existing: taken)
        let base = String(noteName.dropLast(NibFormat.markdownExtension.count + 1))
        let imagesFolder = images.isEmpty ? nil : try await writeImagesFolder(images, in: parent, base: base + " images", taken: taken)
        do {
            let body = bytes(imagesFolder?.lastPathComponent)
            let url = try await MarkdownNotes.create(in: parent, title: base, data: body, io: io)
            await made(url, id: NotebookSummary.markdownID(url), title: LibraryEntry.displayName(of: url.lastPathComponent),
                       waitsForEditor: true)
            return (url, imagesFolder)
        } catch {
            if let imagesFolder {
                let names = images.map(\.name)
                _ = try? await io.write(imagesFolder, options: .forDeleting) { u in Self.removeImages(names, from: u) }
            }
            throw error
        }
    }

    /// A new folder `base` (` 2`, ` 3` when taken on disk or in `taken`) in `parent` holding `images`, made and
    /// filled in one coordinated write. Never an existing folder or file: creating a folder that exists fails, and
    /// the next name is tried. When a write fails, what it wrote is removed.
    private func writeImagesFolder(_ images: [(name: String, data: Data)], in parent: URL, base: String,
                                   taken: Set<String>) async throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var tried = taken
        for _ in 0..<50 {
            let name = NameRules.uniqueName(base: base, ext: nil, existing: tried.union(NameRules.existingNames(in: parent)))
            tried.insert(name)
            let dir = parent.appending(path: name, directoryHint: .isDirectory)
            do {
                try await io.write(dir) { u in
                    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
                    do {
                        for image in images { try image.data.write(to: u.appending(path: image.name), options: .withoutOverwriting) }
                    } catch {
                        // The folder is new, so every one of these names in it is this call's (a partial file too).
                        Self.removeImages(images.map(\.name), from: u)
                        throw (error as? StoreError) ?? StoreError.coordinationFailed(String(describing: error))
                    }
                }
                return dir
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw StoreError.nameTaken(base)
    }

    /// Removes the files `names` from `folder` (this call's new folder), then `folder` itself when nothing else is in it.
    nonisolated static func removeImages(_ names: [String], from folder: URL) {
        let fm = FileManager.default
        for name in names { try? fm.removeItem(at: folder.appending(path: name)) }
        if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
    }
}
