import Foundation
import NibMarkdown

/// One file found under a vault root.
public struct VaultFile: Hashable, Sendable {
    public var path: String
    public var isNote: Bool
    public var stamp: VaultStamp?
    /// An iCloud placeholder (`.name.icloud`): listed by name, not read.
    public var placeholder: Bool
}

/// Lists and reads a vault's files. Never writes inside the vault; never follows a symbolic link (one could leave
/// the vault); skips dot files and folders (`.obsidian`, `.trash`, `.git`) and notebook packages.
public enum VaultScanner {
    public static let packageExtensions: Set<String> = ["nibnote"]

    public static func list(root: URL) -> [VaultFile] {
        var out: [VaultFile] = []
        walk(root, relative: "", into: &out)
        return out
    }

    private static func walk(_ folder: URL, relative: String, into out: inout [VaultFile]) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names.sorted() {
            if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
                let real = String(name.dropFirst().dropLast(7))
                guard !real.hasPrefix(".") else { continue }
                out.append(VaultFile(path: VaultPath.join(relative, real), isNote: VaultPath.isNote(real), stamp: nil,
                                     placeholder: true))
                continue
            }
            guard !name.hasPrefix(".") else { continue }
            let url = folder.appending(path: name)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let type = attrs[.type] as? FileAttributeType else { continue }
            let rel = VaultPath.join(relative, name)
            if type == .typeDirectory {
                if packageExtensions.contains((name as NSString).pathExtension.lowercased()) { continue }
                walk(url, relative: rel, into: &out)
            } else if type == .typeRegular {
                let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
                let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
                out.append(VaultFile(path: rel, isNote: VaultPath.isNote(name),
                                     stamp: VaultStamp(size: size, modified: modified), placeholder: false))
            }
            // Symbolic links and other types are skipped.
        }
    }

    /// A note's record from its file. nil when it cannot be read; not UTF-8 text gives a record without links.
    public static func read(_ file: VaultFile, root: URL) -> VaultNote? {
        if file.placeholder { return VaultNote(path: file.path, unread: true) }
        let url = root.appending(path: file.path, directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let text = MarkdownFileText(data: data) else { return VaultNote(path: file.path, stamp: file.stamp) }
        return VaultNote(path: file.path, text: text.text, stamp: file.stamp)
    }

    /// Builds the index of `root`, reading only notes whose stamp differs from `cached`. Returns the index and how
    /// many notes were read.
    public static func build(root: URL, cached: [VaultNote] = []) -> (index: VaultIndex, read: Int) {
        let files = list(root: root)
        var known: [String: VaultNote] = [:]
        for n in cached { known[n.path] = n }
        var notes: [VaultNote] = []
        var attachments: [String] = []
        var read = 0
        for f in files {
            guard f.isNote else { attachments.append(f.path); continue }
            if let c = known[f.path], let s = f.stamp, c.stamp == s, !c.unread {
                notes.append(c)
                continue
            }
            if let n = Self.read(f, root: root) {
                notes.append(n)
                if !f.placeholder { read += 1 }
            }
        }
        return (VaultIndex(notes: notes, attachments: attachments), read)
    }
}

/// The index's records kept between launches, outside the vault (the app's support folder). A cache: when it is
/// missing or unreadable the vault is read again.
public struct VaultCache: Sendable {
    public let file: URL

    struct Stored: Codable {
        var version: Int
        var notes: [VaultNote]
    }

    static let version = 1

    /// `key` names the vault ("library", or the opened folder's bookmark id).
    public init(support: URL, key: String) {
        var h: UInt64 = 0xcbf29ce484222325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        file = support.appending(path: "VaultIndex", directoryHint: .isDirectory)
            .appending(path: String(format: "%016llx.plist", h), directoryHint: .notDirectory)
    }

    public func load() -> [VaultNote] {
        guard let data = try? Data(contentsOf: file),
              let s = try? PropertyListDecoder().decode(Stored.self, from: data), s.version == Self.version else { return [] }
        return s.notes
    }

    public func store(_ index: VaultIndex) {
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        guard let data = try? enc.encode(Stored(version: Self.version, notes: Array(index.notes.values))) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    public func remove() { try? FileManager.default.removeItem(at: file) }
}
