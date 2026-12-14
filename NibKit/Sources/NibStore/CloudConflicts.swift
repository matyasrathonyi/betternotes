import Foundation
import NibFormat

/// One losing version iCloud kept for a notebook package or a file inside it. Plain values, so the
/// plan and the file work are host tested without NSFileVersion (conflicts cannot be fabricated
/// on the host or on iOS).
public struct ConflictCandidate: Sendable, Equatable {
    /// Path inside the package (`manifest.json`, `ink/<id>.nibink`, `objects/<id>.json`), or
    /// `""` for the package itself.
    public var item: String
    /// Where the losing bytes can be read (`NSFileVersion.url`). Read it coordinated: it may download.
    public var contentURL: URL
    /// `localizedNameOfSavingComputer`.
    public var savingComputer: String?
    public var modified: Date?

    public init(item: String, contentURL: URL, savingComputer: String? = nil, modified: Date? = nil) {
        self.item = item
        self.contentURL = contentURL
        self.savingComputer = savingComputer
        self.modified = modified
    }
}

/// What to do with each losing version. Nothing is ever dropped silently:
/// every loser that carries notebook content is kept somewhere before any version is resolved.
/// Which rule a path gets is `ConflictPlan.rule(for:)`; the audit of every document kind's files is
/// in `docs/FORMAT.md` section 5 ("Conflicts").
public enum ConflictAction: Sendable, Equatable {
    /// Package-level loser: copied next to the notebook as a new notebook (new manifest id).
    case copyAsNotebook(candidate: Int, fileName: String, title: String)
    /// A file of a kind that cannot merge: the package is copied next to the original as a new document (new
    /// manifest id) whose `path` holds the losing version. No path takes this rule today (`text/document.json`
    /// merges); kept for kinds added later.
    case copyWithFile(candidate: Int, fileName: String, title: String, path: String)
    /// `text/document.json` loser: its blocks are merged into the current document (`TextMerge`, no base).
    case mergeTextDocument(candidate: Int)
    /// `manifest.json` loser: its pages are union-merged into the current manifest.
    case mergeManifest(candidate: Int)
    /// `cards/set.json` loser: its cards are merged into the current set (`ConflictMerge.studySet`).
    case mergeStudySet(candidate: Int)
    /// `audio/recordings.json` loser: its recordings are merged into the current list (`ConflictMerge.audio`).
    case mergeAudioList(candidate: Int)
    /// Per-item file loser (page ink and objects, whiteboard tiles, board metadata, removed items, unknown
    /// files): written beside the current file as `<stem>.conflict-<tag>.<ext>`, the tag being the first 8 hex
    /// digits of the SHA-256 of the loser's plain bytes (so a repeated run finds its own copy). Page ink and
    /// objects come back as a conflict page (`ManifestMerge.recoverOrphans`), whiteboard tiles show on the
    /// board with the current tile (FORMAT section 10); the others are kept on disk and not read. A loser
    /// equal to the current file needs no copy.
    case keepAsConflictFile(candidate: Int)
    /// Regenerable, previous-copy or write-once files (thumbnails, `*.prev.json`, content-addressed
    /// assets and card ink, finished audio): resolved without a copy.
    case discard(candidate: Int)
}

public enum ConflictPlan {
    /// The rule for one path inside a package (`""` is the package itself).
    public enum Rule: Sendable, Equatable {
        case copyPackage, copyWithFile, mergeManifest, mergeStudySet, mergeAudioList, mergeTextDocument, keepBeside, discard
    }

    /// Files rewritten with their previous copy each time the current one is written: the loser's
    /// content is in its own current file, which has its own rule.
    static let previousCopies: Set<String> = [NibFormat.previousManifestFileName, TextDocument.previousPath,
                                              StudySet.previousPath, AudioIndex.previousFileName]

    /// Folders whose files are regenerable or written once under a name that fixes their content: a
    /// losing version holds the same content (or a cache).
    static let writeOnceFolders = [NibFormat.thumbsFolder + "/", NibFormat.assetsFolder + "/",
                                   StudySet.inkFolder + "/", AudioIndex.folder + "/"]

