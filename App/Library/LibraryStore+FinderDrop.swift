import Foundation
import NibFormat
import NibStore

/// Files dropped from Finder on the Mac library (`LibraryFinder`; the rules are `FinderDrop` in NibStore):
/// - a folder becomes a library folder of the same name with what it holds (subfolders too, a few levels deep), each
///   image in it its own notebook;
/// - Markdown and plain text files become Markdown notes, the file as it is (`.txt` gets `.md`);
/// - the rest goes through File > Import (PDF, images, Word, Betternotes notebooks and notebooks for the import);
/// - anything else is left out without an alert (a drag of only such files was refused before the drop).
/// The dropped files are only read, never changed.
extension LibraryStore {
    /// How deep a dropped folder's subfolders are followed.
    static let dropFolderDepth = 6
    /// The most files one drop takes in (a dropped home folder does not import everything).
    static let dropFileLimit = 500

    /// Imports `urls` (in the order dropped) into `folder`. Returns what was made at the drop's own level: notebooks,
    /// documents, notes and folders.
    @discardableResult
    func importDropped(_ urls: [URL], in folder: String, animated: Bool = true) async -> [URL] {
        // Access to the dropped files lasts until the last file in them is read (the imports below run after the
        // folders are walked).
        let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (url, started) in zip(urls, scoped) where started { url.stopAccessingSecurityScopedResource() } }
        var plan = DropPlan()
        let target = folderURL(folder).resolvingSymlinksInPath().standardizedFileURL.path
        for url in urls {
            // A folder dropped on itself or on a folder inside it would copy itself without end.
            let source = url.resolvingSymlinksInPath().standardizedFileURL.path
            if target == source || target.hasPrefix(source + "/") {
                errorMessage = "\u{201C}\(url.lastPathComponent)\u{201D} cannot be added to a folder inside it."
                continue
            }
            await place(url, in: folder, depth: 0, plan: &plan)
        }
        // File > Import's own path for the rest, per folder and in drop order, then one listing.
        var imported: [URL] = []
        for batch in plan.importable {
            let made = await importFiles(batch.files, in: batch.folder, reloading: false)
            if batch.topLevel { imported += made }
        }
        if errorMessage != nil {
            // An earlier message (a folder dropped into itself, a file that could not be read) stays.
        } else if plan.hitLimit {
            errorMessage = "Only the first \(Self.dropFileLimit) files were added."
        } else if plan.hitDepth {
            errorMessage = "Folders more than \(Self.dropFolderDepth) levels deep were left out."
        }
        await reload(animated: animated)
        prewarmCovers(imported)
        return plan.made + imported
    }

    private struct DropPlan {
        /// Files for File > Import in drop order: those dropped together in one batch (images there make one
        /// notebook, as Import does), each file found inside a folder on its own (one notebook per image).
        var importable: [(folder: String, files: [URL], topLevel: Bool)] = []
        var made: [URL] = []
        /// Files that import or become notes (folders and left-out files do not count).
        var count = 0
        var hitLimit = false
        var hitDepth = false

        mutating func queue(_ url: URL, in folder: String, topLevel: Bool) {
            if topLevel, let i = importable.firstIndex(where: { $0.topLevel }) {
                importable[i].files.append(url)
            } else {
                importable.append((folder, [url], topLevel))
            }
        }

        /// Room for one more file.
        mutating func take() -> Bool {
            guard count < LibraryStore.dropFileLimit else { hitLimit = true; return false }
            count += 1
            return true
        }
    }

    private func place(_ url: URL, in folder: String, depth: Int, plan: inout DropPlan) async {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let kind = FinderDrop.kind(fileName: url.lastPathComponent, isDirectory: values?.isDirectory == true,
                                   isPackage: values?.isPackage == true)
        switch kind {
        case .importable:
            guard plan.take() else { return }
            plan.queue(url, in: folder, topLevel: depth == 0)
        case .markdownNote:
            guard plan.take() else { return }
            if let note = await importMarkdownNote(url, in: folder), depth == 0 { plan.made.append(note) }
        case .folder:
            guard depth < Self.dropFolderDepth else { plan.hitDepth = true; return }
            // No folder left empty once the file limit is reached.
            guard plan.count < Self.dropFileLimit else { plan.hitLimit = true; return }
            let children = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles])) ?? []
            do {
                _ = await gathered()
                let made = try await scanner.createFolder(named: url.lastPathComponent, in: folderURL(folder))
                if depth == 0 { plan.made.append(made) }
                let inside = relativePath(of: made)
                for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                    await place(child, in: inside, depth: depth + 1, plan: &plan)
                }
            } catch {
                report(error)
            }
        case .unsupported:
            break
        }
    }

    /// A Markdown or plain text file as a Markdown note in `folder`, its bytes as they are. Not UTF-8 text: left out
    /// with a message.
    private func importMarkdownNote(_ url: URL, in folder: String) async -> URL? {
        do {
            let data = try await io.read(url, timeout: .seconds(60)) { u in try Data(contentsOf: u) }
            guard String(data: data, encoding: .utf8) != nil else {
                errorMessage = "\u{201C}\(url.lastPathComponent)\u{201D} is not UTF-8 text, so it was not added as a note."
                return nil
            }
            _ = await gathered()
            let title = url.deletingPathExtension().lastPathComponent
            let note = try await MarkdownNotes.create(in: folderURL(folder), title: title, data: data, io: io)
            await made(note, id: NotebookSummary.markdownID(note), title: LibraryEntry.displayName(of: note.lastPathComponent))
            return note
        } catch {
            report(error)
            return nil
        }
    }
}
