import Foundation

/// Calls `onChange` when the file at a path changes, however it was written. A file presenter hears only coordinated
/// writes; Obsidian, a text editor or a script on the Mac write without coordination, so a Markdown note also watches
/// its file's vnode. An atomic replace (write to a temporary file, rename over) ends the old vnode: the watcher then
/// attaches to the new file at the same path. While the path has no file it retries every second. Callers debounce and
/// compare bytes, so a spurious call (our own save) costs one read.
///
/// A rename of the file itself (Obsidian or Finder renaming the note) is reported to `onMove` with the new path, read
/// from the open file. An editor that saves by renaming the original away and writing a new file at the path looks
/// the same at first: if a file is back at the old path shortly after, that is a change, not a move.
public final class FileChangeWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "nib.file-change-watcher", qos: .utility)
    private let onChange: @Sendable () -> Void
    private let onMove: @Sendable (URL) -> Void
    /// How long a rename waits for a file to come back at the old path before it counts as a move.
    static let renameSettle: TimeInterval = 0.3
    // Touched only on `queue`.
    private var url: URL
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var stopped = false
    private var generation = 0

    public init(url: URL, onMove: @escaping @Sendable (URL) -> Void = { _ in }, onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.onChange = onChange
        self.onMove = onMove
    }

    deinit { source?.cancel() }

    public func start() { queue.async { self.attach(reportIfFound: false) } }

    /// The file moved (an in-app rename or move): watch the new path.
    public func move(to url: URL) {
        queue.async {
            self.url = url
            self.attach(reportIfFound: false)
        }
    }

    /// Where the watched file is now, read from the open file: it follows a rename of the file or of any folder above
    /// it. nil when the watcher has no file open.
    public func currentURL() -> URL? {
        queue.sync {
            guard source != nil, fd >= 0, let p = Self.path(of: fd) else { return nil }
            return URL(filePath: p, directoryHint: .notDirectory)
        }
    }

    public func stop() {
        queue.sync {
            stopped = true
            generation += 1
            source?.cancel()
            source = nil
        }
    }

    private func attach(reportIfFound: Bool) {
        source?.cancel()
        source = nil
        fd = -1
        generation += 1
        guard !stopped else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            // No file at the path (deleted, or between an unlink and a rename): look again in a second.
            let g = generation
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.generation == g else { return }
                self.attach(reportIfFound: true)
            }
            return
        }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                          eventMask: [.write, .extend, .delete, .rename, .attrib, .revoke],
                                                          queue: queue)
        s.setEventHandler { [weak self, weak s] in
            guard let self, let s, !self.stopped else { return }
            let events = s.data
            if events.contains(.rename), !events.contains(.delete), let moved = Self.path(of: fd),
               moved != self.url.standardizedFileURL.resolvingSymlinksInPath().path {
                self.renamed(to: URL(filePath: moved, directoryHint: .notDirectory))
                return
            }
            self.onChange()
            if !events.isDisjoint(with: [.delete, .rename, .revoke]) { self.attach(reportIfFound: true) }
        }
        s.setCancelHandler { close(fd) }
        source = s
        self.fd = fd
        s.resume()
        // A file that appeared (or replaced the old one) after we lost track of it is a change.
        if reportIfFound { onChange() }
    }

    /// Our file now lives at `moved`. A move, unless a file shows up at the old path (a save by rename).
    private func renamed(to moved: URL) {
        let g = generation
        queue.asyncAfter(deadline: .now() + Self.renameSettle) { [weak self] in
            guard let self, self.generation == g, !self.stopped else { return }
            if FileManager.default.fileExists(atPath: self.url.path) {
                self.attach(reportIfFound: true)
            } else {
                self.url = moved
                self.onMove(moved)
            }
        }
    }

    /// The current path of an open file (it follows renames).
    static func path(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        return String(cString: buffer)
    }
}
