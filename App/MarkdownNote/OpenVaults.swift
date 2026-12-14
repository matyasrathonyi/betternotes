import UIKit
import Observation
import UniformTypeIdentifiers
import NibFormat
import NibStore
import NibVault

/// Folders opened as vaults: an Obsidian vault, or any folder of Markdown files, shown in
/// the sidebar under Vaults without being copied into the library. Each is kept as a security-scoped bookmark in the
/// library's support folder (one list per library and device). Its notes open in the Markdown editor as tabs named
/// `vault://<id>/<path>` (`VaultFolder`), and links, completion, backlinks and rename work inside it as in the library,
/// each vault with its own index. `.obsidian` is never read except for the trash setting and never written.
@MainActor
@Observable
final class OpenVaults {
    static let shared = OpenVaults()

    struct Vault: Identifiable, Hashable {
        let id: String
        var name: String
        var url: URL
    }

    private struct Saved: Codable {
        var id: String
        var name: String
        var bookmark: Data
    }

    private(set) var vaults: [Vault] = []
    /// Moves every time Betternotes changed files in a vault (the trees reload).
    private(set) var revision = 0
    @ObservationIgnored private var saved: [Saved] = []
    @ObservationIgnored private var support: URL?
    /// The library's own folders: a vault may not be one of them, inside one, or hold one.
    @ObservationIgnored private var libraryFolders: [String] = []
    private var listURL: URL? { support?.appending(path: "OpenVaults.plist") }

    private init() {}

    #if targetEnvironment(macCatalyst)
    private static let createOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
    private static let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
    #else
    private static let createOptions: URL.BookmarkCreationOptions = []
    private static let resolveOptions: URL.BookmarkResolutionOptions = []
    #endif

