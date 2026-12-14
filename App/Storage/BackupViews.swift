import NibImportWording
import SwiftUI
import UniformTypeIdentifiers
import NibStore
import NibFormat
import NibPerf

/// `Cloud & Backup`: Storage (where notebooks
/// live; iCloud Drive sync itself is a separate track), `Manual Backup Documents`, `Automatic Backup`,
/// and Nib's safety copies: snapshots and recovered pages.
/// The library opens it from the app menu as its own sheet: `.cloudBackupSheet(isPresented:store:storage:)`.
struct BackupSettingsView: View {
    let store: LibraryStore
    let storage: StorageSession
    /// True when shown as its own sheet (from the app menu), so it gets the root page's title bar.
    var standalone = false
    @State private var auto = AutoBackup.shared

    var body: some View {
        List {
            Section {
                SettingsValueLink(title: "Storage", value: store.root.mode == .iCloud ? "iCloud Drive" : "On This \(StorageMode.deviceName)",
                                  identifier: "backup.storage") {
                    StorageSettingsView(store: store, storage: storage, embedded: true)
                }
            } footer: {
                Text("Where your notebooks are kept. With iCloud Drive they sync to your other devices.")
            }
            Section {
                NavigationLink("Manual Backup Documents") { ManualBackupView(store: store) }
                    .accessibilityIdentifier("backup.manual")
                SettingsValueLink(title: "Automatic Backup", value: auto.isEnabled ? "Weekly" : "Disabled",
                                  identifier: "backup.automatic") {
                    AutomaticBackupView(store: store)
                }
            } footer: {
                Text("When enabled, Betternotes saves a copy of your whole library to a folder you choose once a week.")
            }
            // The notebook import was its own Settings page until the tabs were cut to six; the
            // sheet from the app menu leaves it out (the library menu has its own row).
            if !standalone {
                Section("Import") {
                    SettingsLink(ImportWording.importTitle) {
                        LibraryImportView(store: store).settingsPage(ImportWording.importTitle)
                    }
                    .accessibilityIdentifier("settings.libraryImport")
                }
            }
            Section {
                NavigationLink("Snapshots") { SnapshotsView(store: store) }
                    .accessibilityIdentifier("backup.snapshots")
                NavigationLink("Recovered Pages") { RecoveredPagesView(store: store) }
                    .accessibilityIdentifier("backup.recovered")
            } header: {
                Text("Safety Copies")
            } footer: {
                Text("Betternotes keeps recent copies of each notebook on this \(StorageMode.deviceName), and pages it could not save. Restoring makes a new notebook; nothing is replaced.")
            }
            // A section gap before the `Safety Copies` header (applies on both
            // sides of the section; this is the last one).
            .listSectionSpacing(24)
        }
        .settingsPage(standalone ? "Storage and Backup" : "Storage")
    }
}

extension View {
    /// Cloud & Backup as its own sheet.
    func cloudBackupSheet(isPresented: Binding<Bool>, store: LibraryStore, storage: StorageSession) -> some View {
        sheet(isPresented: isPresented) {
            CloudBackupSheet(store: store, storage: storage).settingsSheetSizing()
        }
    }
}

struct CloudBackupSheet: View {
    let store: LibraryStore
    let storage: StorageSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { BackupSettingsView(store: store, storage: storage, standalone: true) }
            .environment(\.settingsDismiss, SettingsDismiss { dismiss() })
    }
}

// MARK: Manual backup

/// `Manual Backup Documents`: the whole library as one `.zip` in Files, and restore from one.
struct ManualBackupView: View {
    let store: LibraryStore
    @State private var working: String?
    @State private var archive: URL?
    @State private var exporting = false
    @State private var importing = false
    @State private var message: (title: String, text: String)?

