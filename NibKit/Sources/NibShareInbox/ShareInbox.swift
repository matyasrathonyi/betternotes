import Foundation

/// What the share extension hands to the app (iPhone and iPad share sheet). The extension copies what it
/// was given into one folder per share in the App Group container and finishes; the app imports each finished folder
/// when it next becomes active and deletes it. Foundation only: the extension links this and nothing of the store.
///
/// Layout, under `<group>/Share Inbox/`:
/// - `<uuid>.partial/`: a share being written (the extension's sheet is open). The app never reads these; it deletes
///   ones older than a day.
/// - `<uuid>.share/`: a finished share: `share.json` (`ShareRecord`) and the copied files it lists.
/// - `folders.json`: the library's folders, written by the app, for the sheet's destination list.
/// - `last-folder.json`: the destination the sheet used last.
/// - `notes.json`: the library's Markdown notes (`ShareNoteChoice`), written by the app, for text and links.
/// - `last-note.json`: the note the sheet added text to last ("" for a new note).
public struct ShareInbox: Sendable {
    public static let appGroup = "group.com.matyasrathonyi.nib"
    public static let folderName = "Share Inbox"
    static let recordName = "share.json"
    static let partialExtension = "partial"
    static let shareExtension = "share"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The inbox inside an App Group container.
    public init(groupContainer: URL) {
        root = groupContainer.appending(path: Self.folderName, directoryHint: .isDirectory)
    }

