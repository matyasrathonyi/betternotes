import SwiftUI
import NibStore

/// The window's content before and around the library: the launch decision, the "iCloud is off"
/// and "account changed" screens, then the library for the decided root.
struct StorageGate: View {
    let storage: StorageSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingOpen = PendingNotebookOpen()

    var body: some View {
        Group {
            if let store = storage.store {
                RootView(store: store, storage: storage)
                    .id(ObjectIdentifier(store))
                    .onAppear {
                        PerfHarness.libraryShown()
                        StorageSession.current = storage
                    }
                    // Weekly automatic backup, a few seconds after the library is up (never at launch).
                    .task(id: scenePhase) {
                        guard scenePhase == .active else { return }
                        try? await Task.sleep(for: .seconds(5))
                        AutoBackup.shared.runIfDue(store: store)
                    }
            } else if storage.isResolving {
                OpeningLibraryView()
            } else if let notice = storage.notice {
                StorageNoticeView(storage: storage, notice: notice)
            } else {
                ContentUnavailableView {
                    Label { Text("Storage Unavailable") } icon: { StoragePicture(asset: "storage-unavailable") }
                } description: {
                    Text(storage.setupError ?? "The notebook folder could not be prepared.")
                }
                    .accessibilityIdentifier("storage.error")
            }
        }
        .onAppear { LaunchTrace.mark("launch.firstFrame") }
        .environment(\.pendingNotebookOpen, pendingOpen)
        // Open in New Window: this window was made for one notebook.
        .onContinueUserActivity(WindowOpener.openNotebookActivity) { activity in
            pendingOpen.relativePath = activity.userInfo?[WindowOpener.pathKey] as? String
        }
        // Shortcuts, quick actions, nib:// links, Spotlight.
        .modifier(SystemRequestsHandler(storage: storage, pendingOpen: pendingOpen))
        .task { await storage.start() }
    }
}

/// While the library's root is decided and its saved listing read: plain background, and "Opening Library" only
/// when that takes long (so a launch does not flash a spinner before the library).
private struct OpeningLibraryView: View {
    @State private var showsProgress = false

    var body: some View {
        ZStack {
            if showsProgress { ProgressView("Opening Library") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("storage.resolving")
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            showsProgress = true
        }
    }
}

/// The library is in iCloud but iCloud is not available now, or the Apple ID changed. Never an
/// empty local library in its place.
struct StorageNoticeView: View {
    let storage: StorageSession
    let notice: StorageNotice
    @State private var confirmLocal = false

