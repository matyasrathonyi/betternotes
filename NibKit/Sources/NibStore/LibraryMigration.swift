import CryptoKit
import Foundation
import NibFormat

/// Moving or copying a local library into iCloud Drive (always an
/// explicit migration, never automatic). Local data is never deleted: Move is a coordinated move
/// that is verified afterwards, Keep Both is a copy.
public enum LibraryMigration {
    public enum Mode: String, Sendable, Equatable {
        /// Notebooks leave the device-only library (coordinated moves, verified after).
        case move
        /// Notebooks are copied; the device-only library keeps its own copies.
        case copy
    }

    public struct Step: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case folder, notebook }
        public var kind: Kind
        /// Relative to the source library's Documents.
        public var source: String
        /// Relative to the destination library's Documents. Same as `source` unless the name was taken.
        public var destination: String
    }

    /// Pure plan. `local` is the local listing; `existing` holds every relative path already in the
    /// destination (folders and notebooks). Folders keep their path (an existing folder is merged
    /// into); a notebook whose name is taken in its destination folder gets ` 2`, ` 3`.
    public static func plan(local: [LibraryEntry], existing: Set<String>) -> [Step] {
        var taken = Set(existing.map { $0.lowercased() })
        var steps: [Step] = []
        let folders = local.filter { $0.kind == .folder }
            .sorted { ($0.relativePath.split(separator: "/").count, $0.relativePath) < ($1.relativePath.split(separator: "/").count, $1.relativePath) }
        for f in folders {
            steps.append(Step(kind: .folder, source: f.relativePath, destination: f.relativePath))
            taken.insert(f.relativePath.lowercased())
        }
        let ext = NibFormat.packageExtension
        for n in local.filter({ $0.kind == .notebook }).sorted(by: { $0.relativePath < $1.relativePath }) {
            let parent = n.parentPath
            let siblings = Set(taken.compactMap { path -> String? in
                let p = path.split(separator: "/").map(String.init)
                let parentOf = p.dropLast().joined(separator: "/")
                return parentOf == parent.lowercased() ? p.last : nil
            })
            let stem = String(n.relativePath.split(separator: "/").last!.dropLast(ext.count + 1))
            let name = NameRules.uniqueName(base: stem, ext: ext, existing: siblings)
            let dest = parent.isEmpty ? name : "\(parent)/\(name)"
            steps.append(Step(kind: .notebook, source: n.relativePath, destination: dest))
            taken.insert(dest.lowercased())
        }
        return steps
    }

    public struct Outcome: Sendable, Equatable {
        public enum Result: Sendable, Equatable {
            case done
            /// The copy at the destination did not match the source; nothing was removed.
            case verifyFailed
            case failed(String)
        }
        public var step: Step
        public var result: Result
    }

    public struct Report: Sendable, Equatable {
        public var outcomes: [Outcome] = []
        public var notebooksDone: Int { outcomes.filter { $0.step.kind == .notebook && $0.result == .done }.count }
        public var problems: [Outcome] { outcomes.filter { $0.result != .done } }
        public init() {}
    }

    /// Moves an item into the destination. The app passes `FileManager.setUbiquitous` (Apple's
    /// way into a ubiquity container, a coordinated write); tests use `PackageIO.move`.
    public typealias Mover = @Sendable (_ from: URL, _ to: URL) async throws -> Void

    public static func run(_ steps: [Step], from source: StorageRoot, to destination: StorageRoot, mode: Mode,
                           io: PackageIO = PackageIO(label: "nib.migration"), mover: Mover? = nil) async -> Report {
        let move: Mover = mover ?? { a, b in try await io.move(from: a, to: b) }
        var report = Report()
        let fm = FileManager.default
        let snapshots = SnapshotStore(root: source, io: io)
        for step in steps {
            let src = source.documents.appending(path: step.source, directoryHint: .isDirectory)
            let dst = destination.documents.appending(path: step.destination, directoryHint: .isDirectory)
            do {
                switch step.kind {
                case .folder:
                    try await io.write(dst) { u in
                        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                    }
                    // The folder colour travels with the folder (never overwrites one already there).
                    let style = src.appending(path: ".nibfolder.json")
                    let styleDst = dst.appending(path: ".nibfolder.json")
                    if fm.fileExists(atPath: style.path), !fm.fileExists(atPath: styleDst.path) {
                        let data = try Data(contentsOf: style)
                        try await io.write(styleDst) { u in try io.writeFile(data, to: u) }
                    }
                    report.outcomes.append(Outcome(step: step, result: .done))
                case .notebook:
                    let before = try await fingerprint(src, io: io)
                    try await io.write(dst.deletingLastPathComponent()) { u in
                        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                    }
                    switch mode {
                    case .move:
                        // A local copy outside both libraries first (Application Support/Nib/Snapshots).
                        let id = (try? NibJSON.decode(Manifest.self, from: Data(contentsOf: src.appending(path: NibFormat.manifestFileName))))?.id
                        _ = try await snapshots.take(src, notebookID: id ?? step.source, reason: .beforeMigration)
                        try await move(src, dst)
                    case .copy:
                        try await copy(src, to: dst, support: source.support, io: io)
                    }
                    let after = try await fingerprint(dst, io: io)
                    report.outcomes.append(Outcome(step: step, result: after == before ? .done : .verifyFailed))
                }
            } catch {
                report.outcomes.append(Outcome(step: step, result: .failed(String(describing: error))))
            }
        }
        if mode == .move { removeEmptyFolders(steps, in: source.documents) }
        return report
    }

    /// Copy through a private staging folder, then a coordinated move into place, so a failure
    /// never leaves a half-copied notebook in the destination library.
    static func copy(_ src: URL, to dst: URL, support: URL, io: PackageIO) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: dst.path) else { throw StoreError.nameTaken(dst.lastPathComponent) }
        let staging = support.appending(path: "Staging", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: dst.lastPathComponent, directoryHint: .isDirectory)
        try await io.read(src, timeout: .seconds(120)) { u in try FileManager.default.copyItem(at: u, to: staged) }
        try await io.move(from: staged, to: dst)
    }

    /// SHA-256 of every file in the package by relative path. Hidden files are skipped.
    public static func fingerprint(_ package: URL, io: PackageIO) async throws -> [String: String] {
        try await io.read(package, timeout: .seconds(120)) { u in try fingerprintNow(u) }
    }

    static func fingerprintNow(_ package: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        let base = package.standardizedFileURL.resolvingSymlinksInPath().path
        guard let e = FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles]) else {
            throw StoreError.notAPackage(package.lastPathComponent)
        }
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            let rel = path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : url.lastPathComponent
            out[rel] = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        }
        return out
    }

    /// After a move, folders left with nothing but hidden files (the folder colour) are removed,
    /// deepest first. A folder that still holds anything visible stays.
    static func removeEmptyFolders(_ steps: [Step], in documents: URL) {
        let fm = FileManager.default
        let folders = steps.filter { $0.kind == .folder }.map(\.source)
            .sorted { $0.split(separator: "/").count > $1.split(separator: "/").count }
        for f in folders {
            let url = documents.appending(path: f, directoryHint: .isDirectory)
            let names = (try? fm.contentsOfDirectory(atPath: url.path)) ?? ["?"]
            if names.allSatisfy({ $0 == ".nibfolder.json" || $0 == ".DS_Store" }) {
                try? fm.removeItem(at: url)
            }
        }
    }
}