    public static func rule(for item: String) -> Rule {
        if item.isEmpty { return .copyPackage }
        switch item {
        case NibFormat.manifestFileName: return .mergeManifest
        case StudySet.path: return .mergeStudySet
        case AudioIndex.fileName: return .mergeAudioList
        case TextDocument.path: return TextMergeSwitch.isOn ? .mergeTextDocument : .copyWithFile
        default: break
        }
        if previousCopies.contains(item) { return .discard }
        // `audio/recordings.json` and its previous copy are matched above; the rest of `audio/` is finished
        // recordings, each written once under a new id.
        if writeOnceFolders.contains(where: { item.hasPrefix($0) }) { return .discard }
        let removed = NibFormat.removedFolder + "/"
        if item.hasPrefix(removed) {
            // Deleted items keep the live rules, but nothing in `removed/` is merged: kept beside.
            return rule(for: String(item.dropFirst(removed.count))) == .discard ? .discard : .keepBeside
        }
        // Page ink and objects, whiteboard tiles and `board.json`, `lock.json`, and every file this
        // build does not know (a newer Nib's): kept.
        return .keepBeside
    }

    /// `<dir>/<stem>.conflict-<tag>.<ext>` beside `item` (the shape `ManifestMerge` and the board
    /// reader recognise for ink and objects).
    public static func conflictPath(for item: String, tag: String) -> String {
        let ns = item as NSString
        let name = ns.lastPathComponent as NSString
        let ext = name.pathExtension
        let stem = name.deletingPathExtension
        let file = ext.isEmpty ? "\(stem)\(ManifestMerge.conflictMarker)\(tag)"
            : "\(stem)\(ManifestMerge.conflictMarker)\(tag).\(ext)"
        let dir = ns.deletingLastPathComponent
        return dir.isEmpty ? file : "\(dir)/\(file)"
    }

    /// The tag of a conflict file holding `data` (plain bytes): the first 8 hex digits of its SHA-256.
    public static func contentTag(_ data: Data) -> String { String(sha256Hex(data).prefix(8)) }

    /// Pure plan. `existingNames` are the names in the notebook's folder (for the copy's file name).
    public static func plan(_ candidates: [ConflictCandidate], title: String, existingNames: Set<String>,
                            calendar: Calendar = .current) -> [ConflictAction] {
        var names = existingNames
        var actions: [ConflictAction] = []
        func copyName(_ c: ConflictCandidate) -> (String, String) {
            let copyTitle = conflictTitle(title, device: c.savingComputer, date: c.modified, calendar: calendar)
            let fileName = NameRules.uniqueName(base: NameRules.sanitize(copyTitle), ext: NibFormat.packageExtension,
                                                existing: names)
            names.insert(fileName)
            return (fileName, copyTitle)
        }
        for (i, c) in candidates.enumerated() {
            switch rule(for: c.item) {
            case .copyPackage:
                let (fileName, copyTitle) = copyName(c)
                actions.append(.copyAsNotebook(candidate: i, fileName: fileName, title: copyTitle))
            case .copyWithFile:
                let (fileName, copyTitle) = copyName(c)
                actions.append(.copyWithFile(candidate: i, fileName: fileName, title: copyTitle, path: c.item))
            case .mergeManifest: actions.append(.mergeManifest(candidate: i))
            case .mergeStudySet: actions.append(.mergeStudySet(candidate: i))
            case .mergeAudioList: actions.append(.mergeAudioList(candidate: i))
            case .mergeTextDocument: actions.append(.mergeTextDocument(candidate: i))
            case .keepBeside:
                // A losing version of a pre-version 3 `.pkdrawing` is kept too (as `<stem>.conflict-<tag>.pkdrawing`,
                // never a page): old files are never dropped, only no longer read.
                actions.append(.keepAsConflictFile(candidate: i))
            case .discard: actions.append(.discard(candidate: i))
            }
        }
        return actions
    }