    /// The library's support folder holds the list; called when the library opens (and again for another library).
    func use(_ root: StorageRoot) {
        guard support != root.support else { return }
        for v in vaults { v.url.stopAccessingSecurityScopedResource() }
        support = root.support
        libraryFolders = [root.documents, root.support].map(Self.key)
        vaults = []
        saved = []
        if let listURL, let data = try? Data(contentsOf: listURL),
           let list = try? PropertyListDecoder().decode([Saved].self, from: data) {
            saved = list
        }
        var changed = false
        for (i, s) in saved.enumerated() {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: s.bookmark, options: Self.resolveOptions, relativeTo: nil,
                                     bookmarkDataIsStale: &stale) else { continue }
            _ = url.startAccessingSecurityScopedResource()
            if stale, let fresh = try? url.bookmarkData(options: Self.createOptions, includingResourceValuesForKeys: nil,
                                                        relativeTo: nil) {
                saved[i].bookmark = fresh
                changed = true
            }
            vaults.append(Vault(id: s.id, name: s.name, url: url))
        }
        if changed { store() }
        #if DEBUG
        // UI tests: `-NibOpenVault <folder>` opens a folder as a vault without the file panel.
        if let path = UserDefaults.standard.string(forKey: "NibOpenVault"), !path.isEmpty {
            _ = add(URL(fileURLWithPath: path, isDirectory: true))
        }
        #endif
    }

    private func store() {
        guard let listURL, let data = try? PropertyListEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: listURL, options: .atomic)
    }

    enum AddError: Error {
        /// The folder is the library's, inside it, or holds it: its notes are already in the library.
        case library
        /// The folder is inside an open vault or holds one.
        case nested
        case failed
    }

    private static func overlaps(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") }

    /// Opens `url` (picked in the file panel, so its scope is granted) as a vault; the vault already open there if any.
    @discardableResult
    func add(_ url: URL) -> Result<Vault, AddError> {
        let path = Self.key(url)
        if let v = vaults.first(where: { Self.key($0.url) == path }) { return .success(v) }
        if libraryFolders.contains(where: { Self.overlaps(path, $0) }) { return .failure(.library) }
        if vaults.contains(where: { Self.overlaps(path, Self.key($0.url)) }) { return .failure(.nested) }
        guard support != nil else { return .failure(.failed) }
        let scoped = url.startAccessingSecurityScopedResource()
        guard let bookmark = try? url.bookmarkData(options: Self.createOptions, includingResourceValuesForKeys: nil,
                                                   relativeTo: nil) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return .failure(.failed)
        }
        let v = Vault(id: String(UUID().uuidString.prefix(8)), name: url.lastPathComponent, url: url)
        saved.append(Saved(id: v.id, name: v.name, bookmark: bookmark))
        vaults.append(v)
        store()
        library(v).refresh()
        return .success(v)
    }

    /// Takes the folder out of the sidebar. Nothing in it changes. Access to it stays until the app quits, so a note of
    /// it still open in an editor keeps saving where it is.
    func remove(_ id: String) {
        guard let i = vaults.firstIndex(where: { $0.id == id }) else { return }
        vaults.remove(at: i)
        saved.removeAll { $0.id == id }
        store()
    }

    func vault(id: String) -> Vault? { vaults.first { $0.id == id } }

    /// The link index of a vault (cached in the library's support folder, rebuildable).
    func library(_ v: Vault) -> VaultLibrary {
        // `support` is set before any vault exists (`use`); the temporary folder only guards against writing an index
        // into the vault itself.
        VaultLibrary.folder(v.url, support: support ?? FileManager.default.temporaryDirectory)
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    /// The vault that holds `url` and its path there (nil outside every vault or in a hidden folder of one).
    func locate(_ url: URL) -> (vault: Vault, path: String)? {
        let path = Self.key(url)
        for v in vaults {
            let base = Self.key(v.url)
            guard path.hasPrefix(base + "/") else { continue }
            let rel = String(path.dropFirst(base.count + 1))
            if rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return nil }
            return (v, rel)
        }
        return nil
    }

    /// The tab path of a file in a vault.
    func tabPath(of url: URL) -> String? { locate(url).map { VaultFolder.tabPath(id: $0.vault.id, path: $0.path) } }

    /// The file a vault tab path names; nil for a library path. A vault that is no longer open gives a path that does
    /// not exist (the editor then says the note is missing).
    func url(ofTab path: String) -> URL? {
        // A tab path can come from a link (`nib://open?path=vault://...`): a part that climbs out of the vault is
        // refused (`ContainedPath.isRelative`), and the path is then no vault path.
        guard let (id, rel) = VaultFolder.parse(tabPath: path), ContainedPath.isRelative(rel) else { return nil }
        let base = vault(id: id)?.url ?? FileManager.default.temporaryDirectory.appending(path: "closed-vault-" + id)
        return base.appending(path: rel, directoryHint: .notDirectory)
    }

    func filesChanged(_ v: Vault) {
        revision += 1
        library(v).refresh()
    }

    // MARK: Opening a folder

    /// File > Open Vault Folder and the library menu: the system's folder panel, then the vault in the sidebar.
    func pickFolder(then shown: @escaping (Vault) -> Void = { _ in }) {
        guard let host = DebugPresenter.topViewController() else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        let delegate = DocumentPickerDelegate { [weak self] urls in
            guard let url = urls.first else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                switch self.add(url) {
                case .success(let v): shown(v)
                case .failure(.library): Self.alert("This folder holds Betternotes\u{2019} own library, or is inside it. Its notes are already in Documents.", on: host)
                case .failure(.nested): Self.alert("This folder is inside a vault that is already open, or holds one.", on: host)
                case .failure: Self.alert("The folder could not be opened.", on: host)
                }
            }
        }
        DocumentPickerDelegate.attach(delegate, to: picker)
        SavePanel.show(picker, on: host)
    }

    static func alert(_ message: String, on host: UIViewController?) {
        guard let host = host ?? DebugPresenter.topViewController() else { return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        host.present(a, animated: true)
    }

    // MARK: Changing files

    enum FileError: Error { case badName, exists, failed }

    /// A new empty note in `folder` (vault path; "" at the top), named "Untitled" (then "Untitled 1").
    func newNote(in v: Vault, folder: String) async throws -> URL {
        let dir = folder.isEmpty ? v.url : v.url.appending(path: folder, directoryHint: .isDirectory)
        let made = try await MarkdownNotes.create(in: dir, title: "Untitled", io: PackageIO(label: "nib.vault-files"))
        filesChanged(v)
        return made
    }

    /// Renames a note or folder in place. A note's new name gets `.md` back when typed without it. Links to it in the
    /// vault follow, after the same question as in the library (`VaultLinkUpdater`); open tabs follow too.
    func rename(_ node: VaultFolder.Node, in v: Vault, to typed: String, store: LibraryStore?) async throws {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if node.isNote, !VaultPath.isNote(name) { name += ".md" }
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else { throw FileError.badName }
        let newPath = VaultPath.join(VaultPath.folder(of: node.path), name)
        guard newPath != node.path else { return }
        let from = v.url.appending(path: node.path, directoryHint: node.isFolder ? .isDirectory : .notDirectory)
        let to = v.url.appending(path: newPath, directoryHint: node.isFolder ? .isDirectory : .notDirectory)
        // A case-only rename is the same file on a case-insensitive disk.
        if FileManager.default.fileExists(atPath: to.path), node.path.lowercased() != newPath.lowercased() {
            throw FileError.exists
        }
        try await Self.coordinatedMove(from, to)
        store?.followVaultMove(vault: v.id, from: node.path, to: newPath)
        revision += 1
        VaultLinkUpdater.moved(from: node.path, to: newPath, vault: library(v))
    }

    /// Deletes as the vault says (`.obsidian/app.json`, `trashOption`): into the vault's `.trash` folder, or the
    /// system Trash (Mac). Obsidian's "delete for good" is taken as the system Trash here: Betternotes never removes a
    /// person's file for good. On the iPad and iPhone it always goes to `.trash`.
    /// Returns where it went.
    @discardableResult
    func delete(_ node: VaultFolder.Node, in v: Vault) async throws -> String {
        let url = v.url.appending(path: node.path, directoryHint: node.isFolder ? .isDirectory : .notDirectory)
        // An open note saves its last typing first; its tab then closes when the file leaves (a move into `.trash` is
        // taken as a delete by the editor).
        for editor in MarkdownNoteViewController.openEditors(under: url) { try? await editor.saveNow() }
        let option = VaultFolder.trash(appJSON: try? Data(contentsOf: v.url.appending(path: ".obsidian/app.json")))
        #if targetEnvironment(macCatalyst)
        let systemTrash = option != .local
        #else
        let systemTrash = false // no Trash the person can open: the vault's own `.trash`
        #endif
        if systemTrash, let gone = try? await Self.coordinatedTrash(url) {
            filesChanged(v)
            return gone
        }
        let path = VaultFolder.trashPath(for: node.path, isFolder: node.isFolder) { FileManager.default.fileExists(atPath: v.url.appending(path: $0).path) }
        let trash = v.url.appending(path: ".trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try await Self.coordinatedMove(url, v.url.appending(path: path, directoryHint: node.isFolder ? .isDirectory : .notDirectory))
        filesChanged(v)
        return path
    }

    private nonisolated static func coordinatedMove(_ from: URL, _ to: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            var error: NSError?
            var failure: Error?
            // The move is announced on the coordinator that coordinates it (another one raises an exception).
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing,
                                   error: &error) { a, b in
                do {
                    coordinator.item(at: a, willMoveTo: b)
                    try FileManager.default.moveItem(at: a, to: b)
                    coordinator.item(at: a, didMoveTo: b)
                } catch { failure = error }
            }
            if let e = error ?? failure { throw e }
        }.value
    }

    private nonisolated static func coordinatedTrash(_ url: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            var error: NSError?
            var result: Result<String, Error> = .failure(FileError.failed)
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { u in
                do {
                    var out: NSURL?
                    try FileManager.default.trashItem(at: u, resultingItemURL: &out)
                    result = .success(out?.path ?? "Trash")
                } catch { result = .failure(error) }
            }
            if let error { throw error }
            return try result.get()
        }.value
    }
}

extension LibraryStore {
    /// The URL a tab names: a vault note, or the library's own (`url(of:)`).
    func vaultURL(ofTab path: String) -> URL? { OpenVaults.shared.url(ofTab: path) }

    /// A note or folder in an opened vault was renamed by Betternotes: its open tabs follow.
    func followVaultMove(vault id: String, from old: String, to new: String) {
        let oldTab = VaultFolder.tabPath(id: id, path: old)
        for seam in liveSeams {
            var tabs = seam.tabs
            for tab in tabs.tabs where tab.path == oldTab || tab.path.hasPrefix(oldTab + "/") {
                let path = VaultFolder.tabPath(id: id, path: new) + tab.path.dropFirst(oldTab.count)
                tabs.update(tab.id, path: path, title: VaultPath.title(of: VaultPath.name(of: path)))
            }
            if tabs != seam.tabs { seam.tabs = tabs }
        }
    }
}
