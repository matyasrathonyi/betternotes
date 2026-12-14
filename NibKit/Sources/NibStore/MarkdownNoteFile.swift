import Foundation
import NibFormat
import NibMarkdown
import Synchronization

/// Library operations on Markdown notes (plain `.md` files; DocumentKind.markdown).
public enum MarkdownNotes {
    /// Creates a note named `title` (` 2`, ` 3` on a clash) in `folder`, holding `text`. Never replaces a file.
    public static func create(in folder: URL, title: String, text: String = "", io: PackageIO) async throws -> URL {
        try await create(in: folder, title: title, data: MarkdownFileText(text: text).data, io: io)
    }

    /// `create` with the file's exact bytes (a note switched back from a document it was switched to, unedited).
    public static func create(in folder: URL, title: String, data: Data, io: PackageIO) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = NameRules.sanitize(title).isEmpty ? "Untitled" : NameRules.sanitize(title)
        // Names found taken on disk stay taken, so a name the listing does not show as taken (a case or Unicode
        // form the file system folds but the listing compare does not) is never tried twice.
        var tried: Set<String> = []
        for _ in 0..<50 {
            let name = NameRules.uniqueName(base: base, ext: NibFormat.markdownExtension,
                                            existing: NameRules.existingNames(in: folder).union(tried))
            tried.insert(name)
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let made = try await io.write(url) { u -> Bool in
                guard !FileManager.default.fileExists(atPath: u.path) else { return false }
                try data.write(to: u, options: .withoutOverwriting)
                return true
            }
            if made { return url }
        }
        throw StoreError.nameTaken(title)
    }

    public enum AppendError: Error, Equatable {
        /// The note is gone (or is not a file).
        case missing
        /// The note is not UTF-8 text: never written.
        case notText
    }

    /// Adds `block` to the end of the note at `url` (the share sheet and Append to Note), after an empty
    /// line, in the note's own line endings and byte order mark. One coordinated write that reads and writes the
    /// bytes inside it, so a save from the note's open editor (which presents the file) comes before or after, never
    /// in between, and the editor hears of the change and merges it like any other outside edit. An evicted iCloud
    /// note is downloaded first (at most a minute; the write waits at most 20 s, so a stalled iCloud never holds the
    /// caller's file queue). Never creates a note. Returns the text now on disk.
    @discardableResult
    public static func append(_ block: String, to url: URL, io: PackageIO) async throws -> MarkdownFileText {
        try await rewrite(url, io: io) { appending(block, to: $0) }
    }

    /// The note at `url` with its text changed by `transform` (Append to Note; a tag added or removed from the
    /// library, `MarkdownTags`), in the note's own byte order mark, written only when the text changed. The same
    /// coordinated read and write inside one `.forMerging` write as `append` describes, so an open editor's save comes
    /// before or after, and the editor merges the change like any outside edit. An error `transform` throws leaves the
    /// file as it is. Never creates a note. Returns the text now on disk.
    @discardableResult
    public static func rewrite(_ url: URL, io: PackageIO, _ transform: @escaping @Sendable (String) throws -> String) async throws -> MarkdownFileText {
        var downloaded = false
        while true {
            let outcome = try await io.write(url, options: .forMerging, timeout: .seconds(20)) { u -> Result<MarkdownFileText, AppendError> in
                let values = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else { return .failure(.missing) }
                guard let file = MarkdownFileText(data: try Data(contentsOf: u)) else { return .failure(.notText) }
                let joined = MarkdownFileText(text: try transform(file.text), hasBOM: file.hasBOM)
                if joined != file { try FileReplace.replace(u, with: joined.data) } // keeps Finder tags and the creation date
                return .success(joined)
            }
            switch outcome {
            case .success(let text):
                return text
            case .failure(.missing) where !downloaded && MarkdownNoteFile.hasCloudPlaceholder(url):
                downloaded = true
                _ = try? await io.read(url, timeout: .seconds(60)) { u in try Data(contentsOf: u) }
            case .failure(let error):
                throw error
            }
        }
    }

    /// `existing` with `block` added: an empty line between (none in an empty note), the block's line breaks in the
    /// note's dominant line ending, and the note's last line ending kept after it (a newline when it had none).
    public static func appending(_ block: String, to existing: String) -> String {
        // A NUL would make the note unreadable as text (`MarkdownFileText`): it is dropped.
        let clean = block.replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return existing }
        let ending = MarkdownFileText.string(for: MarkdownFileText.dominantLineEnding(Array(existing.utf16)))
        let body = clean.replacingOccurrences(of: "\n", with: ending)
        // Trailing spaces and tabs on the last line are kept (two spaces are a Markdown line break); only the empty
        // lines at the end go, so exactly one empty line separates the old text from the new.
        var head = existing
        while let last = head.unicodeScalars.last, last == "\n" || last == "\r" { head.unicodeScalars.removeLast() }
        if head.isEmpty { return body + ending }
        return head + ending + ending + body + ending
    }

    /// A copy beside the note, named like a duplicated notebook (` 2`).
    public static func duplicate(_ url: URL, title: String, io: PackageIO) async throws -> URL {
        let data = try await io.read(url) { u in try Data(contentsOf: u) }
        let folder = url.deletingLastPathComponent()
        for _ in 0..<50 {
            let name = NameRules.uniqueName(base: NameRules.sanitize(title), ext: url.pathExtension,
                                            existing: NameRules.existingNames(in: folder))
            let dest = folder.appending(path: name, directoryHint: .notDirectory)
            let made = try await io.write(dest) { u -> Bool in
                guard !FileManager.default.fileExists(atPath: u.path) else { return false }
                try data.write(to: u, options: .withoutOverwriting)
                return true
            }
            if made { return dest }
        }
        throw StoreError.nameTaken(title)
    }

    /// `Title (conflict 2026-12-08 0912).md`, a plain note beside the original, so Obsidian and the library show it.
    public static func conflictCopyName(for url: URL, date: Date, existing: Set<String>) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? NibFormat.markdownExtension : url.pathExtension
        return NameRules.uniqueName(base: "\(stem) (conflict \(f.string(from: date)))", ext: ext, existing: existing)
    }

    /// Writes `data` as a conflict copy of `url`; returns the copy.
    public static func writeConflictCopy(_ data: Data, of url: URL, date: Date = Date(), io: PackageIO) async throws -> URL {
        let folder = url.deletingLastPathComponent()
        for _ in 0..<50 {
            let name = conflictCopyName(for: url, date: date, existing: NameRules.existingNames(in: folder))
            let dest = folder.appending(path: name, directoryHint: .notDirectory)
            let made = try await io.write(dest) { u -> Bool in
                guard !FileManager.default.fileExists(atPath: u.path) else { return false }
                try data.write(to: u, options: .withoutOverwriting)
                return true
            }
            if made { return dest }
        }
        throw StoreError.nameTaken(url.lastPathComponent)
    }
}