    /// The inbox in this process's App Group container; nil when the group is not available (an unsigned build).
    public static var shared: ShareInbox? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup).map(ShareInbox.init(groupContainer:))
    }

    // MARK: Writing (the extension)

    /// A new, empty share folder (`<uuid>.partial`).
    public func begin() throws -> ShareDraft {
        let id = UUID()
        let folder = root.appending(path: "\(id.uuidString).\(Self.partialExtension)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return ShareDraft(id: id, folder: folder, inboxRoot: root)
    }

    // MARK: Reading (the app)

    /// Finished shares, oldest first. A share whose record cannot be read is listed with a nil record, so the app can
    /// remove it.
    public func pending() -> [PendingShare] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        var out: [PendingShare] = []
        for name in names where (name as NSString).pathExtension == Self.shareExtension {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard Self.isPlainDirectory(folder) else { continue }
            out.append(PendingShare(folder: folder, record: Self.readRecord(in: folder)))
        }
        return out.sorted { ($0.record?.created ?? .distantPast, $0.folder.lastPathComponent)
            < ($1.record?.created ?? .distantPast, $1.folder.lastPathComponent) }
    }

    /// Deletes a share once imported (or unreadable).
    public func remove(_ share: PendingShare) {
        try? FileManager.default.removeItem(at: share.folder)
    }

    /// Imports a share may fail before it goes (a full disk, a library that refused the write, a PDF it can't read).
    public static let maxAttempts = 3
    static let attemptsName = "attempts"

    public enum Outcome: Equatable, Sendable {
        case removed
        case kept(attempt: Int)
    }

    /// Drops `names` (files of `share` that are now in the library) from its record and its folder, right after they
    /// were imported. A later pass then never imports them again: not after another file of the share failed, and not
    /// after Betternotes was killed before the share was done (both made duplicates).
    /// The files go even when the record cannot be rewritten (a full disk: deleting needs no space), and a later pass
    /// sees only files that are there (`PendingShare.files`). Text or a link shared beside files is never imported
    /// (the sheet says so), so it goes from the record too: a share whose files are all in must not read as text.
    @discardableResult
    public func markImported(_ names: [String], in share: PendingShare) -> PendingShare {
        guard var record = share.record, !names.isEmpty else { return share }
        let done = Set(names)
        record.files.removeAll { done.contains($0) }
        record.text = nil
        record.url = nil
        record.urlTitle = nil
        if let data = try? JSONEncoder.share.encode(record) {
            try? data.write(to: share.folder.appending(path: Self.recordName), options: .atomic)
        }
        for name in names where ShareRecord.isSafeFileName(name) {
            try? FileManager.default.removeItem(at: share.folder.appending(path: name))
        }
        return PendingShare(folder: share.folder, record: record)
    }

    /// Imports a file share one unit at a time, as the library's import makes them: each PDF, Markdown or Word file
    /// alone, in order, then the images together (one notebook). Each unit that made something comes off the share at
    /// once (`markImported`). Returns what was made and whether nothing is left to import (a unit that made nothing
    /// stays for the next try). Runs on the caller's actor; the file work per unit is a small record rewrite.
    public func importFiles<Made>(of share: PendingShare, isImage: (URL) -> Bool,
                                  isolation: isolated (any Actor)? = #isolation,
                                  importing: ([URL]) async -> [Made]) async -> (made: [Made], done: Bool) {
        let files = share.files
        let images = files.filter(isImage)
        let units = files.filter { !isImage($0) }.map { [$0] } + (images.isEmpty ? [] : [images])
        var current = share
        var made: [Made] = []
        var left = units.count
        for unit in units {
            let items = await importing(unit)
            guard !items.isEmpty else { continue }
            made += items
            left -= 1
            current = markImported(unit.map(\.lastPathComponent), in: current)
        }
        return (made, left == 0)
    }

    /// After the app tried to import `share`: one that is `done` (everything in it is in the library), or whose record
    /// cannot be read, goes. One with something left (a file whose import failed) stays for the next activation and
    /// goes after `maxAttempts` tries (counted only while the counter can be written: on a full disk it stays), so a
    /// share is never lost to one failed write and the inbox does not keep a share that can never import.
    @discardableResult
    public func finish(_ share: PendingShare, done: Bool) -> Outcome {
        let counter = share.folder.appending(path: Self.attemptsName)
        let before = Self.read(counter, max: 64).flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        let attempt = before + 1
        guard !done, share.record != nil, attempt < Self.maxAttempts else {
            remove(share)
            return .removed
        }
        // A counter that cannot be written (a full disk) keeps the share: it is tried again while the disk is full,
        // rather than lost on the first failed write.
        try? Data(String(attempt).utf8).write(to: counter, options: .atomic)
        return .kept(attempt: attempt)
    }

    /// Deletes `.partial` folders older than `age` (an extension that was killed mid-share).
    public func removeAbandonedDrafts(olderThan age: TimeInterval = 24 * 3600, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where (name as NSString).pathExtension == Self.partialExtension {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            let made = (try? fm.attributesOfItem(atPath: folder.path)[.creationDate] as? Date) ?? .distantPast
            if now.timeIntervalSince(made) > age { try? fm.removeItem(at: folder) }
        }
    }

    // MARK: Destinations

    /// The library's folders (relative paths), written by the app for the sheet's list.
    public func writeFolders(_ folders: [String]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        try data.write(to: root.appending(path: "folders.json"), options: .atomic)
    }

    public func folders() -> [String] {
        guard let data = Self.read(root.appending(path: "folders.json"), max: 4 << 20),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list.filter(ShareRecord.isSafeFolder)
    }

    /// The destination the sheet used last ("" is the library's top level).
    public var lastFolder: String? {
        guard let data = Self.read(root.appending(path: "last-folder.json"), max: 64 << 10),
              let folder = try? JSONDecoder().decode(String.self, from: data), ShareRecord.isSafeFolder(folder) else { return nil }
        return folder
    }

    public func setLastFolder(_ folder: String) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(folder).write(to: root.appending(path: "last-folder.json"), options: .atomic)
    }

    /// The library's Markdown notes for the sheet's "Add to" list (text and links), written by the app, most recently
    /// changed first. At most `maxNoteChoices`.
    public func writeNotes(_ notes: [ShareNoteChoice]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Array(notes.prefix(Self.maxNoteChoices)))
        try data.write(to: root.appending(path: "notes.json"), options: .atomic)
    }

    public static let maxNoteChoices = 200

    public func notes() -> [ShareNoteChoice] {
        guard let data = Self.read(root.appending(path: "notes.json"), max: 4 << 20),
              let list = try? JSONDecoder().decode([ShareNoteChoice].self, from: data) else { return [] }
        return list.filter(\.isPickable)
    }

    /// The note the sheet added text to last; nil for "New Note" (or never).
    public var lastNote: String? {
        guard let data = Self.read(root.appending(path: "last-note.json"), max: 64 << 10),
              let path = try? JSONDecoder().decode(String.self, from: data) else { return nil }
        return ShareRecord(appendTo: path).appendTarget
    }

    public func setLastNote(_ path: String?) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(path ?? "").write(to: root.appending(path: "last-note.json"), options: .atomic)
    }

    // MARK: Private

    static func readRecord(in folder: URL) -> ShareRecord? {
        guard let data = read(folder.appending(path: recordName), max: ShareLimits.maxRecordBytes),
              let record = try? JSONDecoder.share.decode(ShareRecord.self, from: data),
              record.version <= ShareRecord.currentVersion else { return nil }
        return record
    }

    /// A regular file's bytes, at most `max`; nil for links, folders and anything larger.
    static func read(_ url: URL, max: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? .max) <= max else { return nil }
        return try? Data(contentsOf: url)
    }

    static func isPlainDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}

