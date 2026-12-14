import Foundation
import Synchronization

/// Closes of notebook packages still running in this process, by package path, so an open of a notebook whose earlier
/// close is in flight waits for that close: one live handle per notebook.
///
/// Why: a second `NotebookPackage` opened while the first one's close flush runs can read a page before that flush
/// writes it (the first handle's presenter does not save on request while a flush runs). The new handle then shows the
/// page without the last strokes, and its next edit of that page becomes a conflict copy. Nothing is lost on disk
/// (`ReopenDuringCloseTests`), but the page on screen is stale.
///
/// A close registers with `begin` from the moment it is decided (before any wait) and `end`s once the package is closed
/// or the close failed. `waitUntilClosed` returns at once when no close of that path is running (one lock and one
/// dictionary lookup), so an open without a close in flight costs nothing measurable.
public final class ClosingPackages: Sendable {
    public static let shared = ClosingPackages()

    public struct Ticket: Sendable, Hashable {
        fileprivate let key: String
        fileprivate let id: UInt64
    }

    private struct Entry {
        var tickets = Set<UInt64>()
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private struct State {
        var next: UInt64 = 0
        var entries: [String: Entry] = [:]
        var waits = 0
    }

    private let state = Mutex(State())

    public init() {}

    /// The package's identity for the gate and for `OpenPackages`: its standardized path (no trailing slash, `..`
    /// resolved), with `/private` dropped before `/var` and `/tmp` (the same folders under both spellings: a file
    /// presenter or the save status can report one while the library holds the other).
    public static func key(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        for folder in ["/private/var/", "/private/tmp/"] where path.hasPrefix(folder) {
            path.removeFirst("/private".count)
        }
        if path == "/private/var" || path == "/private/tmp" { path.removeFirst("/private".count) }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// A close of `url` starts (or is decided and will start). Pair with `end`.
    public func begin(_ url: URL) -> Ticket {
        let key = Self.key(url)
        return state.withLock { s in
            s.next &+= 1
            s.entries[key, default: Entry()].tickets.insert(s.next)
            return Ticket(key: key, id: s.next)
        }
    }

    /// The close of `ticket` is over (closed, or failed). Wakes the opens waiting for the path once no other close of it
    /// runs. Ending a ticket twice does nothing.
    public func end(_ ticket: Ticket) {
        let waiters: [CheckedContinuation<Void, Never>] = state.withLock { s in
            guard var entry = s.entries[ticket.key], entry.tickets.remove(ticket.id) != nil else { return [] }
            if entry.tickets.isEmpty {
                s.entries[ticket.key] = nil
                return entry.waiters
            }
            s.entries[ticket.key] = entry
            return []
        }
        for w in waiters { w.resume() }
    }

    /// Opens that had to wait for a close so far (DEBUG `live` command, UI tests).
    public var waitCount: Int { state.withLock { $0.waits } }

    /// True while a close of `url` runs.
    public func isClosing(_ url: URL) -> Bool {
        let key = Self.key(url)
        return state.withLock { $0.entries[key] != nil }
    }

    /// Returns once no close of `url` runs (at once when none does). Never blocks a thread: the caller suspends. Returns
    /// true when it waited.
    @discardableResult
    public func waitUntilClosed(_ url: URL) async -> Bool {
        let key = Self.key(url)
        var waited = false
        while true {
            let closing = state.withLock { $0.entries[key] != nil }
            guard closing else { return waited }
            if !waited { state.withLock { $0.waits += 1 } }
            waited = true
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let queued = state.withLock { s -> Bool in
                    guard s.entries[key] != nil else { return false }
                    s.entries[key]!.waiters.append(c)
                    return true
                }
                if !queued { c.resume() }
            }
        }
    }
}