/// One open Markdown note: its bytes on disk, the last bytes this session read or wrote (the merge base), and the
/// save that never writes over bytes it has not seen.
///
/// The editor owns the text. `save` writes it only when the file still holds the base; when someone else changed the
/// file, it merges by line (`MarkdownMerge`), keeps theirs whole as a conflict copy when both sides changed the same
/// lines, and returns what is now on disk so the editor can show it.
public final class MarkdownNoteFile: Sendable {
    public enum Opened: Sendable, Equatable {
        case editable(MarkdownFileText)
        /// Not UTF-8: shown read only, never written.
        case readOnly(String)
    }

    public struct SaveResult: Sendable, Equatable {
        /// The text now on disk (ours, or ours merged with theirs).
        public var onDisk: MarkdownFileText
        /// Theirs was merged in: the editor should show `onDisk`.
        public var merged: Bool
        /// Both sides changed the same lines; theirs was kept whole here.
        public var conflictCopy: URL?
    }

    public enum Remote: Sendable, Equatable {
        /// The file holds the base.
        case unchanged
        /// Someone else changed the file. nil text: no longer UTF-8.
        case changed(MarkdownFileText?, Data)
        /// The file is gone.
        case missing
    }

    public enum SaveError: Error, Equatable {
        /// The file kept changing under us.
        case busy
        /// The file is gone (deleted, or moved without coordination). Nothing was written: a note is never recreated
        /// behind the back of whoever removed it.
        case missing
        /// The file on disk is not UTF-8 any more; ours went to `copy` instead.
        case notText(copy: URL)
    }

    private enum WriteOutcome: Sendable { case written, changed(Data), missing }

