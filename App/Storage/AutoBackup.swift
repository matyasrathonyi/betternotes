import Foundation
import UIKit
import NibStore
import NibPerf

/// Weekly automatic backup (`Automatic Backup`): once a week, when the app comes
/// to the foreground, the whole library is zipped into a folder the user picked (Files: iCloud Drive,
/// a USB drive, another app's folder). The newest `keep` archives stay; older `Betternotes Backup *.zip` go.
/// Skipped in Low Power Mode and under serious thermal pressure (tried again next time).
@MainActor @Observable
final class AutoBackup {
    static let shared = AutoBackup()

    static let interval: TimeInterval = 7 * 86_400
    static let keep = 4

    private let defaults = UserDefaults.standard
    private let prefix = "autoBackup" + DebugIsolation.suffix

    private(set) var isRunning = false
    /// Bumped when a setting changes so views refresh.
    private(set) var revision = 0

    var isEnabled: Bool {
        get { _ = revision; return defaults.bool(forKey: "\(prefix).enabled") }
        set { defaults.set(newValue, forKey: "\(prefix).enabled"); revision += 1 }
    }

    var lastBackup: Date? {
        get { _ = revision; return defaults.object(forKey: "\(prefix).last") as? Date }
        set { defaults.set(newValue, forKey: "\(prefix).last"); revision += 1 }
    }

    var lastError: String? {
        get { _ = revision; return defaults.string(forKey: "\(prefix).error") }
        set { defaults.set(newValue, forKey: "\(prefix).error"); revision += 1 }
    }

    /// The chosen folder's name, for the row.
    var folderName: String? {
        get { _ = revision; return defaults.string(forKey: "\(prefix).folderName") }
    }

    private var bookmark: Data? { defaults.data(forKey: "\(prefix).bookmark") }

    /// Remembers a folder picked in Files (security-scoped bookmark).
    func setFolder(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if targetEnvironment(macCatalyst)
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        defaults.set(data, forKey: "\(prefix).bookmark")
        defaults.set(url.lastPathComponent, forKey: "\(prefix).folderName")
        revision += 1
    }

    private func resolveFolder() -> URL? {
        guard let bookmark else { return nil }
        var stale = false
        #if targetEnvironment(macCatalyst)
        let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil,
                           bookmarkDataIsStale: &stale)
        #else
        let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        #endif
        if let url, stale { try? setFolder(url) }
        return url
    }

    /// True when a backup is due now.
    static func isDue(enabled: Bool, hasFolder: Bool, last: Date?, now: Date = Date()) -> Bool {
        guard enabled, hasFolder else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval || last > now
    }

    /// From the library's foreground: backs up when a week has passed.
    func runIfDue(store: LibraryStore) {
        guard Self.isDue(enabled: isEnabled, hasFolder: bookmark != nil, last: lastBackup) else { return }
        let info = ProcessInfo.processInfo
        guard !info.isLowPowerModeEnabled, info.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
        Task { await run(store: store) }
    }

    /// Backs up now into the chosen folder.
    func run(store: LibraryStore) async {
        guard !isRunning, let folder = resolveFolder() else {
            if resolveFolder() == nil, isEnabled { lastError = "Choose a backup folder again." }
            return
        }
        isRunning = true
        defer { isRunning = false }
        let app = UIApplication.shared
        let task = app.beginBackgroundTask(withName: "Nib weekly backup")
        defer { if task != .invalid { app.endBackgroundTask(task) } }
        let documents = store.root.documents
        let name = LibraryBackup.archiveName()
        let keep = Self.keep
        let interval = Perf.begin("backup.weekly")
        do {
            try await Task.detached(priority: .utility) {
                let scoped = folder.startAccessingSecurityScopedResource()
                defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                let temp = FileManager.default.temporaryDirectory.appending(path: "backup-\(UUID().uuidString).zip")
                defer { try? FileManager.default.removeItem(at: temp) }
                try await LibraryBackup.makeArchive(of: documents, to: temp)
                let io = PackageIO(label: "nib.backup-write")
                let dest = folder.appending(path: name)
                // Same day: replace that day's archive.
                try await io.write(dest, options: .forReplacing) { u in
                    if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
                    try FileManager.default.copyItem(at: temp, to: u)
                }
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                for old in LibraryBackup.archivesToPrune(in: names, keep: keep) {
                    _ = try? await io.write(folder.appending(path: old), options: .forDeleting) { u in
                        try FileManager.default.removeItem(at: u)
                    }
                }
            }.value
            lastBackup = Date()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        interval.end()
    }
}