/// One Markdown note in the sheet's "Add to" list.
public struct ShareNoteChoice: Codable, Sendable, Equatable, Hashable {
    /// Library path (`Reading/Links.md`).
    public var path: String
    /// The name the library shows (`Links`).
    public var title: String

    public init(path: String, title: String) {
        self.path = path
        self.title = title
    }

    /// A path the share sheet, Append to Note and Open Note accept (`ShareRecord.appendTarget`): a `.md` file inside
    /// the library, no hidden or `..` parts. Lists offer only these, so nothing is offered that then fails to resolve.
    public var isPickable: Bool { ShareRecord(appendTo: path).appendTarget != nil }

    /// The folder it is in, for the list (`Reading`); empty at the top level.
    public var folder: String { (path as NSString).deletingLastPathComponent }
}

/// A finished share, as the app finds it.
public struct PendingShare: Sendable {
    public let folder: URL
    /// Nil when `share.json` is missing, too large or unreadable.
    public let record: ShareRecord?

    /// The share's files that are really inside its folder, as regular files, in the record's order.
    public var files: [URL] {
        guard let record else { return [] }
        return record.files.compactMap { name in
            guard ShareRecord.isSafeFileName(name) else { return nil }
            let url = folder.appending(path: name)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return url
        }
    }
}

