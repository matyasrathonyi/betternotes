import Foundation
import NibFormat
import NibStore
import NibTextExchange

/// Switching a document's kind in place, from its own tab menu (Document, Hybrid, Markdown): the item stays in its
/// folder under its name and its tab, favourite and recent entry follow it on this device.
///
/// To Markdown: the note is written beside the document, then the document's whole package is kept unchanged
/// (`KeptPackages`, outside the library). Back to a document: an unedited note brings the kept package back byte for
/// byte; an edited one converts as it reads now and takes back the kept formatting where its text is unchanged
/// (`KeptFormatting`), and the kept document becomes a named version of the new one ("Before Markdown").
///
/// Every step leaves the document, or the note and its kept package, never neither: the new item is written before
/// the old one goes.
extension LibraryStore {
    struct KindSwitched {
        let url: URL
        let path: String
        let title: String
        let notebookID: String
        /// Something to tell the person (what did not come back, a note kept beside), nil when all went as asked.
        var message: String?
    }

    /// Before a switch moves or removes `url` (the document's package, or the note): every window lets go of it first,
    /// so no other session on it in this app can write after it moved. The switching editor has closed by then (its
    /// exit, `.switchKind`, never keeps it); `EditorSeam.releaseItem` closes what a window still holds of the item.
    func releaseItem(_ url: URL) {
        for seam in liveSeams { seam.releaseItem(url) }
    }

