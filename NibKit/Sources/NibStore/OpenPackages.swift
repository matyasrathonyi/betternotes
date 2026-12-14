import Foundation
import Synchronization

/// Every `NotebookPackage` open in this process, and every open still in progress, by the file it is at: the one place
/// that says whether a notebook has a writer, and who holds it.
///
/// - A package joins in its init (`open`, `create`), follows its moves (`didMove`), and leaves when it closes
///   (`close`, `discardAndClose`), is abandoned, or is freed. A package whose close failed stays: it can still write.
/// - An open in progress (`NotebookPackage.open`, from its first line until the package joins or the open throws) is a
///   reservation of its key: a package being read is already counted.
/// - Holders: the app's sessions say which package they use (`hold`, `release`). A package that was held and has no
///   holder left is an orphan (its session went, its autosave goes on); one never held is a reader (a library job's own
///   package: rename, bookmarks, convert).
/// - An exclusive open (`NotebookPackage.open(exclusive: true)`) refuses (`PackageBusy`) while anything is registered
///   or reserved at its key, except packages held only by `allowing` (the editor shown on that notebook, for a library
///   job that reads it beside that editor, as Convert to Whiteboard from the editor does).
/// - An orphan can be reached (`orphans(inside:)`): its way out is the user's Stop Saving (`discardAndClose`, which
///   keeps its unsaved ink in Recovered), offered when it blocks an open or a library operation.
///
/// Keys are `ClosingPackages.key`, one canonical spelling of a file for every lookup.
public final class OpenPackages: Sendable {
    public static let shared = OpenPackages()