    var body: some View {
        List {
            Section {
                Button("Back Up Library") { Task { await backUp() } }
                    .disabled(working != nil)
                    .accessibilityIdentifier("backup.backUpNow")
            } footer: {
                Text("Saves every note and folder as one .zip file in Files. Notes inside stay in the open Betternotes format, and Markdown notes stay plain .md files.")
            }
            Section {
                Button("Restore from Backup\u{2026}") { importing = true }
                    .disabled(working != nil)
                    .accessibilityIdentifier("backup.restore")
            } footer: {
                Text("Restored notes go to a new folder named \u{201C}Restored\u{201D} with today\u{2019}s date. Nothing in your library is replaced.")
            }
            if let working {
                Section {
                    HStack(spacing: 12) { ProgressView(); Text(working) }
                        .accessibilityIdentifier("backup.progress")
                }
            }
        }
        .settingsPage("Manual Backup")
        .fileMover(isPresented: $exporting, file: archive) { result in
            if case .failure(let e) = result { message = ("Backup Not Saved", e.localizedDescription) }
            cleanUp()
        } onCancellation: {
            cleanUp()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            guard case .success(let url) = result else { return }
            Task { await restore(url) }
        }
        .alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message?.text ?? "")
        }
    }

    private func backUp() async {
        working = "Preparing backup\u{2026}"
        defer { working = nil }
        let documents = store.root.documents
        let dest = FileManager.default.temporaryDirectory.appending(path: "Backup-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: LibraryBackup.archiveName())
        let interval = Perf.begin("backup.manual")
        do {
            try await Task.detached(priority: .userInitiated) {
                try await LibraryBackup.makeArchive(of: documents, to: dest)
            }.value
            interval.end()
            archive = dest
            exporting = true
        } catch {
            interval.end()
            message = ("Backup Failed", error.localizedDescription)
        }
    }

    private func cleanUp() {
        if let archive { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
        archive = nil
    }

    private func restore(_ url: URL) async {
        working = "Restoring\u{2026}"
        defer { working = nil }
        let root = store.root
        do {
            let report = try await Task.detached(priority: .userInitiated) { () throws -> LibraryBackup.RestoreReport in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // Read a local copy: the picked file may be in another app's or a cloud folder.
                let temp = FileManager.default.temporaryDirectory.appending(path: "restore-\(UUID().uuidString).zip")
                defer { try? FileManager.default.removeItem(at: temp) }
                try await PackageIO(label: "nib.restore").read(url, timeout: .seconds(600)) { u in
                    try FileManager.default.copyItem(at: u, to: temp)
                }
                return try await LibraryBackup.restore(temp, root: root)
            }.value
            await store.reload()
            message = ("Backup Restored",
                       "\(report.notes) note\(report.notes == 1 ? "" : "s") restored to the folder \u{201C}\(report.folder)\u{201D}."
                       + (report.skipped == 0 ? "" : " \(report.skipped) damaged item\(report.skipped == 1 ? "" : "s") could not be restored."))
        } catch {
            message = ("Restore Failed", error.localizedDescription)
        }
    }
}

// MARK: Automatic backup

/// `Automatic Backup`: the `Auto Backup` switch, the folder, the last backup.
struct AutomaticBackupView: View {
    let store: LibraryStore
    @State private var auto = AutoBackup.shared
    @State private var choosing = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Toggle("Auto Backup", isOn: Binding(get: { auto.isEnabled }, set: { on in
                    auto.isEnabled = on
                    if on && auto.folderName == nil { choosing = true }
                }))
                .accessibilityIdentifier("backup.autoToggle")
            } footer: {
                Text("Once a week, when you open Betternotes, your whole library is saved as a .zip to the folder below, such as iCloud Drive or a USB drive. The newest \(AutoBackup.keep) backups are kept.")
            }
            if auto.isEnabled {
                Section {
                    Button { choosing = true } label: {
                        LabeledContent("Backup Folder", value: auto.folderName ?? "Choose\u{2026}")
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("backup.folder")
                    LabeledContent("Last Backup",
                                   value: auto.lastBackup.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
                        .accessibilityIdentifier("backup.last")
                    Button(auto.isRunning ? "Backing Up\u{2026}" : "Back Up Now") {
                        Task { await auto.run(store: store) }
                    }
                    .disabled(auto.isRunning || auto.folderName == nil)
                    .accessibilityIdentifier("backup.autoNow")
                } footer: {
                    if let e = auto.lastError { Text(e).foregroundStyle(.red) }
                }
            }
        }
        .settingsPage("Automatic Backup")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                do { try auto.setFolder(url) } catch { self.error = error.localizedDescription }
            case .failure(let e):
                error = e.localizedDescription
            }
        }
        .alert("Folder Not Available", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }
}

// MARK: Snapshots

/// Snapshots by notebook, newest first. Restoring copies one into the library as a new notebook.
struct SnapshotsView: View {
    let store: LibraryStore
    @State private var groups: [(id: String, title: String, snapshots: [SnapshotInfo])]?
    @State private var pending: (SnapshotInfo, String)?
    @State private var message: String?
    /// A snapshot of a locked notebook: the library's unlock sheet, then the restore runs again.
    @State private var unlock: UnlockRequest?

