import Foundation
import NibFormat

/// A text document switched to a Markdown note in place keeps its whole package here, unchanged, so switching the note
/// back restores the document as it was (FORMAT.md section 11, "Switching kind"). One entry per switch:
/// `<Kept>/<id>/kept.json` and `<Kept>/<id>/<name>.nibnote`.
///
/// `<Kept>` sits beside Recently Deleted (`StorageRoot.kept`): in the iCloud container it syncs like the library, and
/// it is outside `Documents/`, so the library, search, Quick Open, backlinks and export never see it. Nothing expires
/// by time: an entry goes when its note is switched back (`restore`, `discard`) or deleted for good (`forgetNote`).
/// Entries whose note cannot be found stay (`orphanCount` counts them for the debug screen).
public struct KeptRecord: Codable, Sendable, Hashable {
    public static let fileName = "kept.json"
    public static let formatName = "nib.kept"

    public var format: String = KeptRecord.formatName
    /// The kept package's manifest id.
    public var notebookID: String
    /// The package's folder name inside the entry (`<name>.nibnote`).
    public var packageName: String
    /// The note the document became, relative to the library's `Documents` folder, as it was at the switch.
    public var markdownPath: String
    /// SHA-256 of the note's bytes as the switch wrote them: an unedited note matches it.
    public var markdownSHA256: String
    /// The image folder the switch made beside the note (library-relative), and the files it wrote there with their
    /// SHA-256. Restoring removes those files when they are unchanged, then the folder when it is empty.
    public var imagesFolder: String?
    public var images: [String: String]
    public var keptAt: Date
    /// The note's creation date as the switch wrote it: tells that note from another one at the same path later
    /// (moves, renames and saves keep a file's creation date).
    public var noteCreated: Date?

    public init(notebookID: String, packageName: String, markdownPath: String, markdownSHA256: String,
                imagesFolder: String? = nil, images: [String: String] = [:], keptAt: Date = Date(), noteCreated: Date? = nil) {
        self.noteCreated = noteCreated
        self.notebookID = notebookID
        self.packageName = packageName
        self.markdownPath = markdownPath
        self.markdownSHA256 = markdownSHA256
        self.imagesFolder = imagesFolder
        self.images = images
        self.keptAt = keptAt
    }
}

/// One kept document: its entry folder, record and package.
public struct KeptEntry: Sendable, Hashable {
    public let folder: URL
    public let record: KeptRecord
    public var package: URL { folder.appending(path: record.packageName, directoryHint: .isDirectory) }
}

public extension StorageRoot {
    /// Kept documents (`KeptPackages`): beside Recently Deleted, `Kept` in the iCloud container (`<test> Kept` for a
    /// test library), `Application Support/Nib/Kept` in local mode.
    var kept: URL {
        let name = trash.lastPathComponent
        let keptName = name.hasSuffix("Recently Deleted") ? String(name.dropLast("Recently Deleted".count)) + "Kept" : "Kept"
        return trash.deletingLastPathComponent().appending(path: keptName, directoryHint: .isDirectory)
    }
}

public enum KeptPackages {
    public static func sha256(_ data: Data) -> String { sha256Hex(data) }

