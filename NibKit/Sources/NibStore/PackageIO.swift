import Foundation
import NibFormat
import Synchronization

/// Wraps a value that is only touched from one place at a time, to pass it into @Sendable closures.
struct Unchecked<T>: @unchecked Sendable {
    let value: T
}

/// All coordinated file access for one package (or the library), on a private serial queue.
///
/// Uses the synchronous `coordinate(readingItemAt:)` and `coordinate(writingItemAt:)` calls inside
/// queue operations, bridged to async with a continuation, because DTS found the intents API may not
/// force a download (forum 764270). Nothing here blocks the main thread or the cooperative pool.
/// Every accessor uses the URL the coordinator hands it.
public final class PackageIO: Sendable {
    private let queue: OperationQueue
    /// Test hook that fails file writes after a set count.
    public let faults: FaultInjector?

    /// `qos`: the queue's quality of service; long background jobs (a library import) pass `.utility`.
    public init(label: String = "nib.package-io", faults: FaultInjector? = nil, qos: QualityOfService = .userInitiated) {
        let q = OperationQueue()
        q.name = label
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = qos
        queue = q
        self.faults = faults
    }

    /// Coordinated read. `timeout` cancels the coordinator if the read (including a download) takes too long.
    public func read<T: Sendable>(_ url: URL, options: NSFileCoordinator.ReadingOptions = [],
                                  presenter: (any NSFilePresenter)? = nil, timeout: Duration? = nil,
                                  _ body: @escaping @Sendable (URL) throws -> T) async throws -> T {
        try await run(presenter: presenter, timeout: timeout) { coordinator in
            var coordError: NSError?
            var result: Result<T, any Error>?
            coordinator.coordinate(readingItemAt: url, options: options, error: &coordError) { u in
                result = Result { try body(u) }
            }
            if let result { return try result.get() }
            throw coordError ?? StoreError.coordinationFailed(url.lastPathComponent)
        }
    }

    /// Coordinated write. For content saves inside a package use `.forMerging` on the package URL.
    public func write<T: Sendable>(_ url: URL, options: NSFileCoordinator.WritingOptions = [],
                                   presenter: (any NSFilePresenter)? = nil, timeout: Duration? = nil,
                                   _ body: @escaping @Sendable (URL) throws -> T) async throws -> T {
        try await run(presenter: presenter, timeout: timeout) { coordinator in
            var coordError: NSError?
            var result: Result<T, any Error>?
            coordinator.coordinate(writingItemAt: url, options: options, error: &coordError) { u in
                result = Result { try body(u) }
            }
            if let result { return try result.get() }
            throw coordError ?? StoreError.coordinationFailed(url.lastPathComponent)
        }
    }

    /// Coordinated move: `.forMoving` on the source, `.forReplacing` on the destination, with
    /// `item(at:willMoveTo:)` and `item(at:didMoveTo:)` on the same coordinator.
    /// Fails if the destination exists. Creates the destination's parent folder.
    /// `exactSource`: fail (`packageMissing`) when the coordinator hands over another location for the source, which it
    /// does when another coordinated move took the item elsewhere while this one waited (a second kind switch of the
    /// same document must not move it on from where the first one put it).
    public func move(from source: URL, to destination: URL, presenter: (any NSFilePresenter)? = nil,
                     exactSource: Bool = false) async throws {
        try await run(presenter: presenter, timeout: nil) { coordinator in
            var coordError: NSError?
            var failure: (any Error)?
            var done = false
            coordinator.coordinate(writingItemAt: source, options: .forMoving,
                                   writingItemAt: destination, options: .forReplacing,
                                   error: &coordError) { src, dst in
                do {
                    let fm = FileManager.default
                    if exactSource, src.resolvingSymlinksInPath().standardizedFileURL.path != source.resolvingSymlinksInPath().standardizedFileURL.path
                        || !fm.fileExists(atPath: src.path) {
                        throw StoreError.packageMissing(source.lastPathComponent)
                    }
                    guard !fm.fileExists(atPath: dst.path) else { throw StoreError.nameTaken(dst.lastPathComponent) }
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    coordinator.item(at: src, willMoveTo: dst)
                    try fm.moveItem(at: src, to: dst)
                    coordinator.item(at: src, didMoveTo: dst)
                    done = true
                } catch {
                    failure = error
                }
            }
            if let failure { throw failure }
            if !done { throw coordError ?? StoreError.coordinationFailed(source.lastPathComponent) }
        }
    }