/// `share.json`.
public struct ShareRecord: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var created: Date
    /// The title typed in the sheet; empty for "use the suggestion".
    public var title: String
    /// Text shared (selected text on a page, a note): becomes paragraphs of a text document.
    public var text: String?
    /// A web link (http or https).
    public var url: String?
    /// The link's page title, when the source app gave one.
    public var urlTitle: String?
    /// File names inside the share folder: PDFs, images, Markdown and Word files, in the order shared.
    public var files: [String]
    /// Destination folder, relative to the library ("" for the top level). Files only: text and links go to
    /// Markdown notes (`appendTo`, else a new note in the Inbox folder).
    public var folder: String
    /// Text and links: the Markdown note (library path, `.md`) they are added to; nil for a new note in
    /// the library's Inbox folder. Absent from older records, which read as nil.
    public var appendTo: String?
    /// Text and links: the line typed in the sheet, added above what was shared.
    public var line: String?

    public init(version: Int = ShareRecord.currentVersion, created: Date = Date(), title: String = "", text: String? = nil,
                url: String? = nil, urlTitle: String? = nil, files: [String] = [], folder: String = "",
                appendTo: String? = nil, line: String? = nil) {
        self.version = version
        self.created = created
        self.title = title
        self.text = text
        self.url = url
        self.urlTitle = urlTitle
        self.files = files
        self.folder = folder
        self.appendTo = appendTo
        self.line = line
    }

    /// `appendTo` when it is a safe library path to a Markdown note (`.md`), else nil (a new note).
    public var appendTarget: String? {
        guard let path = appendTo, !path.isEmpty, Self.isSafeFolder(path),
              (path as NSString).pathExtension.lowercased() == "md" else { return nil }
        return path
    }

    /// Text and a link as Markdown, for a note: the typed line, the shared text as it came (not escaped: shared text
    /// is often Markdown already, and a note is plain text either way), then the link as `[page title](address)` (the
    /// address alone in angle brackets without a title, nothing when the text already holds it). Parts are separated
    /// by an empty line; no trailing newline.
    public var markdown: String {
        var parts: [String] = []
        // One line, runs of spaces and line breaks as one space.
        let typed = (line ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        if !typed.isEmpty { parts.append(typed) }
        let body = (text ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { parts.append(body) }
        // A link the shared text already holds (some apps share "title address" and the address) is not repeated.
        if let link = webURL, !body.contains(link.absoluteString) {
            let address = link.absoluteString
            // `<...>` keeps spaces and parentheses inside the destination; a parsed URL never holds `<` or `>`.
            let destination = address.contains(where: { " ()".contains($0) }) ? "<\(address)>" : address
            let shown = Self.oneLine(urlTitle ?? "")
            parts.append(shown.isEmpty ? "<\(address)>" : "[\(Self.escapeLinkText(shown))](\(destination))")
        }
        // A NUL would make the note unreadable as text.
        return parts.joined(separator: "\n\n").replacingOccurrences(of: "\0", with: "")
    }

    /// Link text with the characters that would end or nest it escaped.
    static func escapeLinkText(_ s: String) -> String {
        var out = ""
        for c in s {
            if "\\[]".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    /// The link as a URL, only for http and https.
    public var webURL: URL? {
        guard let url, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https", parsed.host != nil else { return nil }
        return parsed
    }

    /// True when the share becomes a text document (text or a link, no files).
    public var isText: Bool { files.isEmpty && (webURL != nil || !(text ?? "").isEmpty) }

    /// The name the new item gets: the typed title, else the page title, else the text's first line, else the
    /// link's host, else "Shared Note".
    public var resolvedTitle: String {
        for candidate in [title, urlTitle ?? ""] {
            let clean = Self.oneLine(candidate)
            if !clean.isEmpty { return clean }
        }
        if let first = (text ?? "").split(whereSeparator: \.isNewline).lazy.map({ Self.oneLine(String($0)) })
            .first(where: { !$0.isEmpty }) {
            return first.count > ShareLimits.maxSuggestedTitle
                ? String(first.prefix(ShareLimits.maxSuggestedTitle)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
                : first
        }
        if let host = webURL?.host() { return host }
        return "Shared Note"
    }

    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A plain name inside the share folder: no separators, not hidden, not "." or "..".
    static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && !name.hasPrefix(".") && name.utf8.count <= 255
    }

    /// A relative library path: no leading slash, no "." or ".." parts, no hidden parts.
    static func isSafeFolder(_ path: String) -> Bool {
        if path.isEmpty { return true }
        guard !path.hasPrefix("/"), path.utf8.count <= 1024 else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }
}

/// A share being written. Not thread-safe: the extension calls it from the main actor.
public final class ShareDraft: @unchecked Sendable {
    public let id: UUID
    public let folder: URL
    let inboxRoot: URL
    public private(set) var files: [String] = []
    public private(set) var bytes: UInt64 = 0

    init(id: UUID, folder: URL, inboxRoot: URL) {
        self.id = id
        self.folder = folder
        self.inboxRoot = inboxRoot
    }

    /// Copies one file the system handed over into the share, under a free name made from `name`. Refuses a file over
    /// its kind's limit or one that would take the share past `ShareLimits.maxShareBytes`.
    @discardableResult
    public func addFile(copying source: URL, name: String, kind: ShareFileKind) throws -> String {
        guard files.count < ShareLimits.maxFiles else { throw ShareError.tooMany }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw ShareError.unsupported(name) }
        let size = UInt64(max(0, values.fileSize ?? 0))
        guard size <= kind.maxBytes else { throw ShareError.tooLarge(name) }
        guard bytes + size <= ShareLimits.maxShareBytes else { throw ShareError.tooLarge(name) }
        let fileName = ShareNames.unique(ShareNames.fileName(name, ext: source.pathExtension), taken: Set(files))
        try FileManager.default.copyItem(at: source, to: folder.appending(path: fileName))
        files.append(fileName)
        bytes += size
        return fileName
    }

    /// Renames the first file (the item's name comes from it: a PDF, a document, the first of several images) after
    /// `title`. No effect without files or with an empty title.
    public func nameFirstFile(_ title: String) throws {
        let clean = ShareRecord.oneLine(title)
        guard let first = files.first, !clean.isEmpty else { return }
        let ext = (first as NSString).pathExtension
        let renamed = ShareNames.unique(ShareNames.fileName(clean, ext: ext), taken: Set(files.dropFirst()))
        guard renamed != first else { return }
        try FileManager.default.moveItem(at: folder.appending(path: first), to: folder.appending(path: renamed))
        files[0] = renamed
    }

    /// Writes `share.json` (with this draft's files) and renames the folder to `<uuid>.share`, so the app sees the
    /// share whole or not at all.
    public func commit(_ record: ShareRecord) throws {
        var record = record
        record.files = files
        if let text = record.text, text.utf8.count > ShareLimits.maxTextBytes { throw ShareError.tooLarge("text") }
        guard ShareRecord.isSafeFolder(record.folder) else { record.folder = ""; return try commit(record) }
        let data = try JSONEncoder.share.encode(record)
        try data.write(to: folder.appending(path: ShareInbox.recordName), options: .atomic)
        let done = inboxRoot.appending(path: "\(id.uuidString).\(ShareInbox.shareExtension)", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: done)
    }

    public func discard() {
        try? FileManager.default.removeItem(at: folder)
    }
}

public enum ShareError: Error, Equatable, Sendable {
    case tooLarge(String)
    case tooMany
    case unsupported(String)
    /// Nothing the share sheet handed over is something Betternotes takes.
    case nothingToAdd

    /// One line for the sheet.
    public var message: String {
        switch self {
        case .tooLarge(let name) where name == "text": "This text is too long to add."
        case .tooLarge(let name): "\u{201C}\(name)\u{201D} is too large to add."
        case .tooMany: "Betternotes adds at most \(ShareLimits.maxFiles) files at a time."
        case .unsupported(let name): "Betternotes can\u{2019}t add \u{201C}\(name)\u{201D}."
        case .nothingToAdd: "Betternotes can\u{2019}t add this item."
        }
    }
}

/// File names for copies: no separators or control characters, not hidden, not too long.
enum ShareNames {
    static func fileName(_ name: String, ext: String) -> String {
        var base = (name as NSString).deletingPathExtension
        if (name as NSString).pathExtension.lowercased() != ext.lowercased() { base = name }
        base = String(base.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || "/\\:".unicodeScalars.contains($0) ? "-" : Character($0) })
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "Shared" }
        if base.count > 120 { base = String(base.prefix(120)) }
        // APFS takes 255 UTF-16 units of the decomposed name: a Korean syllable is three, so 120 of them do not fit.
        if diskLength(base) > 200 {
            var cut = "", length = 0
            for c in base {
                let n = diskLength(String(c))
                guard length + n <= 200 else { break }
                cut.append(c)
                length += n
            }
            base = cut.isEmpty ? "Shared" : cut
        }
        let cleanExt = ext.lowercased().filter { $0.isLetter || $0.isNumber }
        return cleanExt.isEmpty ? base : "\(base).\(cleanExt)"
    }

    /// A name's length as APFS counts it.
    static func diskLength(_ name: String) -> Int {
        name.decomposedStringWithCanonicalMapping.utf16.count
    }

    static func unique(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var i = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            if !taken.contains(candidate) { return candidate }
            i += 1
        }
    }
}

extension JSONEncoder {
    static var share: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var share: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// "A share was saved": a Darwin notification the extension posts after `commit`, so a Betternotes that is already
/// active (an iPad with Betternotes beside the source app) imports at once instead of at its next activation.
public enum ShareSavedSignal {
    public static let name = "com.matyasrathonyi.nib.share.saved"

    public static func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }

    /// Calls `handler` on the main queue for each post until the process ends. One observer per process.
    public static func observe(_ handler: @escaping @Sendable () -> Void) {
        Box.handler = handler
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { ShareSavedSignal.Box.handler?() }
        }, name as CFString, nil, .deliverImmediately)
    }

    private enum Box {
        nonisolated(unsafe) static var handler: (@Sendable () -> Void)?
    }
}