    /// Every readable entry that still holds its package, newest first. An entry without its package (a switch that
    /// stopped between writing the record and moving the package, or one still downloading) is left alone.
    public static func entries(_ root: StorageRoot) -> [KeptEntry] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.kept.path)) ?? []
        var out: [KeptEntry] = []
        for name in names where !name.hasPrefix(".") {
            let folder = root.kept.appending(path: name, directoryHint: .isDirectory)
            guard let data = try? PackageFiles.read(folder.appending(path: KeptRecord.fileName)),
                  let record = try? NibJSON.decode(KeptRecord.self, from: data),
                  record.format == KeptRecord.formatName,
                  !record.packageName.isEmpty, !record.packageName.contains("/"), record.packageName != "..",
                  fm.fileExists(atPath: folder.appending(path: record.packageName).path) else { continue }
            out.append(KeptEntry(folder: folder, record: record))
        }
        return out.sorted { $0.record.keptAt > $1.record.keptAt }
    }

    /// The note at `path` holding `data` has a kept document whose package is not on this device yet: an entry that
    /// matches this note by path or bytes with files not downloaded. Starts those downloads, and the downloads of
    /// records still iCloud placeholders (which do not block: they could be anyone's, and one that never arrives
    /// must not stop every switch; without it the note converts as it reads and the entry stays). Entries of other
    /// notes never block, and an entry whose package never moved in (a switch stopped between the record and the
    /// move) does not count.
    public static func pendingDownloads(markdown data: Data, path: String, root: StorageRoot) -> Bool {
        let fm = FileManager.default
        var pending = false
        let digest = sha256Hex(data)
        for name in (try? fm.contentsOfDirectory(atPath: root.kept.path)) ?? [] where !name.hasPrefix(".") {
            let folder = root.kept.appending(path: name, directoryHint: .isDirectory)
            let placeholder = folder.appending(path: Placeholder.name(for: KeptRecord.fileName))
            if fm.fileExists(atPath: placeholder.path) {
                try? fm.startDownloadingUbiquitousItem(at: folder.appending(path: KeptRecord.fileName))
            }
        }
        for entry in entries(root) where entry.record.markdownPath == path || entry.record.markdownSHA256 == digest {
            if notDownloaded(entry.package) { pending = true }
        }
        // An entry of this note whose whole package is still an iCloud placeholder (`entries` leaves those out).
        for name in (try? fm.contentsOfDirectory(atPath: root.kept.path)) ?? [] where !name.hasPrefix(".") {
            let folder = root.kept.appending(path: name, directoryHint: .isDirectory)
            guard let data = try? PackageFiles.read(folder.appending(path: KeptRecord.fileName)),
                  let record = try? NibJSON.decode(KeptRecord.self, from: data), record.format == KeptRecord.formatName,
                  record.markdownPath == path || record.markdownSHA256 == digest,
                  !record.packageName.isEmpty, !record.packageName.contains("/"), record.packageName != "..",
                  !fm.fileExists(atPath: folder.appending(path: record.packageName).path),
                  fm.fileExists(atPath: folder.appending(path: Placeholder.name(for: record.packageName)).path) else { continue }
            pending = true
            try? fm.startDownloadingUbiquitousItem(at: folder.appending(path: record.packageName))
        }
        return pending
    }

    /// Some file of `package` is an iCloud placeholder; starts its download.
    public static func notDownloaded(_ package: URL) -> Bool {
        let fm = FileManager.default
        var found = false
        if let e = fm.enumerator(at: package, includingPropertiesForKeys: nil) {
            for case let f as URL in e where f.lastPathComponent.hasPrefix(".") && f.lastPathComponent.hasSuffix(".icloud") {
                found = true
                let real = f.deletingLastPathComponent().appending(path: String(f.lastPathComponent.dropFirst().dropLast(7)))
                try? fm.startDownloadingUbiquitousItem(at: real)
            }
        }
        return found
    }

    /// The library-relative paths of the notes in the library and in Recently Deleted (single notes, and notes inside
    /// deleted folders under the folder's original path), and the digests of those this device can read (an iCloud
    /// placeholder counts by its path only).
    public static func liveNotes(_ root: StorageRoot) -> (paths: Set<String>, digests: Set<String>) {
        var paths = Set<String>(), digests = Set<String>()
        func walk(_ dir: URL, prefix: String) {
            let fm = FileManager.default
            let base = dir.resolvingSymlinksInPath().standardizedFileURL.path
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return }
            for case let url as URL in e {
                var name = url.lastPathComponent
                let isPlaceholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
                if isPlaceholder { name = String(name.dropFirst().dropLast(7)) }
                else if name.hasPrefix(".") { e.skipDescendants(); continue }
                if url.pathExtension == NibFormat.packageExtension { e.skipDescendants(); continue }
                guard NibFormat.isMarkdownName(name) else { continue }
                let full = url.deletingLastPathComponent().appending(path: name).resolvingSymlinksInPath().standardizedFileURL.path
                guard full.hasPrefix(base + "/") else { continue }
                paths.insert(prefix + String(full.dropFirst(base.count + 1)))
                if !isPlaceholder, let d = try? PackageFiles.read(url) { digests.insert(sha256Hex(d)) }
            }
        }
        walk(root.documents, prefix: "")
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.trash.path)) ?? [] where !name.hasPrefix(".") {
            let url = root.trash.appending(path: name, directoryHint: .isDirectory)
            let record = (try? PackageFiles.read(url.appending(path: TrashRecord.fileName))).flatMap { try? NibJSON.decode(TrashRecord.self, from: $0) }
            let item = TrashItem(url: url, record: record)
            switch item.kind {
            case .markdown:
                if let path = record?.originalPath { paths.insert(path) }
                if let file = item.markdownFile, let d = try? PackageFiles.read(file) { digests.insert(sha256Hex(d)) }
            case .folder:
                // A deleted folder: its notes, at their paths under the folder's original one.
                walk(url, prefix: record.map { $0.originalPath + "/" } ?? "")
            case .notebook:
                break
            }
        }
        return (paths, digests)
    }

    /// Seconds a note's creation date may differ from the one recorded and still be the note the switch wrote.
    static let creationTolerance: TimeInterval = 2

    /// The note at `url` is the one this entry's switch wrote (not another note at the same path): its creation date is
    /// the recorded one. A note whose creation date cannot be read is not.
    static func isSwitchedNote(_ url: URL, of entry: KeptEntry) -> Bool {
        isSwitchedNote(created: creationDate(url), of: entry)
    }

    static func isSwitchedNote(created: Date?, of entry: KeptEntry) -> Bool {
        guard let created, let recorded = entry.record.noteCreated else { return false }
        return abs(created.timeIntervalSince(recorded)) <= creationTolerance
    }

    /// The notes inside `folder` (not inside packages or hidden folders), at `prefix` plus their path in it, with
    /// their creation dates.
    static func notes(in folder: URL, prefix: String) -> [(path: String, created: Date?)] {
        var out: [(path: String, created: Date?)] = []
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.path
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return out }
        for case let url as URL in e {
            if url.lastPathComponent.hasPrefix(".") || url.pathExtension == NibFormat.packageExtension {
                e.skipDescendants(); continue
            }
            guard NibFormat.isMarkdownName(url.lastPathComponent) else { continue }
            let full = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard full.hasPrefix(base + "/") else { continue }
            out.append((prefix + full.dropFirst(base.count + 1), creationDate(url)))
        }
        return out
    }

    public static func creationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    /// The kept document for the note at `note` (library-relative `path`) holding `data`.
    /// - The newest entry recorded at this path whose note this is (its creation date is the recorded one): unedited
    ///   when its bytes match, else edited. Another note at the path (made later, or moved there) is not this one.
    /// - Else the newest entry whose recorded bytes are these (an unedited note that moved or was renamed), unless the
    ///   note recorded for that entry is still at its own path with the same bytes: then this note is a copy, and the
    ///   document belongs to the other one.
    public static func find(markdown data: Data, path: String, note: URL? = nil, root: StorageRoot) -> (entry: KeptEntry, unedited: Bool)? {
        let all = entries(root)
        let digest = sha256Hex(data)
        let url = note ?? root.documents.appending(path: path, directoryHint: .notDirectory)
        if let e = all.first(where: { $0.record.markdownPath == path && isSwitchedNote(url, of: $0) }) {
            return (e, e.record.markdownSHA256 == digest)
        }
        for e in all where e.record.markdownSHA256 == digest {
            let own = root.documents.appending(path: e.record.markdownPath, directoryHint: .notDirectory)
            if own.standardizedFileURL.path != url.standardizedFileURL.path, let bytes = try? PackageFiles.read(own),
               sha256Hex(bytes) == digest { continue }
            return (e, true)
        }
        return nil
    }

    /// Keeps `package` (a text document just written out as a note): the record first, then the package moves in,
    /// one coordinated move, so its bytes are unchanged. When the move fails the record goes again and the package
    /// stays where it was. Any step that stops leaves the package either in the library or in its entry.
    @discardableResult
    public static func keep(package: URL, record: KeptRecord, root: StorageRoot, io: PackageIO) async throws -> KeptEntry {
        let folder = root.kept.appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        let data = try NibJSON.encode(record)
        try await io.write(folder) { u in
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            try io.writeFile(data, to: u.appending(path: KeptRecord.fileName))
        }
        let entry = KeptEntry(folder: folder, record: record)
        do {
            try await io.move(from: package, to: entry.package, exactSource: true)
        } catch {
            try? await io.write(folder, options: .forDeleting) { u in try FileManager.default.removeItem(at: u) }
            throw error
        }
        return entry
    }

    public enum RestoreOutcome: Sendable, Equatable {
        /// The package is back and the note is gone.
        case restored(URL)
        /// The package is back, but the note changed while the restore ran: it stays beside the document.
        case restoredNoteKept(URL)
    }

    /// Moves the kept package back into `folder` (a free name there, ` 2` on a clash), then removes the note when its
    /// bytes are still the ones recorded, then the image files the switch wrote (when unchanged), then the entry.
    /// The package moves first: a restore that stops leaves the document and the note both, never neither.
    public static func restore(_ entry: KeptEntry, into folder: URL, markdown note: URL, root: StorageRoot,
                               io: PackageIO) async throws -> RestoreOutcome {
        let stem = (entry.record.packageName as NSString).deletingPathExtension
        let ext = NibFormat.packageExtension
        var target: URL!
        var tried: Set<String> = []
        for _ in 0..<50 {
            let name = NameRules.uniqueName(base: stem, ext: ext, existing: NameRules.existingNames(in: folder).union(tried))
            tried.insert(name)
            target = folder.appending(path: name, directoryHint: .isDirectory)
            do {
                try await io.move(from: entry.package, to: target, exactSource: true)
                break
            } catch StoreError.nameTaken {
                target = nil
                continue
            }
        }
        guard let target else { throw StoreError.nameTaken(stem) }
        // The package is back: nothing after this throws (a failure leaves the note beside the document).
        let recorded = entry.record.markdownSHA256
        let removed = (try? await io.write(note, options: .forDeleting) { u -> Bool in
            guard let bytes = try? PackageFiles.read(u) else { return !FileManager.default.fileExists(atPath: u.path) }
            guard sha256Hex(bytes) == recorded else { return false }
            try FileManager.default.removeItem(at: u)
            return true
        }) ?? false
        // The note stays when it changed meanwhile: so do the pictures it links to. Only pictures in the switched note's
        // own folder go: a copy of the note elsewhere (restored from a backup, or moved) matched by its bytes never
        // removes the pictures the original note at the recorded place still links to.
        if removed, picturesBelong(to: note, record: entry.record, root: root) {
            await removeImages(of: entry.record, root: root, io: io)
        }
        try? await discard(entry, io: io)
        return removed ? .restored(target) : .restoredNoteKept(target)
    }

    /// Removes an entry and its package (switched back by converting an edited note, or its note deleted for good).
    public static func discard(_ entry: KeptEntry, io: PackageIO) async throws {
        try await io.write(entry.folder, options: .forDeleting) { u in
            if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
        }
    }

    /// The note deleted from `path` (library-relative, made at `created`) is gone for good: the kept documents that were
    /// its go to Recently Deleted (`retire`). Its own: recorded at this path with this creation date. Bytes alone never
    /// tell (a copy has them too); an entry nothing matches stays. Only those no note in the library or in Recently
    /// Deleted still holds, by path or by bytes (a duplicate keeps it). Two devices: a rename on one whose record has
    /// not arrived when the other purges the old path sends the document to Recently Deleted, where it stays 30 days.
    public static func forgetNote(path: String?, created: Date?, root: StorageRoot, io: PackageIO) async {
        guard let path, let created else { return }
        let matches = entries(root).filter { $0.record.markdownPath == path && isSwitchedNote(created: created, of: $0) }
        guard !matches.isEmpty else { return }
        let live = liveNotes(root)
        for entry in matches where !live.paths.contains(entry.record.markdownPath) && !live.digests.contains(entry.record.markdownSHA256) {
            try? await retire(entry, root: root, io: io)
        }
    }

    /// The library moved or renamed the note (or a folder holding notes) at `oldPath` to `newPath`: entries recorded
    /// there whose note this is follow it, so an edited note still finds its document by path.
    public static func notesMoved(from oldPath: String, to newPath: String, root: StorageRoot, io: PackageIO) async {
        guard oldPath != newPath else { return }
        for entry in entries(root) {
            let path = entry.record.markdownPath
            guard path == oldPath || path.hasPrefix(oldPath + "/") else { continue }
            let moved = newPath + path.dropFirst(oldPath.count)
            guard isSwitchedNote(root.documents.appending(path: moved, directoryHint: .notDirectory), of: entry) else { continue }
            var record = entry.record
            record.markdownPath = moved
            guard let data = try? NibJSON.encode(record) else { continue }
            try? await io.write(entry.folder) { u in try io.writeFile(data, to: u.appending(path: KeptRecord.fileName)) }
        }
    }

    /// An entry whose document is no longer needed (its note deleted for good, or switched back as an edited note
    /// whose document is now a version): the package goes to Recently Deleted, beside where the note was, so it can be
    /// put back for 30 days; then the entry goes. Never deleted outright.
    public static func retire(_ entry: KeptEntry, root: StorageRoot, io: PackageIO) async throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: entry.package.path) {
            try fm.createDirectory(at: root.trash, withIntermediateDirectories: true)
            let stem = (entry.record.packageName as NSString).deletingPathExtension
            var dest = root.trash.appending(path: "\(stem) \(randomHex8()).\(NibFormat.packageExtension)", directoryHint: .isDirectory)
            while fm.fileExists(atPath: dest.path) {
                dest = root.trash.appending(path: "\(stem) \(randomHex8()).\(NibFormat.packageExtension)", directoryHint: .isDirectory)
            }
            try await io.move(from: entry.package, to: dest, exactSource: true)
            let folder = (entry.record.markdownPath as NSString).deletingLastPathComponent
            let original = folder.isEmpty ? entry.record.packageName : "\(folder)/\(entry.record.packageName)"
            let record = try NibJSON.encode(TrashRecord(originalPath: original, trashedAt: .nibNow(), kind: .notebook))
            try? await io.write(dest) { u in try io.writeFile(record, to: u.appending(path: TrashRecord.fileName)) }
        }
        try await discard(entry, io: io)
    }

    /// Entries whose note is in neither `notes` (library-relative path to bytes digest) by digest nor by path.
    public static func orphanCount(_ root: StorageRoot, notes: [String: String]) -> Int {
        let digests = Set(notes.values)
        return entries(root).filter { !digests.contains($0.record.markdownSHA256) && notes[$0.record.markdownPath] == nil }.count
    }

    /// True when the switch's picture folder sits beside `note` (the note is at the folder the switch wrote it in).
    static func picturesBelong(to note: URL, record: KeptRecord, root: StorageRoot) -> Bool {
        guard let rel = record.imagesFolder, let notePath = relativePath(of: note, in: root.documents) else { return false }
        return (notePath as NSString).deletingLastPathComponent == (rel as NSString).deletingLastPathComponent
    }

    /// The images the switch wrote, removed when their bytes are unchanged; the folder when nothing else is in it.
    static func removeImages(of record: KeptRecord, root: StorageRoot, io: PackageIO) async {
        guard let rel = record.imagesFolder, !record.images.isEmpty, !rel.split(separator: "/").contains("..") else { return }
        let dir = root.documents.appending(path: rel, directoryHint: .isDirectory)
        let images = record.images
        _ = try? await io.write(dir, options: .forDeleting) { u in
            let fm = FileManager.default
            for (name, hash) in images where !name.contains("/") && name != ".." {
                let file = u.appending(path: name)
                if let d = try? Data(contentsOf: file), sha256Hex(d) == hash { try? fm.removeItem(at: file) }
            }
            // Empty: nothing else in it, an iCloud placeholder (`.name.icloud`) of a picture not downloaded included.
            if (try? fm.contentsOfDirectory(atPath: u.path))?.filter({ !$0.hasPrefix(".") || $0.hasSuffix(".icloud") }).isEmpty == true {
                try? fm.removeItem(at: u)
            }
        }
    }
}