    /// What is registered inside an item.
    public struct Entry: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// An open package (`id` is the package).
            case package
            /// An open still in progress (`id` is its reservation).
            case opening
            /// A library operation running on this item or a folder around it (`id` is its hold): nothing else may
            /// open it exclusively, nor another operation run on it, until the operation ends.
            case operation
        }
        public let kind: Kind
        public let id: ObjectIdentifier
        public let key: String
        /// The sessions that hold it now.
        public let holders: Set<ObjectIdentifier>
        /// It was held once (a package with no holders that was held is an orphan).
        public let wasHeld: Bool

        public init(kind: Kind, id: ObjectIdentifier, key: String, holders: Set<ObjectIdentifier> = [], wasHeld: Bool = false) {
            self.kind = kind
            self.id = id
            self.key = key
            self.holders = holders
            self.wasHeld = wasHeld
        }

        public var isOrphan: Bool { kind == .package && wasHeld && holders.isEmpty }
        public var name: String { (key as NSString).lastPathComponent }
    }

    /// A reservation of a key while an open is in progress, or a library operation's hold of an item. A class only for
    /// its identity.
    public final class Reservation: Sendable {
        let key: String
        let kind: Entry.Kind
        init(key: String, kind: Entry.Kind) {
            self.key = key
            self.kind = kind
        }
        public var id: ObjectIdentifier { ObjectIdentifier(self) }
    }

    private struct Record {
        var key: String
        var holders: Set<ObjectIdentifier> = []
        var wasHeld = false
        weak var package: NotebookPackage?
    }

    private struct State {
        var packages: [ObjectIdentifier: Record] = [:]
        var reservations: [ObjectIdentifier: (key: String, kind: Entry.Kind)] = [:]
    }

    private let state = Mutex(State())

    init() {}

    // MARK: Packages (NotebookPackage)

    func opened(_ package: NotebookPackage, at url: URL) {
        let key = ClosingPackages.key(url)
        state.withLock { $0.packages[ObjectIdentifier(package)] = Record(key: key, package: package) }
    }

    func moved(_ package: ObjectIdentifier, to url: URL) {
        let key = ClosingPackages.key(url)
        state.withLock { s in s.packages[package]?.key = key }
    }

    func closed(_ package: ObjectIdentifier) {
        _ = state.withLock { $0.packages.removeValue(forKey: package) }
    }

    // MARK: Opens in progress

    /// Reserves `url`'s key for an open in progress (also one that downloads and resolves conflicts first,
    /// `NotebookPackage.open(reservation:)`). `exclusive`: throws `PackageBusy` while another open, a running library
    /// operation, or a package not held only by `allowing` (`OperationGate`) is registered at the key.
    public func reserve(_ url: URL, exclusive: Bool, allowing: Set<ObjectIdentifier> = []) throws -> Reservation {
        try add(url, kind: .opening, exclusive: exclusive, allowing: allowing)
    }

    /// A library operation's hold of `url` (a document or a folder) while it runs: checked against everything open,
    /// opening or operated on at it, inside it or around it (`OperationGate`, `allowing` the shown editors' sessions).
    /// Throws `PackageBusy` when one is in the way. End it with `endReservation`.
    public func holdForOperation(_ url: URL, allowing: Set<ObjectIdentifier> = []) throws -> Reservation {
        try add(url, kind: .operation, exclusive: true, allowing: allowing)
    }

    private func add(_ url: URL, kind: Entry.Kind, exclusive: Bool, allowing: Set<ObjectIdentifier>) throws -> Reservation {
        let key = ClosingPackages.key(url)
        let r = Reservation(key: key, kind: kind)
        let busy = state.withLock { s -> Entry? in
            if exclusive, let first = OperationGate.blockers(Self.entries(s, item: key), allowedHolders: allowing).first {
                return first
            }
            s.reservations[ObjectIdentifier(r)] = (key, kind)
            return nil
        }
        if let busy { throw PackageBusy(name: busy.name) }
        return r
    }

    public func endReservation(_ r: Reservation) {
        _ = state.withLock { $0.reservations.removeValue(forKey: ObjectIdentifier(r)) }
    }

    // MARK: Holders (the app's sessions)

    /// `holder` (a session) uses `package` from now.
    public func hold(_ package: ObjectIdentifier, by holder: ObjectIdentifier) {
        state.withLock { s in
            s.packages[package]?.holders.insert(holder)
            s.packages[package]?.wasHeld = true
        }
    }

    /// `holder` no longer uses `package` (it closed, or went away).
    public func release(_ package: ObjectIdentifier, by holder: ObjectIdentifier) {
        _ = state.withLock { s in s.packages[package]?.holders.remove(holder) }
    }

    // MARK: Queries

    /// Everything registered at `url` or, for a folder, inside it: packages and opens in progress.
    public func entries(inside url: URL) -> [Entry] {
        let item = ClosingPackages.key(url)
        return state.withLock { Self.entries($0, item: item) }
    }

    /// Packages and opens at `item` or inside it, and operations at it, inside it or around it (an operation on a
    /// folder covers everything in it).
    private static func entries(_ s: State, item: String) -> [Entry] {
        s.packages.compactMap { id, r in
            isInside(r.key, item: item)
                ? Entry(kind: .package, id: id, key: r.key, holders: r.holders, wasHeld: r.wasHeld) : nil
        } + s.reservations.compactMap { id, r in
            let hit = isInside(r.key, item: item) || (r.kind == .operation && isInside(item, item: r.key))
            return hit ? Entry(kind: r.kind, id: id, key: r.key) : nil
        }
    }

    /// The orphans at `url` or inside it (held once, no holder left; see `Entry.isOrphan`), for the user's way out.
    public func orphans(inside url: URL) -> [NotebookPackage] {
        let item = ClosingPackages.key(url)
        return state.withLock { s in
            s.packages.values.compactMap { r in
                r.wasHeld && r.holders.isEmpty && Self.isInside(r.key, item: item) ? r.package : nil
            }
        }
    }

    /// How many packages are open (or opening) at `url` or inside it (running operations aside).
    public func count(inside url: URL) -> Int { entries(inside: url).filter { $0.kind != .operation }.count }

    /// The keys of the packages open (or opening) at `url` or inside it.
    public func files(inside url: URL) -> [String] {
        Array(Set(entries(inside: url).filter { $0.kind != .operation }.map(\.key)))
    }

    /// `path` is the item itself or lies inside it (a folder). Both are keys (`ClosingPackages.key`).
    public static func isInside(_ path: String, item: String) -> Bool {
        path == item || path.hasPrefix(item.hasSuffix("/") ? item : item + "/")
    }
}

/// An exclusive open found the notebook open (or opening) already in this app.
public struct PackageBusy: Error, LocalizedError, Equatable, Sendable {
    public let name: String
    public var errorDescription: String? {
        "\u{201C}\((name as NSString).deletingPathExtension)\u{201D} is open in this app. Close it, then try again."
    }
}

/// Which registered entries a library operation (rename, move, trash, lock, export, convert, bookmarks, storage
/// switch) or an exclusive open must not run beside: every open in progress, every other running operation (but ones
/// in `allowed`: the caller's own), every package with no holder (a library job's own, or an orphan whose session went
/// while its autosave goes on), and every package held by anything other than the editors shown now (`allowed`: their
/// sessions). Identities, never counts: a shown whiteboard or note holds no package, so it lets nothing through.
public enum OperationGate {
    public static func blockers(_ entries: [OpenPackages.Entry], allowedHolders allowed: Set<ObjectIdentifier>) -> [OpenPackages.Entry] {
        entries.filter { e in
            switch e.kind {
            case .opening: true
            case .operation: !allowed.contains(e.id)
            case .package: e.holders.isEmpty || !e.holders.isSubset(of: allowed)
            }
        }
    }
}