    /// `Biology (conflict iPad 2026-11-06 1405)`.
    public static func conflictTitle(_ title: String, device: String?, date: Date?, calendar: Calendar = .current) -> String {
        var parts = ["conflict"]
        if let d = device?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { parts.append(d) }
        if let date {
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            parts.append(String(format: "%04d-%02d-%02d %02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                                c.hour ?? 0, c.minute ?? 0))
        }
        return "\(title) (\(parts.joined(separator: " ")))"
    }
}

public struct ConflictReport: Sendable, Equatable {
    /// New notebooks made from package-level losers.
    public var copies: [URL] = []
    /// Conflict files written inside the package (paths relative to it).
    public var conflictFiles: [String] = []
    /// The manifest was union-merged with a losing manifest.
    public var mergedManifest = false
    /// Other files a losing version was merged into (`cards/set.json`, `audio/recordings.json`).
    public var mergedFiles: [String] = []
    /// Candidates whose content was kept (or needs no copy); only these may be resolved.
    public var kept: Set<Int> = []
    /// Candidates whose copy failed; their versions stay unresolved and are retried later.
    public var failed: [Int: String] = [:]

    public init() {}
    public var isEmpty: Bool { copies.isEmpty && conflictFiles.isEmpty && !mergedManifest && mergedFiles.isEmpty }
}

/// Applies a conflict plan to the files. No NSFileVersion here: the caller resolves the versions
/// whose index is in `report.kept`, and only after this returns.
public enum ConflictApply {
    public static func apply(_ actions: [ConflictAction], candidates: [ConflictCandidate], package: URL,
                             root: StorageRoot, io: PackageIO) async -> ConflictReport {
        var report = ConflictReport()
        let folder = package.deletingLastPathComponent()
        for action in actions {
            switch action {
            case .discard(let i):
                report.kept.insert(i)
            case .copyAsNotebook(let i, let fileName, let title):
                do {
                    let dest = folder.appending(path: fileName, directoryHint: .isDirectory)
                    try await NotebookCopy.duplicate(candidates[i].contentURL, to: dest, title: title, root: root, io: io)
                    report.copies.append(dest)
                    report.kept.insert(i)
                } catch {
                    report.failed[i] = String(describing: error)
                }
            case .copyWithFile(let i, let fileName, let title, let path):
                do {
                    let data = try await loserData(candidates[i], package: package, io: io)
                    if try await sameAsCurrent(data, path, package: package, io: io)
                        || copyExists(of: data, at: path, title: title, in: folder) {
                        report.kept.insert(i)
                        continue
                    }
                    let dest = folder.appending(path: fileName, directoryHint: .isDirectory)
                    // The losing file goes into the staged copy before it is moved in: a crash leaves no copy
                    // that only repeats the current document.
                    try await NotebookCopy.duplicate(package, to: dest, title: title, root: root, io: io) { staged in
                        let target = staged.appending(path: path)
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true)
                        try io.writeFile(data, to: target)
                    }
                    report.copies.append(dest)
                    report.kept.insert(i)
                } catch {
                    report.failed[i] = String(describing: error)
                }
            case .keepAsConflictFile(let i):
                do {
                    let data = try await loserData(candidates[i], package: package, io: io)
                    if let path = try await keepBeside(data, item: candidates[i].item, package: package, io: io) {
                        report.conflictFiles.append(path)
                    }
                    report.kept.insert(i)
                } catch {
                    report.failed[i] = String(describing: error)
                }
            case .mergeManifest(let i):
                await merge(i, NibFormat.manifestFileName, candidates: candidates, package: package, io: io, into: &report) { data in
                    let loser = try NibJSON.decode(Manifest.self, from: data)
                    return try await io.write(package, options: .forMerging) { u -> Bool in
                        let manifestURL = u.appending(path: NibFormat.manifestFileName)
                        let currentData = try PackageFiles.read(manifestURL)
                        let current = try NibJSON.decode(Manifest.self, from: currentData)
                        let merged = ConflictMerge.manifest(current: current, loser: loser)
                        guard merged != current else { return false }
                        try io.writeFile(currentData, to: u.appending(path: NibFormat.previousManifestFileName))
                        try io.writeFile(try NibJSON.encode(merged), to: manifestURL)
                        return true
                    }
                }
            case .mergeStudySet(let i):
                await merge(i, StudySet.path, candidates: candidates, package: package, io: io, into: &report) { data in
                    let loser = try NibJSON.decode(StudySet.self, from: data)
                    guard loser.access() == .readWrite else { throw StoreError.readOnly(nil) }
                    return try await mergeFile(StudySet.path, previous: StudySet.previousPath, package: package, io: io,
                                               empty: StudySet()) { (current: StudySet) in
                        guard current.access() == .readWrite else { throw StoreError.readOnly(nil) }
                        return ConflictMerge.studySet(current: current, loser: loser)
                    }
                }
            case .mergeTextDocument(let i):
                let device = candidates[i].savingComputer
                await merge(i, TextDocument.path, candidates: candidates, package: package, io: io, into: &report) { data in
                    let loser = try NibJSON.decode(TextDocument.self, from: data)
                    guard loser.access() == .readWrite else { throw StoreError.readOnly(nil) }
                    return try await mergeFile(TextDocument.path, previous: TextDocument.previousPath, package: package,
                                               io: io, empty: TextDocument(blocks: [])) { (current: TextDocument) in
                        guard current.access() == .readWrite else { throw StoreError.readOnly(nil) }
                        return ConflictMerge.textDocument(current: current, loser: loser, device: device)
                    }
                }
            case .mergeAudioList(let i):
                await merge(i, AudioIndex.fileName, candidates: candidates, package: package, io: io, into: &report) { data in
                    let loser = try NibJSON.decode(AudioIndex.self, from: data)
                    guard loser.access == .readWrite else { throw StoreError.readOnly(nil) }
                    return try await mergeFile(AudioIndex.fileName, previous: AudioIndex.previousFileName, package: package,
                                               io: io, empty: AudioIndex()) { (current: AudioIndex) in
                        guard current.access == .readWrite else { throw StoreError.readOnly(nil) }
                        return ConflictMerge.audio(current: current, loser: loser)
                    }
                }
            }
        }
        return report
    }

    /// A merge of a losing whole-file version. When it cannot merge (the loser or the current file does not
    /// decode, or is from a newer Nib) the loser is kept beside the current file instead, so it is not
    /// retried on every open. A locked package without its key and an undownloaded file stay unresolved.
    static func merge(_ i: Int, _ item: String, candidates: [ConflictCandidate], package: URL, io: PackageIO,
                      into report: inout ConflictReport, _ body: (Data) async throws -> Bool) async {
        do {
            let data = try await loserData(candidates[i], package: package, io: io)
            do {
                if try await sameAsCurrent(data, item, package: package, io: io) {
                    report.kept.insert(i)
                    return
                }
                if try await body(data) {
                    if item == NibFormat.manifestFileName { report.mergedManifest = true } else { report.mergedFiles.append(item) }
                }
            } catch let e where !(e is PackageLockError) && !Self.isNotDownloaded(e) {
                if let path = try await keepBeside(data, item: item, package: package, io: io) {
                    report.conflictFiles.append(path)
                }
            }
            report.kept.insert(i)
        } catch {
            report.failed[i] = String(describing: error)
        }
    }

    static func isNotDownloaded(_ error: any Error) -> Bool {
        if case StoreError.notDownloaded = error { return true }
        return false
    }

    /// True when `item`'s current plain content is exactly `data`: the loser holds nothing the current file
    /// does not.
    static func sameAsCurrent(_ data: Data, _ item: String, package: URL, io: PackageIO) async throws -> Bool {
        try await io.read(package, timeout: .seconds(60)) { u in
            let url = u.appending(path: item)
            guard FileManager.default.fileExists(atPath: url.path) else { return false }
            return (try? PackageFiles.read(url)) == data
        }
    }

    /// Writes `data` beside `item` under its content tag. Returns the path written, or nil when the current
    /// file or a conflict file with that tag already holds the same bytes (an earlier run kept it).
    static func keepBeside(_ data: Data, item: String, package: URL, io: PackageIO) async throws -> String? {
        let path = ConflictPlan.conflictPath(for: item, tag: ConflictPlan.contentTag(data))
        return try await io.write(package, options: .forMerging) { u -> String? in
            let fm = FileManager.default
            let current = u.appending(path: item)
            if fm.fileExists(atPath: current.path), (try? PackageFiles.read(current)) == data { return nil }
            let target = u.appending(path: path)
            if fm.fileExists(atPath: target.path) {
                if (try? PackageFiles.read(target)) == data { return nil }
                throw StoreError.nameTaken(path)
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try io.writeFile(data, to: target)
            return path
        }
    }

    /// An earlier run already made the copy: a package in `folder` named after `title` (or a numbered variant)
    /// whose `path` holds exactly `data`.
    static func copyExists(of data: Data, at path: String, title: String, in folder: URL) -> Bool {
        let ext = "." + NibFormat.packageExtension
        let base = NameRules.sanitize(title).lowercased()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(ext) {
            let stem = String(name.dropLast(ext.count)).lowercased()
            // `Title (conflict ...)`, `Title (conflict ...) 2`, ...
            let rest = stem.hasPrefix(base) ? stem.dropFirst(base.count) : nil
            guard let rest, rest.isEmpty || (rest.hasPrefix(" ") && Int(rest.dropFirst()) != nil) else { continue }
            if (try? PackageFiles.read(folder.appending(path: name).appending(path: path))) == data { return true }
        }
        return false
    }

    /// The losing bytes as plain data. In a locked package the version is an envelope (FORMAT section 8):
    /// it is opened with the notebook's key, so the copy written back through `PackageIO.writeFile` is
    /// sealed once. Without the key in memory this throws, and the version stays unresolved until a later
    /// try with the notebook unlocked.
    static func loserData(_ candidate: ConflictCandidate, package: URL, io: PackageIO,
                          ring: PackageKeyRing = .shared) async throws -> Data {
        let data = try await io.read(candidate.contentURL, timeout: .seconds(60)) { u in try Data(contentsOf: u) }
        guard PackageLock.isSealed(data) else { return data }
        // Sealed, but the package is no longer locked: its key may be gone, and ciphertext written into a plain
        // package would read as damaged. Left unresolved (iCloud keeps the version).
        guard let lock = LockInfo.read(package: package) else { throw PackageLockError.damaged(candidate.item) }
        guard let key = ring.key(for: lock.lockID) else { throw PackageLockError.locked }
        return try PackageLock.open(data, key: key, lockID: lock.lockID, name: candidate.item)
    }

    /// Merges into a whole-file JSON document (`set.json`, `recordings.json`): the current file (absent:
    /// `empty`), merged, written after its previous copy, only when the merge changed it. A current file
    /// that is a placeholder or does not decode is never written over (throws).
    static func mergeFile<T: Codable & Equatable & Sendable>(
        _ path: String, previous: String, package: URL, io: PackageIO, empty: T,
        merge: @escaping @Sendable (T) throws -> T) async throws -> Bool {
        try await io.write(package, options: .forMerging) { u -> Bool in
            let fileURL = u.appending(path: path)
            let fm = FileManager.default
            var currentData: Data?
            if fm.fileExists(atPath: fileURL.path) {
                currentData = try PackageFiles.read(fileURL)
            } else if fm.fileExists(atPath: fileURL.deletingLastPathComponent()
                .appending(path: Placeholder.name(for: fileURL.lastPathComponent)).path) {
                throw StoreError.notDownloaded(path)
            }
            let current = try currentData.flatMap { $0.isEmpty ? nil : try NibJSON.decode(T.self, from: $0) } ?? empty
            let merged = try merge(current)
            guard merged != current else { return false }
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let currentData, !currentData.isEmpty { try io.writeFile(currentData, to: u.appending(path: previous)) }
            try io.writeFile(try NibJSON.encode(merged), to: fileURL)
            return true
        }
    }
}

public enum ConflictMerge {
    /// Union of pages: the current manifest wins on order and metadata; pages only the loser lists
    /// are added (in the loser's order, after the page they followed there). Nothing is removed.
    public static func manifest(current: Manifest, loser: Manifest) -> Manifest {
        let currentIDs = Set(current.pages.map(\.id))
        let added = Set(loser.pages.map(\.id)).subtracting(currentIDs)
        guard !added.isEmpty else { return current }
        return ManifestMerge.merge(local: loser, remote: current, localAdded: added, localRemoved: [],
                                   localMetadataEdited: false)
    }

    /// A losing `set.json` merged into the current one, with no common base: every card of either side
    /// is kept (a card only one side has was added there or deleted on the other; it stays). A card both
    /// have keeps the current content and the review with the later `lastReviewed`; when the loser's
    /// content (front, back, source) differs, the loser's card is also kept as a new card right after it,
    /// like a conflict page. The copy's id is `<id>-<8 hex of the loser card's hash>`, so a repeated merge
    /// finds it and adds no second one. Options: the current set's.
    public static func studySet(current: StudySet, loser: StudySet) -> StudySet {
        // Base: no cards (every card counts as new on both sides) and the loser's options, so the
        // current options are kept wherever they differ.
        let base = StudySet(cards: [], startWith: loser.startWith, shuffle: loser.shuffle)
        var out = StudySet.merge(base: base, ours: current, theirs: loser)
        let currentByID = Dictionary(current.cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var cards: [StudyCard] = []
        let loserByID = Dictionary(loser.cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(out.cards.map(\.id))
        for card in out.cards {
            cards.append(card)
            guard let mine = currentByID[card.id], let theirs = loserByID[card.id],
                  mine.front != theirs.front || mine.back != theirs.back || mine.source != theirs.source else { continue }
            var copy = theirs
            copy.id = "\(theirs.id)-\(ConflictPlan.contentTag((try? NibJSON.encode(theirs)) ?? Data(theirs.id.utf8)))"
            if ids.contains(copy.id) { continue }
            cards.append(copy)
        }
        out.cards = cards
        return out
    }

    /// A losing `text/document.json` merged into the current one, block by block with no common base
    /// (`TextMerge`): the blocks' lineage stamps tell one-sided edits from edits on both sides; a block both sides
    /// edited is kept twice, the loser's copy marked as a conflict from `device`; every block either side has stays.
    public static func textDocument(current: TextDocument, loser: TextDocument, device: String?) -> TextDocument {
        var merged = TextMerge.merge(base: nil, ours: current, theirs: loser, theirDevice: device).document
        // Nothing to write when only the write lists differ (two devices that merged the same pair already agree):
        // the current file stays, byte for byte.
        func content(_ d: TextDocument) -> TextDocument {
            var e = d
            e.writes = []
            return e
        }
        if content(merged) == content(current) { return current }
        // A write of its own, so a later file made from the current one alone does not count as made from this merge.
        // Taken from the inputs, not at random: two devices merging the same pair write the same bytes.
        let seed = (current.writes + ["|"] + loser.writes + ["|", TextMerge.digest(content(merged))]).joined(separator: ",")
        let run = TextMerge.digest(seed).prefix(16)
        merged.writes = Array((["\(run).1"] + merged.writes).prefix(TextDocument.writesLimit))
        return merged
    }

    /// A losing `recordings.json` merged into the current one: the union by id (FORMAT section 12, rule 2,
    /// with nothing deleted on the loser's side). A recording both list keeps the current entry, except its
    /// title when the current one is still a default `Recording N` and the loser's was renamed.
    public static func audio(current: AudioIndex, loser: AudioIndex) -> AudioIndex {
        func isDefault(_ t: String) -> Bool { t.hasPrefix("Recording ") && Int(t.dropFirst("Recording ".count)) != nil }
        let currentByID = Dictionary(current.recordings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let renamed = Set(loser.recordings.filter { r in
            guard let c = currentByID[r.id] else { return false }
            return isDefault(c.title) && !isDefault(r.title) && c.title != r.title
        }.map(\.id))
        return AudioIndex.merged(ours: loser, theirs: current, renamed: renamed, deleted: [])
    }
}

/// NSFileVersion plumbing (thin; checked on devices only).
public enum CloudVersions {
    /// Every unresolved conflict version of the package and of the files inside it.
    public static func candidates(in package: URL) -> [ConflictCandidate] {
        var out: [ConflictCandidate] = []
        func add(_ url: URL, item: String) {
            for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                out.append(ConflictCandidate(item: item, contentURL: v.url, savingComputer: v.localizedNameOfSavingComputer,
                                             modified: v.modificationDate))
            }
        }
        add(package, item: "")
        // Every file in the package, at any depth (whiteboard tiles, study set and text files, audio,
        // removed items, files of a newer Nib). Hidden names are iCloud placeholders and system files.
        let fm = FileManager.default
        func walk(_ dir: URL, _ rel: String) {
            for name in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where !name.hasPrefix(".") {
                let url = dir.appending(path: name)
                let path = rel.isEmpty ? name : "\(rel)/\(name)"
                // Links are not followed (a link to its own folder would recurse forever) and have no versions.
                guard let type = (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else { continue }
                if type == .typeDirectory { walk(url, path) } else if type == .typeRegular { add(url, item: path) }
            }
        }
        walk(package, "")
        return out
    }

    /// Cheap probe used before the full scan.
    public static func hasConflicts(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]).ubiquitousItemHasUnresolvedConflicts) == true
    }

    /// Marks the kept versions resolved and removes other versions of an item only when nothing
    /// unresolved is left for it. Runs inside a coordinated write on the package.
    static func resolve(kept: [ConflictCandidate], in package: URL) {
        let byItem = Dictionary(grouping: kept, by: \.item)
        for (item, done) in byItem {
            let url = item.isEmpty ? package : package.appending(path: item)
            let doneURLs = Set(done.map { $0.contentURL.standardizedFileURL })
            let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
            for v in versions where doneURLs.contains(v.url.standardizedFileURL) { v.isResolved = true }
            if (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).isEmpty {
                try? NSFileVersion.removeOtherVersionsOfItem(at: url)
            }
        }
    }

    /// Before an editor opens a document in iCloud mode: download the package,
    /// then keep every version from another device before anything is written. Every document kind, after
    /// the unlock gate (a locked package's losers need its key). Local mode: nothing.
    public static func prepareForOpen(_ url: URL, root: StorageRoot?) async throws {
        guard let root, root.mode == .iCloud else { return }
        try await CloudDownload.ensureDownloaded(url)
        _ = try? await resolveConflicts(at: url, root: root)
    }

    /// Full resolution of a closed notebook: snapshot, keep every loser (copy, conflict file or
    /// merge), then resolve only the versions whose content was kept. Returns nil when there was
    /// nothing to do. One run per package at a time: a second caller waits for the running one.
    public static func resolveConflicts(at package: URL, root: StorageRoot,
                                        io: PackageIO = PackageIO(label: "nib.conflicts")) async throws -> ConflictReport? {
        try await ResolveGate.shared.run(package.standardizedFileURL.path) {
            try await resolveNow(at: package, root: root, io: io)
        }
    }

    private static func resolveNow(at package: URL, root: StorageRoot, io: PackageIO) async throws -> ConflictReport? {
        if LibraryScanner.isMarkdownFile(package) {
            // A plain file: merged by line, a conflict copy beside it where both changed the same lines.
            let bases = MarkdownBaseStore(support: root.support)
            let copies = try await MarkdownNoteFile.resolveConflictVersions(
                at: package, base: bases.load(id: NotebookSummary.markdownID(package)), io: io)
            var report = ConflictReport()
            report.copies = copies
            return copies.isEmpty ? nil : report
        }
        let candidates = try await io.read(package, options: .withoutChanges, timeout: .seconds(60)) { u in
            CloudVersions.candidates(in: u)
        }
        guard !candidates.isEmpty else { return nil }
        let manifestData = try? await io.read(package, timeout: .seconds(60)) { u in
            try PackageFiles.read(u.appending(path: NibFormat.manifestFileName))
        }
        let manifest = manifestData.flatMap { try? NibJSON.decode(Manifest.self, from: $0) }
        let title = manifest?.title ?? package.deletingPathExtension().lastPathComponent
        let actions = ConflictPlan.plan(candidates, title: title,
                                        existingNames: NameRules.existingNames(in: package.deletingLastPathComponent()))
        // A snapshot only when some action may write (discards change nothing).
        if actions.contains(where: { if case .discard = $0 { false } else { true } }) {
            _ = try await SnapshotStore(root: root, io: io).take(package, notebookID: manifest?.id ?? title,
                                                                 reason: .beforeConflict)
        }
        let report = await ConflictApply.apply(actions, candidates: candidates, package: package, root: root, io: io)
        let kept = report.kept.sorted().map { candidates[$0] }
        if !kept.isEmpty {
            let wrapped = kept
            try await io.write(package, options: .forMerging) { u in CloudVersions.resolve(kept: wrapped, in: u) }
        }
        return report
    }
}

/// One conflict resolution per package at a time (the background pass and an open can meet).
actor ResolveGate {
    static let shared = ResolveGate()
    private var running: [String: Task<ConflictReport?, any Error>] = [:]

    func run(_ key: String, _ work: @escaping @Sendable () async throws -> ConflictReport?) async throws -> ConflictReport? {
        if let task = running[key] { return try await task.value }
        let task = Task { try await work() }
        running[key] = task
        defer { running[key] = nil }
        return try await task.value
    }
}