/// A text document made from a Markdown note by a switch keeps the note's bytes beside its document
/// (`text/markdown-source.md`, and `text/markdown-source.json` with the document's digest at the switch). Switching it
/// back while the document is unedited writes those bytes again, so the note is byte for byte the one it was.
public enum MarkdownSource {
    public static let path = "\(DocumentKind.textFolder)/markdown-source.md"
    public static let infoPath = "\(DocumentKind.textFolder)/markdown-source.json"

    struct Info: Codable {
        var format = "nib.markdown-source"
        var documentDigest: String
        var markdownSHA256: String
        /// The note's file name, so switching back unedited gives the same name (links to it keep working).
        var fileName: String?
    }

    /// The content digest the comparison uses: blocks, page setup, comments and suggestions, without merge stamps,
    /// write lineage, format versions or the Markdown typing mode (switching Document and Hybrid is not an edit of the
    /// text; the package is stamped with this build's versions when it is created, after the digest is taken).
    public static func digest(_ doc: TextDocument) -> String {
        var d = doc.digestContent
        d.markdownTyping = nil
        return (try? NibJSON.encode(d)).map(sha256Hex) ?? ""
    }

    /// The two files for a new package made from `markdown` as `document`.
    public static func files(markdown: Data, document: TextDocument, fileName: String? = nil) throws -> [String: Data] {
        let info = Info(documentDigest: digest(document), markdownSHA256: sha256Hex(markdown), fileName: fileName)
        return [path: markdown, infoPath: try NibJSON.encode(info)]
    }

    /// The note's original bytes when `document` is still the one made from them; nil when it was edited, or the
    /// package was not made from a note.
    public static func original(in package: URL, document: TextDocument) -> Data? {
        originalNote(in: package, document: document)?.bytes
    }

    /// `original` with the note's file name, when it was recorded.
    public static func originalNote(in package: URL, document: TextDocument) -> (bytes: Data, fileName: String?)? {
        guard let infoData = try? PackageFiles.read(package.appending(path: infoPath)),
              let info = try? NibJSON.decode(Info.self, from: infoData),
              info.documentDigest == digest(document),
              let bytes = try? PackageFiles.read(package.appending(path: path)),
              sha256Hex(bytes) == info.markdownSHA256 else { return nil }
        return (bytes, info.fileName)
    }
}
