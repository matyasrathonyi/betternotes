#if NIB_INK
import Foundation
import Darwin

/// The field recorder's last seconds before a crash. Records wait in the in-memory ring for up to about
/// 2.5 s before a block reaches the disk; a crash would take them along (the iPad's low-latency
/// commit crash came within a second of the first stroke). On a fatal signal this writes the ring's
/// unwritten bytes as one uncompressed block into `<Field>/<stamp>-crash.nibfield` (same header as the
/// launch's chunks, `"crash": true`), then lets the signal kill the process as before.
///
/// The handler only reads plain globals prepared at install and calls open, write, close, signal and
/// raise (async-signal-safe). Records being written at the moment of the crash may be cut; the decoder
/// stops at the last whole record.
nonisolated enum InkFieldCrashTail {
    nonisolated(unsafe) private static var path: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var header: UnsafeMutableRawPointer?
    nonisolated(unsafe) private static var headerCount = 0
    nonisolated(unsafe) private static var ring: InkFieldRing?
    nonisolated(unsafe) private static var base: UnsafeMutableRawPointer?
    nonisolated(unsafe) private static var capacity = 0
    nonisolated(unsafe) private static var installed = false
    static let signals: [Int32] = [SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE]

    /// Called once from InkFieldStream.start (main thread).
    static func install(directory: URL, header json: Data) {
        guard !installed else { return }
        installed = true
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        path = strdup(directory.appending(path: "\(f.string(from: Date()))-crash.nibfield").path)
        var head = Data("NIBFLD1\n".utf8)
        withUnsafeBytes(of: UInt32(json.count).littleEndian) { head.append(contentsOf: $0) }
        head.append(json)
        let h = UnsafeMutableRawPointer.allocate(byteCount: head.count, alignment: 8)
        head.copyBytes(to: h.assumingMemoryBound(to: UInt8.self), count: head.count)
        header = h
        headerCount = head.count
        ring = InkFieldRing.shared
        base = InkFieldRing.shared.crashBase
        capacity = InkFieldRing.shared.capacity
        for s in signals {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = { sig in InkFieldCrashTail.handle(sig) }
            sigemptyset(&action.sa_mask)
            action.sa_flags = 0
            sigaction(s, &action, nil)
        }
    }

    private static func handle(_ sig: Int32) {
        // Once: a second fault inside the handler goes straight to the default action.
        for s in signals { signal(s, SIG_DFL) }
        if let path, let header, let ring, let base, capacity > 0 {
            let head = ring.crashHead, tail = ring.crashTail
            let n = min(max(head - tail, 0), capacity)
            let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            if fd >= 0 {
                _ = write(fd, header, headerCount)
                var block: (UInt32, UInt32) = (0xFFFF_FFFF, UInt32(n).littleEndian)
                _ = withUnsafeBytes(of: &block) { write(fd, $0.baseAddress, 8) }
                if n > 0 {
                    let start = (head - n) % capacity
                    let first = min(n, capacity - start)
                    _ = write(fd, base + start, first)
                    if first < n { _ = write(fd, base, n - first) }
                }
                close(fd)
            }
        }
        raise(sig)
    }
}
#endif
