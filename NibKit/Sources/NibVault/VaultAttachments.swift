import Foundation

/// Where new attachments go and how a note links to them, as Obsidian decides it: Settings > Files and links, kept in
/// the vault's `.obsidian/app.json` (`attachmentFolderPath`, `useMarkdownLinks`, `newLinkFormat`). A vault without the
/// file (the library, a plain folder) gets Obsidian's defaults. The file is only read, never written.
public struct VaultAttachmentSettings: Equatable, Sendable {
    public enum Location: Equatable, Sendable {
        /// `/`: the vault's root folder (Obsidian's default).
        case vaultRoot
        /// A folder from the root (`Attachments`).
        case folder(String)
        /// `./`: the note's own folder.
        case besideNote
        /// `./name`: a folder of that name inside the note's folder.
        case subfolder(String)
    }

    public enum LinkFormat: String, Sendable {
        /// "Shortest path when possible": the name when that finds the file, else the path from the root.
        case shortest
        /// "Relative path to file": from the note's folder.
        case relative
        /// "Absolute path in vault": from the root.
        case absolute
    }

    public var location: Location
    public var useMarkdownLinks: Bool
    public var linkFormat: LinkFormat

    public init(location: Location = .vaultRoot, useMarkdownLinks: Bool = false, linkFormat: LinkFormat = .shortest) {
        self.location = location
        self.useMarkdownLinks = useMarkdownLinks
        self.linkFormat = linkFormat
    }

    /// Obsidian's defaults: the vault folder, wikilinks, shortest path.
    public static let obsidianDefault = VaultAttachmentSettings()

    /// The settings in `app.json`'s data; the defaults for anything missing or unreadable.
    public static func read(json data: Data?) -> VaultAttachmentSettings {
        var s = VaultAttachmentSettings()
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return s }
        if let path = obj["attachmentFolderPath"] as? String { s.location = location(path) }
        if let md = obj["useMarkdownLinks"] as? Bool { s.useMarkdownLinks = md }
        if let f = obj["newLinkFormat"] as? String, let format = LinkFormat(rawValue: f) { s.linkFormat = format }
        return s
    }

    /// The settings of the vault at `root` (its `.obsidian/app.json`).
    public static func read(vaultRoot root: URL) -> VaultAttachmentSettings {
        read(json: try? Data(contentsOf: root.appending(path: ".obsidian/app.json", directoryHint: .notDirectory)))
    }

    /// `attachmentFolderPath` as Obsidian reads it.
    public static func location(_ raw: String) -> Location {
        let p = raw.trimmingCharacters(in: .whitespaces)
        if p.isEmpty || p == "/" { return .vaultRoot }
        if p == "." || p == "./" { return .besideNote }
        if p.hasPrefix("./") {
            let sub = String(p.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let n = VaultPath.normalize(sub), !n.isEmpty else { return .besideNote }
            return .subfolder(n)
        }
        let folder = p.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let n = VaultPath.normalize(folder), !n.isEmpty else { return .vaultRoot }
        return .folder(n)
    }

    /// The folder (from the root, `""` for the root) a new attachment of the note at `notePath` goes into.
    public func folder(forNote notePath: String) -> String {
        switch location {
        case .vaultRoot: ""
        case .folder(let f): f
        case .besideNote: VaultPath.folder(of: notePath)
        case .subfolder(let s): VaultPath.join(VaultPath.folder(of: notePath), s)
        }
    }
}

