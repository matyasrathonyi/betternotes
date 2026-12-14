import CryptoKit
import Foundation
import NibFormat
import Synchronization

public enum StoreError: Error, Equatable, Sendable {
    case emptyWrite(String)
    case sizeMismatch(String, expected: Int, actual: Int)
    case readOnly(ReadOnlyReason?)
    case closed
    /// `close()` has begun: no new edits are accepted.
    case closing
    /// The package folder is not at its URL any more (moved or deleted). Nothing is written there.
    case packageMissing(String)
    case pageNotFound(PageID)
    /// The page was never read in this session, so it may not be written.
    case pageNotLoaded(PageID)
    /// The page's ink has not downloaded (placeholder, or `inked` with no file).
    case pageNotDownloaded(PageID)
    case pageUnreadable(PageID)
    /// The page's objects file is empty or not valid JSON (kept in Quarantine, never written).
    case objectsUnreadable(PageID)
    /// A page with this id is already in the notebook (or still being removed).
    case pageExists(PageID)
    /// The page is not writable in its current state (downloading, unreadable, newer ink).
    case pageReadOnly(PageID)
    case contentVersionTooNew(Int)
    case notDownloaded(String)
    case notAPackage(String)
    case manifestUnreadable(String)
    case nameTaken(String)
    case gatherPending
    case outsideLibrary(String)
    /// A path read from a package's own files (or another stored file) leads out of its folder: `..`, an absolute
    /// path or a symlink out (`ContainedPath`). Nothing is read, written, moved or removed there.
    case outsidePackage(String)
    case invalidMove(String)
    case coordinationTimedOut
    case coordinationFailed(String)
    case faultInjected(String)
    /// The file is not a PDF, or has no pages.
    case invalidPDF(String)
    /// The PDF needs a password to open.
    case pdfLocked(String)
    /// Not enough free space for the write: bytes free on the volume and bytes the
    /// write needs, including `FreeSpace.reserve`.
    case storageFull(available: Int64, needed: Int64)
}

/// `folder` joined with `path`, a path read from a file; `StoreError.outsidePackage` when it would lead out of
/// `folder` (`ContainedPath.url`).
func containedFile(_ path: String, in folder: URL) throws -> URL {
    guard let url = ContainedPath.url(path, in: folder) else { throw StoreError.outsidePackage(path) }
    return url
}