    /// The only way package code writes a file: fault hook, then `writeChecked`.
    /// Call it inside a coordinated write.
    public func writeFile(_ data: Data, to url: URL) throws {
        try faults?.beforeWrite(url)
        try writeChecked(PackageFiles.sealed(data, for: url), to: url)
    }

    /// How `writeCopy` produced its file.
    enum CopyMethod: Sendable, Equatable {
        /// APFS clone of the source: no data bytes written.
        case clone
        /// `writeFile`'s path: the bytes written again (sealed in a locked package).
        case bytes
    }

    /// Writes `data`, the bytes just read from `source` in this coordinated write, to `url`
    /// (`manifest.prev.json`). Counts as one write for the fault hook, like `writeFile`. Tries an APFS clone of
    /// `source` into the volume's replacement folder (outside the package), checks the clone holds exactly
    /// `data`, then renames it over `url` (atomic, as `writeFile`'s temp file and rename). Falls back to
    /// `writeFile`'s byte write whenever cloning is not possible: a locked package (its files go through the
    /// lock layer), another file system, any failed step, or a source that changed since it was read.
    func writeCopy(_ data: Data, of source: URL, to url: URL) throws -> CopyMethod {
        try faults?.beforeWrite(url)
        if !(faults?.failsClones ?? false), Self.cloneVerified(data, of: source, to: url) { return .clone }
        try writeChecked(PackageFiles.sealed(data, for: url), to: url)
        return .bytes
    }

    private static func cloneVerified(_ data: Data, of source: URL, to url: URL) -> Bool {
        guard !data.isEmpty, !PackageFiles.isLocked(source), !PackageFiles.isLocked(url) else { return false }
        let fm = FileManager.default
        guard let folder = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                       appropriateFor: source, create: true) else { return false }
        defer { try? fm.removeItem(at: folder) }
        let temp = folder.appending(path: url.lastPathComponent)
        guard clonefile(source.path, temp.path, UInt32(CLONE_NOOWNERCOPY)) == 0 else { return false }
        // The clone carries the source's extended attributes (iCloud keeps item state there) and dates; a
        // written file has neither. Drop them so the copy looks like `writeFile`'s.
        let size = listxattr(temp.path, nil, 0, 0)
        if size > 0 {
            var names = [CChar](repeating: 0, count: size)
            let got = listxattr(temp.path, &names, size, 0)
            guard got >= 0 else { return false }
            let removed = names.withUnsafeBufferPointer { buffer -> Bool in
                var start = 0
                for i in 0..<got where buffer[i] == 0 {
                    guard removexattr(temp.path, buffer.baseAddress! + start, 0) == 0 else { return false }
                    start = i + 1
                }
                return true
            }
            guard removed else { return false }
        } else if size < 0 {
            return false
        }
        guard utimes(temp.path, nil) == 0 else { return false }
        // Exactly the bytes that were read and validated, or no clone.
        guard let cloned = try? Data(contentsOf: temp), cloned == data else { return false }
        return rename(temp.path, url.path) == 0
    }

    // MARK: Internals

    private final class Flag: Sendable {
        private let value = Mutex(false)
        func set() { value.withLock { $0 = true } }
        var isSet: Bool { value.withLock { $0 } }
    }

    private func run<T: Sendable>(presenter: (any NSFilePresenter)?, timeout: Duration?,
                                  _ work: @escaping @Sendable (NSFileCoordinator) throws -> T) async throws -> T {
        let coordinator = Unchecked(value: NSFileCoordinator(filePresenter: presenter))
        let timedOut = Flag()
        let timer: Task<Void, Never>? = timeout.map { limit in
            Task.detached {
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                timedOut.set()
                coordinator.value.cancel()
            }
        }
        defer { timer?.cancel() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, any Error>) in
            queue.addOperation {
                do {
                    cont.resume(returning: try work(coordinator.value))
                } catch {
                    cont.resume(throwing: timedOut.isSet ? StoreError.coordinationTimedOut : error)
                }
            }
        }
    }
}