/// Download on demand.
public enum CloudDownload {
    /// The item's download state from its resource values, or nil when it is not in iCloud.
    public static func state(of url: URL) -> DownloadState? {
        // Fresh values: a URL keeps the resource values it read (in its shared reference), so a later poll of the same
        // URL could keep seeing the first answer.
        var url = url
        url.removeAllCachedResourceValues()
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                                       .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadingErrorKey]),
              v.isUbiquitousItem == true else { return nil }
        return from(urlStatus: v.ubiquitousItemDownloadingStatus,
                    isDownloading: v.ubiquitousItemIsDownloading ?? false,
                    hasError: v.ubiquitousItemDownloadingError != nil)
    }

    /// URL resource values use their own status strings (`NSURLUbiquitousItemDownloadingStatus...`),
    /// not the metadata query's (`NSMetadataUbiquitousItemDownloadingStatus...`); checked on macOS 27.2.
    public static func from(urlStatus: URLUbiquitousItemDownloadingStatus?, isDownloading: Bool,
                            hasError: Bool) -> DownloadState {
        if hasError { return .error }
        if isDownloading { return .downloading }
        switch urlStatus {
        case .current?: return .current
        case .downloaded?: return .stale
        default: return .notDownloaded
        }
    }

    public enum Next: Sendable, Equatable { case wait, open, fail }

    /// Pure policy. `current` opens at once; `stale` (a local copy exists but may be old, and the
    /// status can stick, forum 785030) opens after `staleGrace`; nothing local fails after `timeout`.
    public static func next(_ state: DownloadState?, elapsed: Duration, staleGrace: Duration = .seconds(5),
                            timeout: Duration = .seconds(60)) -> Next {
        switch state {
        case nil, .current?: return .open
        case .stale?: return elapsed >= staleGrace ? .open : .wait
        case .error?: return elapsed >= staleGrace ? .fail : .wait
        case .notDownloaded?, .downloading?: return elapsed >= timeout ? .fail : .wait
        }
    }

    /// Asks iCloud for the package (always, also for `stale`) and waits until a usable local copy
    /// exists. Throws `notDownloaded` after the timeout. Off the main thread.
    ///
    /// The polls start short (`pollDelay`). When every poll was 400 ms, a package the request showed as downloading
    /// for a moment (iCloud checking it) waited a whole poll: in one field log 31 of 74 tab switches
    /// and 8 of 17 library opens took about 400 ms more (opens at 415 to 463 ms instead of about 40).
    public static func ensureDownloaded(_ url: URL, timeout: Duration = .seconds(60),
                                        progress: (@Sendable (DownloadState) -> Void)? = nil) async throws {
        try await ensureDownloaded(url, timeout: timeout, progress: progress, read: { state(of: $0) },
                                   request: { try? FileManager.default.startDownloadingUbiquitousItem(at: $0) })
    }

    /// `ensureDownloaded` with the state reader, the download request and the wait between polls given (tests).
    static func ensureDownloaded(_ url: URL, timeout: Duration, progress: (@Sendable (DownloadState) -> Void)?,
                                 read: (URL) -> DownloadState?, request: (URL) -> Void,
                                 sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws {
        guard read(url) != nil else { return }
        request(url)
        let clock = ContinuousClock()
        let start = clock.now
        var attempt = 0
        while true {
            let s = read(url)
            switch next(s, elapsed: clock.now - start, timeout: timeout) {
            case .open: return
            case .fail: throw StoreError.notDownloaded(url.lastPathComponent)
            case .wait:
                if let s { progress?(s) }
                try await sleep(pollDelay(attempt))
                attempt += 1
            }
        }
    }

    /// The wait before poll `attempt + 1`: short first (a package iCloud only confirms takes tens of ms), then 400 ms
    /// as before for a real download.
    static func pollDelay(_ attempt: Int) -> Duration {
        let steps = [25, 50, 100, 200, 400]
        return .milliseconds(steps[min(max(attempt, 0), steps.count - 1)])
    }
}