/// New attachments of a note: their names, the folder they go to, the embed text the note gets, and the write.
public enum VaultAttachments {
    /// Files drawn in place of an embed (images, audio, video, PDF); other embedded files show as a box with
    /// their name. (A dropped or pasted file of any type gets the `!` embed form.)
    public static let embeddableExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "bmp", "svg", "webp", "avif", "heic", "heif", "tif", "tiff",
        "mp3", "wav", "m4a", "3gp", "flac", "ogg", "oga", "opus", "webm", "mp4", "mkv", "mov", "ogv", "pdf",
    ]

    public static func isEmbeddable(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return !ext.isEmpty && embeddableExtensions.contains(ext)
    }

    /// `Pasted image 20261210153012`: the name pasted picture data gets, in local time.
    public static func pastedImageBase(_ date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }
        return "Pasted image \(String(format: "%04d", c.year ?? 0))\(two(c.month))\(two(c.day))\(two(c.hour))\(two(c.minute))\(two(c.second))"
    }

    /// A name a dropped or pasted file may take in the vault: `#`, `^` and `|` (which a link cannot hold) become
    /// spaces; so do `/`, the backslash, `:` and control characters (which a file
    /// name on the Mac or in iCloud cannot hold). Runs of spaces become one; an empty or dot-only stem becomes
    /// `Attachment`. The extension keeps its letters and digits.
    public static func cleanName(_ name: String) -> (base: String, ext: String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        var base = ext.isEmpty ? name : ns.deletingPathExtension
        let bad = Set("#^|/\\:")
        base = String(base.map { ch in ch.unicodeScalars.contains { $0.properties.generalCategory == .control } || bad.contains(ch) ? " " : ch })
        base = base.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "Attachment" }
        let cleanExt = String(ext.filter { $0.isLetter || $0.isNumber })
        return (base, cleanExt)
    }

    /// `base.ext`, else `base 1.ext`, `base 2.ext` ..., the first that `taken` refuses.
    /// `taken` compares as the file system does (case folded).
    public static func availableName(base: String, ext: String, taken: (String) -> Bool) -> String {
        func name(_ n: Int) -> String {
            let stem = n == 0 ? base : "\(base) \(n)"
            return ext.isEmpty ? stem : "\(stem).\(ext)"
        }
        var n = 0
        while taken(name(n)) { n += 1 }
        return name(n)
    }

    /// The text that embeds (`embed`, what a drop or paste writes for every file type) or links the file at `path` in
    /// the note at `source`, as Obsidian writes it with `settings`. `index` must already list the new file.
    public static func linkText(to path: String, from source: String, index: VaultIndex,
                                settings: VaultAttachmentSettings, embed: Bool = true) -> String {
        let bang = embed ? "!" : ""
        let target: String
        switch settings.linkFormat {
        case .shortest:
            let t = index.linkText(to: path, from: source)
            target = t.hasPrefix("/") && !settings.useMarkdownLinks ? String(t.dropFirst()) : t
        case .absolute:
            target = path
        case .relative:
            target = relativePath(from: VaultPath.folder(of: source), to: path)
        }
        if settings.useMarkdownLinks {
            let t = target.hasPrefix("/") ? String(target.dropFirst()) : target
            return "\(bang)[](\(encodeMarkdownDestination(t)))"
        }
        return "\(bang)[[\(target)]]"
    }

    /// `to` (from the root) seen from `folder` (from the root): `../` up to their common folder, then down.
    public static func relativePath(from folder: String, to path: String) -> String {
        let a = folder.split(separator: "/").map(String.init)
        let b = path.split(separator: "/").map(String.init)
        var k = 0
        while k < a.count, k < b.count - 1, VaultPath.fold(a[k]) == VaultPath.fold(b[k]) { k += 1 }
        let up = Array(repeating: "..", count: a.count - k)
        return (up + b[k...]).joined(separator: "/")
    }

    /// A Markdown link destination: spaces as `%20`, nothing else encoded, no angle brackets.
    public static func encodeMarkdownDestination(_ path: String) -> String {
        path.replacingOccurrences(of: " ", with: "%20")
    }

    /// Where the file of a new attachment named like `fileName` goes for the note at `notePath`: its path from the
    /// root, numbered (`availableName`) against the files already in that folder of `root`.
    public static func newPath(fileName: String, forNote notePath: String, settings: VaultAttachmentSettings,
                               root: URL) -> String {
        let folder = settings.folder(forNote: notePath)
        let dir = folder.isEmpty ? root : root.appending(path: folder, directoryHint: .isDirectory)
        let existing = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).map(foldedFileName))
        let (base, ext) = cleanName(fileName)
        let name = availableName(base: base, ext: ext) { existing.contains(foldedFileName($0)) }
        return VaultPath.join(folder, name)
    }

    /// A directory listing's name as the file system compares it (an iCloud placeholder `.name.icloud` counts as
    /// `name`).
    static func foldedFileName(_ raw: String) -> String {
        var n = raw
        if n.hasPrefix("."), n.hasSuffix(".icloud"), n.count > 8 { n = String(n.dropFirst().dropLast(7)) }
        return VaultPath.fold(n)
    }

    public enum StoreError: Error, Equatable {
        /// The folder for attachments is outside the vault or is a file.
        case badFolder(String)
        /// No free name after many tries (another writer keeps taking them).
        case noName(String)
    }

    /// Writes a new attachment into the vault at `root` and returns its path from the root. Never replaces a file:
    /// a name another writer took meanwhile moves on to the next number. Creates the folder when it is missing.
    /// `write` fills the file at the given URL (copy a picked file there, or write pasted data); it runs inside a
    /// coordinated write, so iCloud and other apps see one finished file.
    public static func store(fileName: String, forNote notePath: String, settings: VaultAttachmentSettings, root: URL,
                             write: (URL) throws -> Void) throws -> String {
        try store(fileName: fileName, forNote: notePath, settings: settings, root: root, write: write, beforeMove: nil)
    }

    /// `beforeMove`: tests put a file at the chosen name between the choice and the move (another app's write).
    static func store(fileName: String, forNote notePath: String, settings: VaultAttachmentSettings, root: URL,
                      write: (URL) throws -> Void, beforeMove: ((URL) -> Void)?) throws -> String {
        let folder = settings.folder(forNote: notePath)
        guard VaultPath.normalize(folder) == folder else { throw StoreError.badFolder(folder) }
        let fm = FileManager.default
        let dir = folder.isEmpty ? root : root.appending(path: folder, directoryHint: .isDirectory)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dir.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw StoreError.badFolder(folder) }
        } else {
            try coordinated(dir) { try fm.createDirectory(at: $0, withIntermediateDirectories: true) }
        }
        // The file is filled in a scratch folder on the same volume (never inside the vault, where iCloud would
        // upload a half-written file), then moved in under a name nobody holds.
        let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dir, create: true)
        defer { try? fm.removeItem(at: scratch) }
        let temp = scratch.appending(path: "attachment", directoryHint: .notDirectory)
        try write(temp)
        for _ in 0..<50 {
            let path = newPath(fileName: fileName, forNote: notePath, settings: settings, root: root)
            let url = root.appending(path: path, directoryHint: .notDirectory)
            var taken = false
            try coordinated(url) { u in
                beforeMove?(u)
                // An exclusive rename: it fails when anything holds the name, even a writer that does not coordinate
                // (Obsidian, Finder, a sync tool). An existing file is never replaced.
                guard renamex_np(temp.path, u.path, UInt32(RENAME_EXCL)) == 0 else {
                    let code = errno
                    if code == EEXIST { taken = true; return }
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
            }
            if !taken { return path }
        }
        throw StoreError.noName(fileName)
    }

    private static func coordinated(_ url: URL, _ body: (URL) throws -> Void) throws {
        var coordError: NSError?
        var bodyError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
            do { try body(u) } catch { bodyError = error }
        }
        if let coordError { throw coordError }
        if let bodyError { throw bodyError }
    }
}

extension VaultAttachments {
    /// The vault files (not notes) a note embeds or links, in the order the note names them, each once: what goes
    /// with the note when it is sent as a copy. Links that resolve nowhere are left out.
    public static func attachedFiles(of note: VaultNote, index: VaultIndex) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for link in note.links {
            guard let path = index.resolvePath(link.target, kind: link.kind, from: note.path),
                  !VaultPath.isNote(path), seen.insert(path).inserted else { continue }
            out.append(path)
        }
        return out
    }
}