    var body: some View {
        VStack(spacing: 20) {
            switch notice {
            case .accountChanged:
                ContentUnavailableView {
                    Label { Text("iCloud Account Changed") } icon: { StoragePicture(asset: "storage-account-changed") }
                } description: {
                    Text("This device is signed in with a different Apple Account than last time. Betternotes keeps each account's notebooks apart. The notebooks of the other account are safe in its iCloud Drive.")
                }
                Button("Use This Account\u{2019}s Library") { Task { await storage.acceptAccountChange() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("storage.acceptAccount")
            default:
                ContentUnavailableView {
                    Label { Text("iCloud Drive Is Off") } icon: { StoragePicture(asset: "storage-icloud-off") }
                } description: {
                    Text("Your notebooks are in iCloud Drive and are safe there. Turn on iCloud Drive for Betternotes in Settings, or use Betternotes on this device only for now.")
                }
                Button("Try Again") { Task { await storage.retry() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("storage.retry")
                Button("Use Betternotes on This Device Only") { confirmLocal = true }
                    .accessibilityIdentifier("storage.useLocal")
            }
        }
        .padding(24)
        .confirmationDialog("Use Betternotes on this device only?", isPresented: $confirmLocal, titleVisibility: .visible) {
            Button("Use This Device Only") { storage.useLocal() }
        } message: {
            Text("New notebooks stay on this device. Your iCloud notebooks are not changed, and you can switch back in Storage settings.")
        }
    }
}

/// The Line and wash picture over a storage screen's title (a still). Its height is fixed,
/// so nothing moves when the still arrives; it is decorative (the title says it), and smaller at accessibility text
/// sizes and in short windows so the text and buttons stay in view.
private struct StoragePicture: View {
    let asset: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize

    var body: some View {
        let small = typeSize.isAccessibilitySize || verticalSize == .compact
        InkStill(asset, accessibilityLabel: "")
            .frame(maxWidth: small ? 200 : 300)
            .frame(height: small ? 90 : 150)
    }
}

extension StorageMode {
    /// "iCloud Drive" or "On This iPad" / "On This Mac" / "On This iPhone".
    var label: String {
        switch self {
        case .iCloud: "iCloud Drive"
        case .local: "On This \(Self.deviceName)"
        }
    }

    var symbol: String {
        switch self {
        case .iCloud: "icloud"
        case .local: Self.deviceName == "Mac" ? "laptopcomputer" : (Self.deviceName == "iPhone" ? "iphone" : "ipad")
        }
    }

    static var deviceName: String {
        #if targetEnvironment(macCatalyst)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad"
        #endif
    }
}

/// Storage settings: the mode toggle, and what to do with notebooks in the device-only library.
struct StorageSettingsView: View {
    let store: LibraryStore
    let storage: StorageSession
    /// Pushed inside Settings > Cloud & Backup: no own navigation stack or Done button.
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @State private var confirmMove = false

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack {
                content.toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
        }
    }

    private var content: some View {
            Form {
                Section {
                    Toggle("Store Notebooks in iCloud Drive", isOn: Binding(
                        get: { store.root.mode == .iCloud },
                        set: { on in
                            dismiss()
                            Task { if on { await storage.useICloud() } else { storage.useLocal() } }
                        }))
                    .disabled(!storage.canSwitch || (store.root.mode == .local && !storage.canUseICloud))
                    .accessibilityIdentifier("storage.toggle")
                    if store.root.mode == .iCloud { UploadStatusLine(store: store) }
                } header: {
                    Text("Storage")
                } footer: {
                    Text(footer)
                }
                if store.root.mode == .iCloud, store.localNotebookCount > 0 {
                    Section {
                        Button("Move to iCloud Drive") { confirmMove = true }
                            .accessibilityIdentifier("storage.migrate.move")
                        Button("Copy to iCloud Drive (Keep Both)") {
                            Task { await store.migrateLocalLibrary(.copy) }
                            dismiss()
                        }
                        .accessibilityIdentifier("storage.migrate.copy")
                    } header: {
                        Text("On This \(StorageMode.deviceName)")
                    } footer: {
                        Text("\(store.localNotebookCount) notebook\(store.localNotebookCount == 1 ? " is" : "s are") still stored only on this \(StorageMode.deviceName). Move takes them to iCloud Drive and checks every file afterwards. Copy leaves them here too.")
                    }
                    .disabled(store.isMigrating)
                }
            }
            .navigationTitle("Storage")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Move \(store.localNotebookCount) notebooks to iCloud Drive?", isPresented: $confirmMove,
                                titleVisibility: .visible) {
                Button("Move to iCloud Drive") {
                    Task { await store.migrateLocalLibrary(.move) }
                    dismiss()
                }
            } message: {
                Text("They will sync to your other devices. Betternotes keeps a copy on this \(StorageMode.deviceName) before moving each one.")
            }
    }

    private var footer: String {
        if !storage.canSwitch { return "Close open notebooks to change where notebooks are stored." }
        switch store.root.mode {
        case .iCloud:
            return "Notebooks are in iCloud Drive > Betternotes and sync to your devices signed in to the same Apple Account. Turning this off shows the notebooks stored on this \(StorageMode.deviceName); your iCloud notebooks stay in iCloud."
        case .local:
            if storage.notice == .buildHasNoICloud { return "This build of Betternotes has no iCloud container, so notebooks are stored on this \(StorageMode.deviceName)." }
            if !storage.canUseICloud { return "iCloud Drive is not available. Sign in to iCloud and turn on iCloud Drive in Settings to sync notebooks." }
            return "Notebooks are stored only on this \(StorageMode.deviceName). Turn this on to keep them in iCloud Drive; Betternotes then offers to move these notebooks there."
        }
    }
}

/// The one line under the Storage toggle in iCloud mode: whether every notebook is in iCloud.
private struct UploadStatusLine: View {
    let store: LibraryStore

    var body: some View {
        let summary = UploadSummary.of(store.items.filter(\.isNotebook).map(\.entry.shownUploadState))
        Label(summary.text, systemImage: symbol(summary))
            .font(.subheadline)
            .foregroundStyle(summary.isFailure ? Color.orange : Color.secondary)
            .accessibilityIdentifier("storage.uploadStatus")
    }

    private func symbol(_ s: UploadSummary) -> String {
        switch s {
        case .allUploaded: "checkmark.icloud"
        case .uploading: "icloud.and.arrow.up"
        case .failed: "exclamationmark.icloud"
        case .checking: "icloud"
        }
    }
}

private extension UploadSummary {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

extension LibraryEntry {
    /// The upload state the library shows. DEBUG `-NibFakeUploadState uploaded|uploading|waiting|error`
    /// shows that state on every notebook (screenshots and checks with `-NibFakeICloud`, whose plain
    /// folder iCloud never reports on).
    var shownUploadState: UploadState? {
        #if DEBUG
        if kind == .notebook, let fake = Self.fakeUploadState { return fake }
        #endif
        return uploadState
    }

    #if DEBUG
    private static let fakeUploadState: UploadState? = {
        switch UserDefaults.standard.string(forKey: "NibFakeUploadState") {
        case "uploaded": .uploaded
        case "uploading": .uploading
        case "waiting": .waiting
        case "error": .error
        default: nil
        }
    }()
    #endif
}

/// Library banner: migration offer, kept conflict versions, migration results.
struct StorageBanner: View {
    let store: LibraryStore
    let openSettings: () -> Void
    @AppStorage("storage.migrationOfferDismissed") private var dismissedCount = 0

    var body: some View {
        if let notice = store.notice {
            bar(icon: "checkmark.icloud", text: notice) { store.notice = nil }
                .accessibilityIdentifier("storage.notice")
        } else if store.isMigrating {
            HStack(spacing: 10) {
                ProgressView()
                Text("Moving notebooks to iCloud Drive\u{2026}").font(.subheadline)
                Spacer()
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
        } else if store.root.mode == .iCloud, store.localNotebookCount > 0, dismissedCount != store.localNotebookCount {
            HStack(spacing: 10) {
                Image(systemName: "icloud.and.arrow.up").fontWeight(.light)
                Text("\(store.localNotebookCount) notebook\(store.localNotebookCount == 1 ? " is" : "s are") stored only on this \(StorageMode.deviceName).")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Button("Options\u{2026}", action: openSettings)
                    .accessibilityIdentifier("storage.migrate.options")
                Button { dismissedCount = store.localNotebookCount } label: { Image(systemName: "xmark").fontWeight(.light) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Not Now")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
            .accessibilityIdentifier("storage.migrate.banner")
        }
    }

    private func bar(icon: String, text: String, close: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).fontWeight(.light)
            Text(text).font(.subheadline)
            Spacer(minLength: 8)
            Button(action: close) { Image(systemName: "xmark").fontWeight(.light) }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }
}
