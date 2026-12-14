import Foundation
import NibStore
import NibVault

/// The link index of one vault: the library's documents
/// folder is one vault. Built off the main thread from the files' stamps and the cache in the support folder;
/// nothing is written inside the vault. Observers hear `changed` after each update.
@MainActor
final class VaultLibrary {
    static let changed = Notification.Name("nib.vault.changed")

    private static var all: [String: VaultLibrary] = [:]

    /// The library's vault.
    static func library(_ root: StorageRoot) -> VaultLibrary {
        let key = root.documents.standardizedFileURL.path
        if let v = all[key] { return v }
        let v = VaultLibrary(root: root.documents, cache: VaultCache(support: root.support, key: "library:" + key))
        all[key] = v
        v.refresh()
        return v
    }

    /// A folder opened as a vault (`OpenVaults`); its cache lives in the library's support folder, never in the vault.
    static func folder(_ url: URL, support: URL) -> VaultLibrary {
        let key = url.standardizedFileURL.resolvingSymlinksInPath().path
        if let v = all[key] { return v }
        let v = VaultLibrary(root: url, cache: VaultCache(support: support, key: "folder:" + key))
        all[key] = v
        v.refresh()
        return v
    }

    /// Every library vault made so far (to refresh after the library changed files).
    static func refreshAll() { for v in all.values { v.refresh() } }

    let rootURL: URL
    private let rootPath: String
    private let cache: VaultCache
    private(set) var index = VaultIndex()
    private(set) var isReady = false
    private var building = false
    private var again = false

    init(root: URL, cache: VaultCache) {
        rootURL = root
        rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        self.cache = cache
    }

    /// Rescans the vault: only notes whose size or date changed are read.
    func refresh() {
        if building {
            again = true
            return
        }
        building = true
        let root = rootURL, cache = cache
        let seed = isReady ? Array(index.notes.values) : nil
        Task.detached(priority: .utility) { [weak self] in
            let (idx, read) = VaultScanner.build(root: root, cached: seed ?? cache.load())
            if read > 0 || seed == nil { cache.store(idx) }
            await self?.finished(idx)
        }
    }

    /// While a link update runs, scans wait: the index it plans from must not be replaced underneath it.
    private var holds = 0

    func hold() { holds += 1 }

    func release() {
        holds = max(0, holds - 1)
        if holds == 0 { refresh() }
    }

    private func finished(_ idx: VaultIndex) {
        if holds > 0 {
            building = false
            again = false
            return
        }
        index = idx
        isReady = true
        building = false
        NotificationCenter.default.post(name: Self.changed, object: self)
        if again {
            again = false
            refresh()
        }
    }

    /// The index after Betternotes moved files (the rename computes it before the next scan sees the disk).
    func adopt(_ idx: VaultIndex) {
        index = idx
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// The editor saved `text` for the note at `url`: its links count at once, before the next scan.
    func noteSaved(_ url: URL, text: String) {
        guard isReady, let path = relativePath(of: url) else { return }
        index.upsert(VaultNote(path: path, text: text))
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// The editor stored a new attachment at `path`: links to it resolve at once, before the next scan.
    func attachmentAdded(_ path: String) {
        guard isReady else { return refresh() }
        index.addAttachment(path)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// The path of `url` inside this vault; nil when it is outside it or in a hidden folder.
    func relativePath(of url: URL) -> String? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(rootPath + "/") else { return nil }
        let rel = String(path.dropFirst(rootPath.count + 1))
        if rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return nil }
        return rel
    }

    func url(of path: String) -> URL { rootURL.appending(path: path, directoryHint: .notDirectory) }
}

/// Notes visited by following links, per tab (Navigate back and forward), and where a note opened by a
/// link should put its caret.
@MainActor
enum MarkdownNavigation {
    struct Entry: Equatable {
        /// Library-relative path.
        var path: String
        var selection: NSRange
    }

    struct History {
        var back: [Entry] = []
        var forward: [Entry] = []
    }

    static var histories: [String: History] = [:]
    /// Library-relative path to the range to select (and scroll to) when that note opens.
    static var pending: [String: NSRange] = [:]

    static func history(_ tabID: String) -> History { histories[tabID] ?? History() }
}