/// Atomic write that refuses empty payloads and verifies the size afterwards.
func writeChecked(_ data: Data, to url: URL) throws {
    guard !data.isEmpty else { throw StoreError.emptyWrite(url.lastPathComponent) }
    try data.write(to: url, options: .atomic)
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
    guard size == data.count else {
        throw StoreError.sizeMismatch(url.lastPathComponent, expected: data.count, actual: size)
    }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Eight random lowercase hex digits, for conflict and trash names.
func randomHex8() -> String {
    String(format: "%08x", UInt32.random(in: .min ... .max))
}

/// Test hook: fails the Nth file write (1-based) and every write after it, to simulate a crash.
public final class FaultInjector: Sendable {
    private let state: Mutex<(seen: Int, failFrom: Int)>
    /// Every clone attempt fails, so copies take the byte-write fallback.
    let failsClones: Bool

    public init(failFromWrite n: Int, failClones: Bool = false) {
        state = Mutex((0, n))
        failsClones = failClones
    }

    public var writesSeen: Int { state.withLock { $0.seen } }

    /// Stops failing (the "app" restarted).
    public func disarm() { state.withLock { $0.failFrom = .max } }

    func beforeWrite(_ url: URL) throws {
        let fail = state.withLock { s -> Bool in
            s.seen += 1
            return s.seen >= s.failFrom
        }
        if fail { throw StoreError.faultInjected(url.lastPathComponent) }
    }
}

/// iCloud placeholders: a not-downloaded `name` shows up as `.name.icloud`.
enum Placeholder {
    static func realName(_ fileName: String) -> String? {
        guard fileName.hasPrefix("."), fileName.hasSuffix(".icloud"), fileName.count > ".x.icloud".count - 1 else { return nil }
        return String(fileName.dropFirst().dropLast(".icloud".count))
    }

    static func name(for fileName: String) -> String { ".\(fileName).icloud" }

    /// Real names of a directory listing, with placeholders mapped back. Hidden files are skipped.
    static func listing(_ names: [String]) -> (present: [String], placeholders: [String]) {
        var present: [String] = []
        var placeholders: [String] = []
        for n in names {
            if let real = realName(n) { placeholders.append(real) }
            else if !n.hasPrefix(".") { present.append(n) }
        }
        return (present, placeholders)
    }
}

/// `yyyyMMdd-HHmmss` in UTC.
enum Stamp {
    static func string(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02d-%02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    /// Nil for any other name. Only ASCII digits count (`isNumber` also took other numerals, which
    /// `Int` does not parse, and the unwrap trapped).
    static func date(_ s: Substring) -> Date? {
        guard s.count == 15 else { return nil }
        let digits = s.replacingOccurrences(of: "-", with: "")
        guard digits.count == 14, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        func n(_ from: Int, _ len: Int) -> Int? {
            let start = digits.index(digits.startIndex, offsetBy: from)
            return Int(digits[start..<digits.index(start, offsetBy: len)])
        }
        guard let year = n(0, 4), let month = n(4, 2), let day = n(6, 2), let hour = n(8, 2), let minute = n(10, 2),
              let second = n(12, 2) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }
}

/// A URL in `folder` named `stem` + `ext` that does not exist yet: `stem`, `stem 2`, `stem 3`, ...
func uniqueURL(in folder: URL, stem: String, ext: String?, separator: String = " ") -> URL {
    let fm = FileManager.default
    func make(_ s: String) -> URL {
        folder.appending(path: ext.map { "\(s).\($0)" } ?? s)
    }
    var candidate = make(stem)
    var n = 2
    while fm.fileExists(atPath: candidate.path)
            || fm.fileExists(atPath: folder.appending(path: Placeholder.name(for: candidate.lastPathComponent)).path) {
        candidate = make("\(stem)\(separator)\(n)")
        n += 1
    }
    return candidate
}

/// Sum of file sizes under a directory.
func directorySize(_ url: URL) -> Int64 {
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
    var total: Int64 = 0
    for case let file as URL in e {
        total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return total
}

/// Path of `url` relative to `base`, or nil if it is not inside. Resolves symlinks (`/var` vs `/private/var`).
func relativePath(of url: URL, in base: URL) -> String? {
    let a = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    let b = base.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    guard a.count > b.count, Array(a.prefix(b.count)) == b else { return nil }
    return a.dropFirst(b.count).joined(separator: "/")
}

/// `relativePath(of:in:)` for many URLs under one base: the base is resolved once and each URL is matched by its
/// path alone, with no file system call per URL. The iCloud listing runs on main for every metadata batch (every
/// second while anything uploads); resolving each notebook's path there was a 446 ms hang measured on
/// device (`stat` under `standardizedFileURL`). A leading `/private` is dropped from both sides, which is
/// the link that resolving removes on Apple systems (`/var`, `/tmp`, `/etc`).
struct PathPrefix {
    let base: [String]

    init(_ base: URL) {
        self.base = PathPrefix.lexical(base.standardizedFileURL.resolvingSymlinksInPath().pathComponents)
    }

    func relativePath(of url: URL) -> String? {
        let a = PathPrefix.lexical(url.pathComponents)
        guard a.count > base.count, Array(a.prefix(base.count)) == base else { return nil }
        return a.dropFirst(base.count).joined(separator: "/")
    }

    static func lexical(_ parts: [String]) -> [String] {
        var out: [String] = []
        for p in parts {
            switch p {
            case "", ".": continue
            case "..": if out.count > 1 { out.removeLast() }
            default: out.append(p)
            }
        }
        if out.count > 2, out[0] == "/", out[1] == "private", ["var", "tmp", "etc"].contains(out[2]) {
            out.remove(at: 1)
        }
        return out
    }
}

/// True when both URLs name the same path after resolving symlinks.
func samePath(_ a: URL, _ b: URL) -> Bool {
    a.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        == b.standardizedFileURL.resolvingSymlinksInPath().pathComponents
}

/// Per-page ink checksums (FORMAT.md section 2 `inkSHA256`).
public enum PageChecksum {
    /// Lowercase hex SHA-256, the form stored in the manifest.
    public static func sha256(_ data: Data) -> String { sha256Hex(data) }

    /// True when the manifest names a checksum and the file's differs. No checksum (older writers,
    /// pages never written) is never a mismatch.
    public static func isMismatch(expected: String?, actual: String) -> Bool {
        guard let expected = expected?.lowercased(), !expected.isEmpty else { return false }
        return expected != actual.lowercased()
    }
}

/// Free-space checks before imports and snapshots. Nib refuses the import or skips
/// the snapshot before saves start to fail, and says how much space is free.
public enum FreeSpace {
    /// Space left for the system and for saving ink after an import: 100 MB.
    public static let reserve: Int64 = 100 * 1_048_576

    /// Tests: pretend the volume has this many bytes free, for the task that sets it (and the calls it
    /// makes), so tests running in parallel never see each other's numbers.
    @TaskLocal public static var simulatedAvailable: Int64?

    /// Bytes available on the volume of `url` for important writes (what iOS can free counts too).
    public static func available(at url: URL) -> Int64? {
        if let simulated = simulatedAvailable { return simulated }
        var probe = url
        // The file may not exist yet: ask about its nearest existing folder.
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Throws `storageFull` when `bytes` plus `reserve` do not fit. Unknown free space never blocks.
    public static func check(_ bytes: Int64, at url: URL) throws {
        let needed = max(0, bytes) + reserve
        guard let free = available(at: url), free < needed else { return }
        throw StoreError.storageFull(available: free, needed: needed)
    }

    /// "1.2 GB" style text for messages.
    public static func describe(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}