    /// Notes outside the library (a vault folder) are not switched: the document would land outside the library.
    func canSwitchKind(_ url: URL) -> Bool {
        let base = root.documents.resolvingSymlinksInPath().standardizedFileURL.path
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base + "/")
    }

    /// The text document at `package` (saved and closed by its editor) becomes a Markdown note. `bytes` gives the
    /// note's content for the images folder's name (nil without images).
    func switchToMarkdown(package: URL, notebookID: String, title: String, images: [(name: String, data: Data)],
                          bytes: (_ imagesFolder: String?) -> Data) async throws -> KindSwitched {
        guard canSwitchKind(package) else { throw StoreError.outsideLibrary(package.lastPathComponent) }
        releaseItem(package)
        let folder = libraryFolder(of: package)
        let made = try await createConvertedMarkdownNote(title: title, images: images, in: folder, bytes: bytes)
        var hashes: [String: String] = [:]
        if made.images != nil { for image in images { hashes[image.name] = KeptPackages.sha256(image.data) } }
        var digest = ""
        do {
            let written = try await io.read(made.note) { try PackageFiles.read($0) }
            digest = KeptPackages.sha256(written)
            let record = KeptRecord(notebookID: notebookID, packageName: package.lastPathComponent,
                                    markdownPath: relativePath(of: made.note), markdownSHA256: digest,
                                    imagesFolder: made.images.map { relativePath(of: $0) }, images: hashes,
                                    noteCreated: KeptPackages.creationDate(made.note))
            try await KeptPackages.keep(package: package, record: record, root: root, io: io)
        } catch {
            // The document stays where it was; the note made for it goes again while it is unchanged.
            let wrote = digest.isEmpty ? KeptPackages.sha256(bytes(made.images?.lastPathComponent)) : digest
            _ = try? await io.write(made.note, options: .forDeleting) { u in
                if let d = try? PackageFiles.read(u), KeptPackages.sha256(d) == wrote {
                    try FileManager.default.removeItem(at: u)
                }
            }
            if let dir = made.images {
                let names = images.map(\.name)
                _ = try? await io.write(dir, options: .forDeleting) { u in Self.removeImages(names, from: u) }
            }
            await reload()
            throw error
        }
        let newID = NotebookSummary.markdownID(made.note)
        followKindSwitch(from: notebookID, to: newID)
        await reload()
        return KindSwitched(url: made.note, path: relativePath(of: made.note),
                            title: LibraryEntry.displayName(of: made.note.lastPathComponent), notebookID: newID)
    }

    /// The Markdown note at `note` (saved and closed by its editor) becomes a text document; `hybrid` sets its Markdown
    /// typing (nil: the kept document's own, or the Settings switch for a new one). `convert` reads the note as a
    /// document with its pictures (as Convert to Betternotes Document does).
    func switchToDocument(note: URL, hybrid: Bool?,
                          convert: @escaping @MainActor () async throws -> (TextDocument, [String: Data])) async throws -> KindSwitched {
        guard canSwitchKind(note) else { throw StoreError.outsideLibrary(note.lastPathComponent) }
        releaseItem(note)
        let data = try await io.read(note) { try PackageFiles.read($0) }
        let path = relativePath(of: note)
        let oldID = NotebookSummary.markdownID(note)
        let parent = note.deletingLastPathComponent()
        // A kept document still downloading (from another device's switch) might be this note's: wait for it rather
        // than convert without it. Nothing has changed yet.
        if KeptPackages.pendingDownloads(markdown: data, path: path, root: root) { throw StoreError.notDownloaded("Kept") }
        let found = KeptPackages.find(markdown: data, path: path, note: note, root: root)

        if let found, found.unedited {
            let outcome = try await KeptPackages.restore(found.entry, into: parent, markdown: note, root: root, io: io)
            // The document is back: from here nothing throws; what fails is told.
            let url: URL
            var message: String?
            switch outcome {
            case .restored(let u): url = u
            case .restoredNoteKept(let u):
                url = u
                message = "The note changed while switching, so it stays beside the document."
            }
            var manifestID = found.entry.record.notebookID
            var title = LibraryEntry.displayName(of: url.lastPathComponent)
            if let pkg = try? await TextDocumentPackage.open(url, root: root) {
                // Back as the kind it was: the package stays byte for byte. The other rich kind is one saved change.
                let was = await pkg.document.markdownTyping ?? TextDocumentViewController.markdownTypingOn
                if let hybrid, was != hybrid {
                    var doc = await pkg.document
                    doc.markdownTyping = hybrid
                    if (try? await pkg.save(doc)) == nil {
                        message = [message, "The kind could not be changed; pick it again from the tab menu."].compactMap { $0 }.joined(separator: " ")
                    }
                }
                let manifest = await pkg.manifest
                manifestID = manifest.id
                title = manifest.title
            }
            followKindSwitch(from: oldID, to: manifestID)
            await reload()
            return KindSwitched(url: url, path: relativePath(of: url), title: title, notebookID: manifestID, message: message)
        }

        var (doc, assets) = try await convert()
        var message: String?
        var kept: (document: TextDocument, modified: Date?)?
        if let entry = found?.entry {
            // The edited case puts the kept document into the new one's versions before the entry goes. Not
            // downloaded: stop before anything changes. Unreadable (damaged): a plain convert, the entry left alone.
            if KeptPackages.notDownloaded(entry.package) { throw StoreError.notDownloaded(entry.record.packageName) }
            // The date first: a save into the kept package after it (another device) shows as a change below.
            let modified = Self.documentModified(entry.package)
            if let pkg = try? await TextDocumentPackage.open(entry.package, root: nil) {
                let keptDoc = await pkg.document
                let result = KeptFormatting.reapply(kept: keptDoc, onto: doc)
                doc = result.document
                message = result.summary
                kept = (keptDoc, modified)
            } else {
                message = "The earlier document could not be read, so its formatting did not come back; it stays kept aside."
            }
        }
        if let entry = found?.entry, kept != nil {
            // The kept document's pictures, for the blocks that came back and for its version.
            let keptAssets = try await io.read(entry.package) { u -> [String: Data] in
                let dir = u.appending(path: NibFormat.assetsFolder, directoryHint: .isDirectory)
                var out: [String: Data] = [:]
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !name.hasPrefix(".") {
                    if let d = try? Data(contentsOf: dir.appending(path: name)) { out["\(NibFormat.assetsFolder)/\(name)"] = d }
                }
                return out
            }
            assets.merge(keptAssets) { mine, _ in mine }
        }
        if let hybrid { doc.markdownTyping = hybrid }
        assets.merge(try MarkdownSource.files(markdown: data, document: doc, fileName: note.lastPathComponent)) { _, source in source }
        let title = doc.title.isEmpty ? LibraryEntry.displayName(of: note.lastPathComponent) : doc.title
        let made = try await createConvertedTextDocument(doc, assets: assets, title: title, in: libraryFolder(of: note))
        // The new document exists: from here nothing throws; what fails is told and nothing is thrown away.
        var versionKept = false
        if let kept, let pkg = try? await TextDocumentPackage.open(made, root: root) {
            versionKept = (try? await pkg.keepVersion(kept.document, name: "Before Markdown", reason: .named)) != nil
        }
        // The note goes only while it is the one converted; one that changed meanwhile stays beside.
        let removed = (try? await io.write(note, options: .forDeleting) { u -> Bool in
            guard let bytes = try? PackageFiles.read(u), bytes == data else { return false }
            try FileManager.default.removeItem(at: u)
            return true
        }) ?? false
        if !removed {
            message = [message, "The note changed while switching, so it stays beside the document."].compactMap { $0 }.joined(separator: " ")
        } else if let entry = found?.entry, let kept {
            // Its formatting is in the new document and the document itself in its versions. Kept when the version
            // was not written, or when the kept document changed since it was read (another device still saving into
            // it): it stays in the kept folder, counted as an orphan, never lost.
            // Its pictures must be in the new package too, or the version would point at nothing.
            let pictures = Self.assetPaths(kept.document.blocks)
            if versionKept, Self.documentModified(entry.package) == kept.modified,
               pictures.allSatisfy({ FileManager.default.fileExists(atPath: made.appending(path: $0).path) }) {
                // To Recently Deleted, not deleted: it can be put back for 30 days.
                try? await KeptPackages.retire(entry, root: root, io: io)
            } else {
                message = [message, "The earlier document is kept aside; it could not be added to this one's versions."]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
        var manifest: Manifest?
        if let pkg = try? await TextDocumentPackage.open(made, root: root) { manifest = await pkg.manifest }
        let newID = manifest?.id ?? ""
        if !newID.isEmpty { followKindSwitch(from: oldID, to: newID) }
        await reload()
        return KindSwitched(url: made, path: relativePath(of: made), title: manifest?.title ?? title, notebookID: newID, message: message)
    }

    /// The pictures a document's blocks use (package-relative), columns included.
    nonisolated static func assetPaths(_ blocks: [TextBlock]) -> [String] {
        blocks.flatMap { b in (b.asset.map { [$0] } ?? []) + (b.columns ?? []).flatMap { assetPaths($0) } }
    }

    /// When the package's document was last written (the kept document changing under a switch).
    nonisolated static func documentModified(_ package: URL) -> Date? {
        (try? package.appending(path: TextDocument.path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