    private let state: Mutex<(url: URL, base: Data?, copied: Data?)>
    /// One save at a time (the editor's ordered saves and the Mac's blocking save on window close).
    private let gate = SaveGate()
    public let io: PackageIO
    /// Kept out of the coordinator's notifications for our own writes.
    public let presenter: (any NSFilePresenter & Sendable)?

    public var url: URL { state.withLock { $0.url } }
    /// The bytes last read or written by this session.
    public var base: Data? { state.withLock { $0.base } }

    public init(url: URL, base: Data?, io: PackageIO, presenter: (any NSFilePresenter & Sendable)? = nil) {
        state = Mutex((url, base, nil))
        self.io = io
        self.presenter = presenter
    }

    public func moved(to url: URL) { state.withLock { $0.url = url } }

    /// Keeps `data` (the other side's bytes, which lose lines to ours) whole as a conflict copy beside the note, once:
    /// the same bytes again (a save that failed and is merged once more) make no second copy. nil when skipped.
    public func keepConflictCopy(_ data: Data, now: Date = Date()) async throws -> URL? {
        if state.withLock({ $0.copied == data }) { return nil }
        let c = try await MarkdownNotes.writeConflictCopy(data, of: url, date: now, io: io)
        state.withLock { $0.copied = data }
        return c
    }

    /// Reads the note. The base becomes what was read.
    public func open() async throws -> Opened {
        let data = try await io.read(url, presenter: presenter) { u in try Data(contentsOf: u) }
        state.withLock { $0.base = data }
        if let text = MarkdownFileText(data: data) { return .editable(text) }
        return .readOnly("This file is not UTF-8 text. Betternotes shows it read only and never writes it.")
    }

    /// What is on disk compared with the base. Does not move the base: call `accept` once the editor shows it.
    public func readRemote() async throws -> Remote {
        let url = self.url
        let data = try await io.read(url, presenter: presenter) { u -> Data? in
            FileManager.default.fileExists(atPath: u.path) ? try Data(contentsOf: u) : nil
        }
        guard let data else { return .missing }
        if data == base { return .unchanged }
        return .changed(MarkdownFileText(data: data), data)
    }

    /// The editor now shows `data` (or a merge built on it): it becomes the base.
    public func accept(_ data: Data) { state.withLock { $0.base = data } }

    /// Writes `ours` unless the file changed since the base; then merges. Writes nothing when the file already holds
    /// exactly these bytes. The base moves only when a write lands: a save that fails after merging leaves the base
    /// where it was, so the next save merges the other side's bytes again instead of writing over them.
    public func save(_ ours: MarkdownFileText, now: Date = Date()) async throws -> SaveResult {
        await gate.lock()
        do {
            let r = try await saveLocked(ours, now: now)
            await gate.unlock()
            return r
        } catch {
            await gate.unlock()
            throw error
        }
    }

    private func saveLocked(_ ours: MarkdownFileText, now: Date) async throws -> SaveResult {
        var ours = ours
        var merged = false
        var copy: URL?
        var expected = base
        var downloaded = false
        for _ in 0..<4 {
            let oursData = ours.data
            let url = self.url
            let known = expected
            // Write only when the disk holds the base (or already holds ours).
            let outcome = try await io.write(url, options: .forReplacing, presenter: presenter) { u -> WriteOutcome in
                guard FileManager.default.fileExists(atPath: u.path) else { return .missing }
                let disk = try Data(contentsOf: u)
                if disk == oursData { return .written }
                if disk == known {
                    try FileReplace.replace(u, with: oursData) // keeps Finder tags and the creation date
                    return .written
                }
                return .changed(disk)
            }
            switch outcome {
            case .written:
                state.withLock { $0.base = oursData }
                return SaveResult(onDisk: ours, merged: merged, conflictCopy: copy)
            case .missing:
                // iCloud took the local copy away (evicted): a coordinated read downloads it; then try again.
                if !downloaded, Self.hasCloudPlaceholder(url) {
                    downloaded = true
                    _ = try? await io.read(url, presenter: presenter) { u in try Data(contentsOf: u) }
                    continue
                }
                throw SaveError.missing
            case .changed(let disk):
                // Someone else wrote the file: merge onto their bytes, then try again with those as the base.
                guard let theirs = MarkdownFileText(data: disk) else {
                    let c = try await MarkdownNotes.writeConflictCopy(oursData, of: url, date: now, io: io)
                    state.withLock { $0.base = disk }
                    throw SaveError.notText(copy: c)
                }
                let baseText = known.flatMap(MarkdownFileText.init(data:))?.text
                let result: MarkdownMerge.Result
                if let baseText {
                    result = MarkdownMerge.merge(base: baseText, ours: ours.text, theirs: theirs.text)
                } else {
                    result = .init(text: ours.text, conflicted: ours.text != theirs.text)
                }
                // Every version of theirs that loses lines to ours is kept whole, not only the first.
                if result.conflicted, let c = try await keepConflictCopy(disk, now: now) { copy = c }
                ours = MarkdownFileText(text: result.text, hasBOM: ours.hasBOM)
                merged = true
                expected = disk
            }
        }
        throw SaveError.busy
    }

