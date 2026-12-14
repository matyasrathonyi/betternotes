import Foundation
import NibFormat

/// What an open notebook does when a file in its package changed somewhere else (another device through iCloud,
/// another process). Pure: the package and the session feed it what they know and act on the answer.
///
/// The rules:
/// - Only files the notebook reads are looked at: `manifest.json`, the ink file and the objects file of a page in
///   the manifest. Temp names of atomic writes, iCloud placeholders, thumbnails, `removed/`, `manifest.prev.json`
///   and assets are ignored.
/// - The hash now on disk equal to the hash recorded at our read or our last write: nothing to do (our own write
///   arriving late, or a touch without a change).
/// - A page that was never read in this session: nothing to do, its first read takes the disk as it is.
/// - Unsaved local edits: leave it. The save's compare-and-swap keeps both versions (a conflict page, or a merged
///   manifest), so nothing is lost and nothing is reloaded over the user's work.
/// - A stroke in progress: wait, and decide again at the lift.
/// - Otherwise reload that one file. A reload never writes.
public enum RemoteChangePlan {
    /// A file of the package the notebook reads.
    public enum Target: Sendable, Hashable {
        case ink(PageID)
        case objects(PageID)
        case manifest

        public var page: PageID? {
            switch self {
            case .ink(let id), .objects(let id): id
            case .manifest: nil
            }
        }
    }

    public enum Reason: Sendable, Equatable {
        /// Disk holds what we read or wrote last.
        case sameHash
        /// The page was not read in this session.
        case notLoaded
        /// The file is gone, a placeholder, or could not be read: nothing better to show than what we have.
        case unavailable
    }

    public enum Action: Sendable, Equatable {
        case ignore(Reason)
        case reloadInk(PageID)
        case reloadObjects(PageID)
        case reloadManifest
        /// Unsaved local edits: the save keeps both versions.
        case leave(Target)
        /// A stroke is in progress on the page: decide again at the lift.
        case wait(Target)

        public var isReload: Bool {
            switch self {
            case .reloadInk, .reloadObjects, .reloadManifest: true
            default: false
            }
        }
    }

    public struct Input: Sendable, Equatable {
        public var target: Target
        /// SHA-256 of the file on disk now; nil when it is absent, a placeholder or unreadable.
        public var diskHash: String?
        /// The hash recorded at our read or our last write; nil when the file was absent then (or never read).
        public var recordedHash: String?
        /// The file was read (or created) in this session. Always true for the manifest.
        public var isLoaded: Bool
        public var hasUnsavedEdits: Bool
        public var strokeInProgress: Bool

        public init(target: Target, diskHash: String?, recordedHash: String?, isLoaded: Bool = true,
                    hasUnsavedEdits: Bool = false, strokeInProgress: Bool = false) {
            self.target = target
            self.diskHash = diskHash
            self.recordedHash = recordedHash
            self.isLoaded = isLoaded
            self.hasUnsavedEdits = hasUnsavedEdits
            self.strokeInProgress = strokeInProgress
        }
    }

    public static func decide(_ input: Input) -> Action {
        guard input.isLoaded else { return .ignore(.notLoaded) }
        guard let disk = input.diskHash else { return .ignore(.unavailable) }
        if disk == input.recordedHash { return .ignore(.sameHash) }
        if input.hasUnsavedEdits { return .leave(input.target) }
        if input.strokeInProgress { return .wait(input.target) }
        switch input.target {
        case .ink(let id): return .reloadInk(id)
        case .objects(let id): return .reloadObjects(id)
        case .manifest: return .reloadManifest
        }
    }

    /// The target a package-relative path names, or nil for a file the notebook does not read (temp names of atomic
    /// writes such as `manifest.json.sb-...`, iCloud placeholders, hidden files, thumbnails, `removed/`, assets,
    /// `manifest.prev.json`, and ink or objects files no page in `manifest` points at).
    public static func target(ofPath path: String, in manifest: Manifest) -> Target? {
        let path = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard !path.isEmpty else { return nil }
        let name = (path as NSString).lastPathComponent
        if name.hasPrefix(".") { return nil }
        if path == NibFormat.manifestFileName { return .manifest }
        if path.hasPrefix(NibFormat.inkFolder + "/"), let page = manifest.pages.first(where: { $0.ink == path }) {
            return .ink(page.id)
        }
        if path.hasPrefix(NibFormat.objectsFolder + "/"),
           let page = manifest.pages.first(where: { ($0.objects ?? Page.objectsPath(for: $0.id)) == path }) {
            return .objects(page.id)
        }
        return nil
    }

    /// `file` relative to the package at `package`, or nil when it is not inside it. Symlinks are resolved on both
    /// (`/var` and `/private/var` name the same temporary folder on Apple systems).
    public static func relativePath(of file: URL, inPackage package: URL) -> String? {
        let base = package.resolvingSymlinksInPath().standardizedFileURL.path
        let path = file.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }
}

/// One batch of remote changes in an open notebook, published by `NotebookPackage.remoteChanges` after the
/// presenter's messages settled (`NotebookPackage.remoteChangeDelay`). Only reloads and waits are listed.
public struct RemoteChangeBatch: Sendable, Equatable {
    public var actions: [RemoteChangePlan.Action]
    public init(actions: [RemoteChangePlan.Action]) { self.actions = actions }

    /// Pages whose ink or objects should be read again.
    public var pages: [PageID] {
        var seen = Set<PageID>()
        var out: [PageID] = []
        for a in actions {
            let id: PageID?
            switch a {
            case .reloadInk(let p), .reloadObjects(let p): id = p
            case .wait(let t): id = t.page
            default: id = nil
            }
            if let id, seen.insert(id).inserted { out.append(id) }
        }
        return out
    }

    public var manifest: Bool { actions.contains(.reloadManifest) || actions.contains(.wait(.manifest)) }
}

/// A page read again after a remote change (`NotebookPackage.readRemotePage`). Nothing in the package changed
/// yet: the session shows it, then calls `adoptRemotePage` so later saves compare against these hashes. A session
/// that does not show it (the page was edited meanwhile) drops it, and the next save keeps both versions.
public struct RemotePageRead: Sendable {
    public let id: PageID
    /// The new ink (with the validator's decode), nil when the ink did not change.
    public let ink: DecodedPage?
    /// The new objects, nil when they did not change.
    public let objects: PageObjects?
    let inkPath: String
    let inkHash: NotebookPackage.Baseline?
    let objectsPath: String
    let objectsHash: NotebookPackage.Baseline?
    /// The new objects come from a newer Nib: shown, never written.
    public let objectsNewer: Bool
}

extension DownloadState {
    /// Library search reads a notebook's files to build its index, which would download an iCloud-only notebook.
    /// Only notebooks already on this device are searched: `current` and `stale`
    /// (an older copy is here). Not downloaded, downloading and a failed download are skipped.
    public var isSearchable: Bool {
        switch self {
        case .current, .stale: true
        case .notDownloaded, .downloading, .error: false
        }
    }
}

/// A manifest read after a remote change (`NotebookPackage.readRemoteManifest`), not taken yet.
public struct RemoteManifestRead: Sendable {
    public let manifest: Manifest
    let hash: String
    /// The manifest baseline when the read started: adopting is refused once a save changed it.
    let base: NotebookPackage.Baseline
}