    var body: some View {
        List {
            if let groups {
                ForEach(groups, id: \.id) { g in
                    Section(g.title) {
                        ForEach(g.snapshots, id: \.folder) { s in
                            Button { pending = (s, g.title) } label: {
                                LabeledContent {
                                    Text(ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .file))
                                } label: {
                                    Text(s.date.formatted(date: .abbreviated, time: .shortened))
                                    Text(Self.reason(s.reason)).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier("snapshot.\(g.title)")
                        }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        // The empty state is centred in the page like Custom Words',
        // not a list row near the top.
        .overlay {
            if groups?.isEmpty == true {
                SettingsEmptyState(symbol: "snapshots", title: "No Snapshots",
                                   message: "Betternotes makes a snapshot when you open a notebook and every few minutes while you write.")
            }
        }
        .settingsPage("Snapshots")
        .task { await load() }
        .confirmationDialog("Restore this snapshot as a new notebook?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
            Button("Restore a Copy") { if let (s, t) = pending { Task { await restore(s, title: t) } } }
        } message: {
            Text("The copy appears at the top of your library. The notebook it came from is not changed.")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .sheet(item: $unlock) { request in UnlockSheet(store: store, request: request) }
    }

    static func reason(_ r: SnapshotReason) -> String {
        switch r {
        case .sessionStart: "When opened"
        case .periodic: "While writing"
        case .beforeConflict: "Before a sync conflict"
        case .beforeMigration: "Before moving to iCloud Drive"
        case .manual: "Manual"
        case .beforeInkConversion: "Before converting ink to Nib Ink"
        }
    }

    private func load() async {
        let root = store.root
        let titles = Dictionary(store.items.compactMap { i in i.notebookID.map { ($0, i.title) } },
                                uniquingKeysWith: { a, _ in a })
        let all = await SnapshotStore(root: root).listAll()
        let grouped = await Task.detached(priority: .userInitiated) {
            Dictionary(grouping: all, by: \.notebookID).map { id, snaps in
                let sorted = snaps.sorted { $0.date > $1.date }
                let title = titles[id] ?? sorted.first.flatMap(RecoveryBrowser.title(of:)) ?? "Untitled"
                return (id: id, title: title, snapshots: sorted)
            }.sorted { ($0.snapshots.first?.date ?? .distantPast) > ($1.snapshots.first?.date ?? .distantPast) }
        }.value
        groups = grouped
    }

    private func restore(_ s: SnapshotInfo, title: String) async {
        do {
            let url = try await RecoveryBrowser.restore(s, title: title, root: store.root)
            await store.reload()
            message = "Restored as \u{201C}\(url.deletingPathExtension().lastPathComponent)\u{201D}."
        } catch PackageLockError.locked {
            // The snapshot is sealed with its locked notebook's key: unlock that notebook, then restore.
            guard let item = store.items.first(where: { $0.notebookID == s.notebookID }) else {
                message = DocumentLockCenter.message(for: PackageLockError.locked)
                return
            }
            unlock = UnlockRequest(target: .notebook(item.url), title: "Unlock \u{201C}\(title)\u{201D}",
                                   message: "This snapshot belongs to a locked notebook. Unlock it to restore a copy.") { _ in
                Task { await restore(s, title: title) }
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: Recovered pages

/// Pages Nib could not save into their notebook (kept in `Recovered/`): restore them as a new notebook
/// or delete them.
struct RecoveredPagesView: View {
    let store: LibraryStore
    @State private var groups: [RecoveryBrowser.RecoveredGroup]?
    @State private var message: String?
    @State private var confirmDelete: RecoveryBrowser.RecoveredGroup?

    private func title(_ g: RecoveryBrowser.RecoveredGroup) -> String {
        store.items.first { $0.notebookID == g.notebookID }?.title ?? "Deleted Notebook"
    }

    var body: some View {
        List {
            if let groups {
                ForEach(groups) { g in
                    Section {
                        LabeledContent(title(g), value: "\(g.inkFiles.count) page\(g.inkFiles.count == 1 ? "" : "s")")
                        Button("Restore as New Notebook") { Task { await restore(g) } }
                            .disabled(g.inkFiles.isEmpty)
                            .accessibilityIdentifier("recovered.restore")
                        Button("Delete", role: .destructive) { confirmDelete = g }
                    } footer: {
                        Text(g.newest.formatted(date: .abbreviated, time: .shortened))
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .overlay {
            if groups?.isEmpty == true {
                SettingsEmptyState(symbol: "checkmark.shield", title: "No Recovered Pages",
                                   message: "When a page cannot be saved into its notebook, Betternotes keeps it here.")
            }
        }
        .settingsPage("Recovered Pages")
        .task { await load() }
        .confirmationDialog("Delete these recovered pages?", isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let g = confirmDelete { try? RecoveryBrowser.delete(g) }
                Task { await load() }
            }
        } message: {
            Text("This cannot be undone.")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func load() async {
        let root = store.root
        groups = await Task.detached(priority: .userInitiated) { RecoveryBrowser.recoveredGroups(root: root) }.value
    }

    private func restore(_ g: RecoveryBrowser.RecoveredGroup) async {
        do {
            let url = try await RecoveryBrowser.restore(g, title: title(g), root: store.root)
            await store.reload()
            message = "Restored as \u{201C}\(url.deletingPathExtension().lastPathComponent)\u{201D}. The recovered copy stays here until you delete it."
        } catch {
            message = error.localizedDescription
        }
    }
}