    /// iCloud keeps an evicted file as `.<name>.icloud` beside where it was.
    public static func hasCloudPlaceholder(_ url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    // MARK: iCloud conflict versions

    /// Keeps every unresolved iCloud version of the note: each is merged into the current file by line (base: the
    /// last bytes this device read or wrote, when known), and kept whole as a conflict copy where both changed the
    /// same lines or no base is known. Only versions whose content was kept are marked resolved. Returns the
    /// conflict copies written.
    @discardableResult
    public static func resolveConflictVersions(at url: URL, base: Data?, io: PackageIO,
                                               presenter: (any NSFilePresenter & Sendable)? = nil,
                                               now: Date = Date()) async throws -> [URL] {
        let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
        guard !versions.isEmpty else { return [] }
        var copies: [URL] = []
        var kept: [URL] = []
        for v in versions {
            let read = try? await io.read(v.url) { u in try Data(contentsOf: u) }
            guard let theirs = read else { continue }
            let current = try await io.read(url, presenter: presenter) { u in try Data(contentsOf: u) }
            if theirs == current { kept.append(v.url); continue }
            let file = MarkdownNoteFile(url: url, base: base ?? current, io: io, presenter: presenter)
            if let b = base, let t = MarkdownFileText(data: theirs), let c = MarkdownFileText(data: current),
               let bt = MarkdownFileText(data: b) {
                let r = MarkdownMerge.merge(base: bt.text, ours: c.text, theirs: t.text)
                if r.conflicted {
                    copies.append(try await MarkdownNotes.writeConflictCopy(theirs, of: url, date: now, io: io))
                }
                if r.text != c.text {
                    file.accept(current)
                    _ = try await file.save(MarkdownFileText(text: r.text, hasBOM: c.hasBOM), now: now)
                }
            } else {
                copies.append(try await MarkdownNotes.writeConflictCopy(theirs, of: url, date: now, io: io))
            }
            kept.append(v.url)
        }
        let done = Set(kept.map(\.standardizedFileURL))
        try await io.write(url, options: .forMerging, presenter: presenter) { u in
            for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: u) ?? [] where done.contains(v.url.standardizedFileURL) {
                v.isResolved = true
            }
            if (NSFileVersion.unresolvedConflictVersionsOfItem(at: u) ?? []).isEmpty {
                try? NSFileVersion.removeOtherVersionsOfItem(at: u)
            }
        }
        return copies
    }
}

/// The last bytes this device read or wrote for each Markdown note, outside the vault (the app's support folder), so
/// an iCloud conflict found after a relaunch still merges three ways. A cache: losing it only means a conflict copy
/// where a merge would have been possible.
public struct MarkdownBaseStore: Sendable {
    public let directory: URL

    public init(support: URL) {
        directory = support.appending(path: "MarkdownBases", directoryHint: .isDirectory)
    }

    private func file(for id: String) -> URL {
        var h: UInt64 = 0xcbf29ce484222325
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return directory.appending(path: String(format: "%016llx.md", h), directoryHint: .notDirectory)
    }

    public func load(id: String) -> Data? { try? Data(contentsOf: file(for: id)) }

    public func store(_ data: Data, id: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: id), options: .atomic)
    }

    public func remove(id: String) { try? FileManager.default.removeItem(at: file(for: id)) }
}

/// An async lock: callers queue in order; nothing blocks a thread.
actor SaveGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func unlock() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
