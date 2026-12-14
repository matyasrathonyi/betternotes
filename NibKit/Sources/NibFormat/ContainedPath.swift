import Foundation

/// Paths read from files (a package's manifest, recording list, picture and paper references, a share record, a
/// backup or a link) are joined to a folder before Nib reads, writes, moves or deletes there. A damaged or hand-made
/// file can name `../Other.nib` or `/private/var/...`, and a package that arrives as a folder can hold a symlink that
/// leads out of it. These checks keep every such path inside its folder.
///
/// The check follows the symlinks that exist when it runs. A symlink made between the check and the use is not
/// caught; nothing in the app container makes symlinks, so that needs another process writing into the container.
public enum ContainedPath {
    /// Thrown when a stored entry names a path that leads out of its folder. The list that holds the entry (pages,
    /// recordings, objects) drops or keeps it as an unknown item, so one bad entry never costs the rest.
    public struct Outside: Error, Equatable, Sendable {
        public let path: String
        public init(_ path: String) { self.path = path }
    }

    /// Decodes a list whose entries throw `Outside` for a path out of the package: those entries are left out, any
    /// other error still fails the whole list.
    public struct Entry<Value: Decodable>: Decodable {
        public let value: Value?
        public init(from decoder: any Decoder) throws {
            do { value = try Value(from: decoder) } catch is Outside { value = nil }
        }
    }

    /// Whether `path` has the shape of a path inside a folder: not empty, not absolute, no `..` part and no NUL.
    /// Names with spaces, dots (`.hidden`, `a..b`), any Unicode, and any depth are fine.
    public static func isRelative(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: true).contains("..")
    }

    /// Whether `name` is a single path part: `isRelative`, no `/`, and not `.`.
    public static func isName(_ name: String) -> Bool {
        isRelative(name) && !name.contains("/") && name != "."
    }

    /// `folder` joined with `path`, or nil when `path` is not `isRelative` or the result does not stay inside
    /// `folder` once symlinks are followed (`isInside`).
    public static func url(_ path: String, in folder: URL) -> URL? {
        guard isRelative(path) else { return nil }
        let url = folder.appending(path: path)
        return isInside(url, folder) ? url : nil
    }

    /// Whether `url` lies inside `folder` (not `folder` itself), with every symlink on the way that exists now
    /// followed. Parts that do not exist yet are compared by name. A symlink that leads nowhere counts as outside.
    public static func isInside(_ url: URL, _ folder: URL) -> Bool {
        guard let base = resolved(folder.standardizedFileURL.path),
              let path = resolved(url.standardizedFileURL.path) else { return false }
        // Compared byte for byte: `String.hasPrefix` treats NFC and NFD spellings as equal, which two folders on a
        // volume that keeps them apart are not.
        let prefix = Array((base == "/" ? "/" : base + "/").utf8)
        let bytes = Array(path.utf8)
        return bytes.count > prefix.count && bytes.starts(with: prefix)
    }

    /// Removes every symlink inside `folder` (the links themselves, never what they lead to), at any depth, and
    /// returns how many it removed. Nib never makes symlinks in its packages, so a package copied in from outside
    /// (an import, a restore, a duplicate) loses only links someone else put there.
    @discardableResult
    public static func removeSymlinks(in folder: URL) throws -> Int {
        let fm = FileManager.default
        guard let items = fm.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                        options: [], errorHandler: { _, _ in true }) else { return 0 }
        var links: [URL] = []
        for case let url as URL in items
        where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            links.append(url)
        }
        for link in links { try fm.removeItem(at: link) }
        return links.count
    }

    /// The first symlink inside `folder` (relative path), at any depth, or nil when it holds none. Nib never makes
    /// symlinks in its packages: one found there was put by someone else and could lead reads and writes out.
    public static func firstSymlink(in folder: URL) -> String? {
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                         options: [], errorHandler: { _, _ in true }) else { return nil }
        let base = folder.standardizedFileURL.path.count + 1
        for case let url as URL in items
        where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            return String(url.standardizedFileURL.path.dropFirst(base))
        }
        return nil
    }

    /// `path` with its longest existing start replaced by the real path (`realpath`), the rest appended as written;
    /// nil when a part of the rest is `..` or the existing start is a symlink that leads nowhere.
    static func resolved(_ path: String) -> String? {
        var head = path
        var tail: [Substring] = []
        var info = stat()
        while lstat(head, &info) != 0 {
            guard errno == ENOENT || errno == ENOTDIR else { return nil }
            let url = URL(filePath: head)
            let parent = url.deletingLastPathComponent().path(percentEncoded: false)
            let trimmed = parent.count > 1 && parent.hasSuffix("/") ? String(parent.dropLast()) : parent
            guard trimmed != head, !trimmed.isEmpty else { return nil }
            tail.insert(Substring(url.lastPathComponent), at: 0)
            head = trimmed
        }
        guard !tail.contains(".."), let real = realpath(head, nil) else { return nil }
        defer { free(real) }
        var out = String(cString: real)
        for part in tail where !part.isEmpty && part != "." {
            out += (out.hasSuffix("/") ? "" : "/") + part
        }
        return out
    }
}
