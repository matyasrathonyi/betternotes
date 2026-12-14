import Foundation
import NibEditing
import Observation
import NibStore

/// Decides where notebooks live for this launch and owns the library for that root.
///
/// iCloud Drive when an iCloud account and the container are available, the app's Documents
/// folder otherwise (`StorageLocator`). The root is decided once and
/// only changes when the user switches in Storage settings; it never flips by itself. In iCloud
/// mode the listing comes from `LibraryMonitor` (one NSMetadataQuery) combined with a coordinated
/// directory walk. Nothing else in the app reads storage paths directly.
@MainActor @Observable
final class StorageSession {
    /// The session of the window that showed its library last (DEBUG presenters, Mac menu commands).
    static weak var current: StorageSession?
    /// `-NibStorageRoot <path>`: a local library in that folder (UI tests and Catalyst checks).
    /// A relative path resolves inside the app's temporary directory.
    static let rootArgument = "-NibStorageRoot"
    /// DEBUG `-NibICloudTestFolder <name>`: iCloud mode keeps notebooks in
    /// `<container>/Documents/<name>/`, and the local library, state and caches in
    /// `<temporary>/<name>/`, so a check never touches the real libraries.
    static let testFolderArgument = "-NibICloudTestFolder"
    /// DEBUG `-NibFakeICloud <name>`: iCloud mode on a plain folder, `<temporary>/<name>/Container`,
    /// with a fake identity token, for checking the iCloud code paths (listing, gather gate,
    /// migration, settings) on a build without the iCloud entitlement. Nothing syncs.
    static let fakeICloudArgument = "-NibFakeICloud"

    let locator: StorageLocator?
    let monitor = LibraryMonitor()
    private(set) var store: LibraryStore?
    private(set) var isResolving = true
    private(set) var setupError: String?
    /// A forced local root from `-NibStorageRoot`.
    private let fixedRoot: StorageRoot?
    /// `-NibFakeICloud`: the container is a plain folder, so migration moves without `setUbiquitous`.
    private let fakeContainer: Bool

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        // The first app code that runs (NibApp's property initializers come before its init).
        LaunchTrace.mark("launch.main")
        defer { LaunchTrace.mark("launch.sessionCreated") }
        LibraryLoadMeter.start()
        monitor.onRead = { LibraryLoadMeter.batch(ms: $0, items: $1, notUploaded: $2, shown: $3) }
        monitor.onSkip = { LibraryLoadMeter.skipped() }
        // Battery: no listing read per batch while no window shows the library (`ListingPacer`).
        monitor.pacer = ListingPacer(pausesWhileHidden: !LibraryStore.listingWhileHidden)
        if let base = Self.argument(Self.rootArgument, arguments).map(Self.resolve) {
            fixedRoot = .local(documents: base.appending(path: "Documents", directoryHint: .isDirectory),
                               applicationSupport: base.appending(path: "Support", directoryHint: .isDirectory))
            locator = nil
            fakeContainer = false
            return
        }
        fixedRoot = nil
        let fm = FileManager.default
        var testFolder: String?
        var environment = StorageLocator.Environment.live
        var containerID = StorageLocator.bundleContainerID()
        var fake = false
        #if DEBUG
        testFolder = Self.argument(Self.testFolderArgument, arguments)
        if let name = Self.argument(Self.fakeICloudArgument, arguments) {
            let container = fm.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
                .appending(path: "Container", directoryHint: .isDirectory)
            try? fm.createDirectory(at: container, withIntermediateDirectories: true)
            environment = StorageLocator.Environment(tokenData: { Data("nib-fake-icloud".utf8) },
                                                     containerURL: { _ in container })
            if (containerID ?? "").isEmpty { containerID = "iCloud.fake" }
            testFolder = testFolder ?? name
            fake = true
        }
        #endif
        fakeContainer = fake
        do {
            var documents = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            var support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            if let testFolder {
                let base = fm.temporaryDirectory.appending(path: testFolder, directoryHint: .isDirectory)
                documents = base.appending(path: "Documents", directoryHint: .isDirectory)
                support = base.appending(path: "Support", directoryHint: .isDirectory)
            }
            locator = StorageLocator(containerID: containerID, documents: documents,
                                     applicationSupport: support, environment: environment, testFolder: testFolder)
        } catch {
            locator = nil
            setupError = error.localizedDescription
        }
    }

    @ObservationIgnored private var started = false

    /// Once per launch (every window's gate calls it).
    func start() async {
        guard !started else { return }
        started = true
        LaunchTrace.mark("launch.storageStart")
        defer {
            isResolving = false
            LaunchTrace.mark("launch.storeReady")
        }
        if let fixedRoot {
            do {
                try fixedRoot.prepareLocalFolders()
                #if DEBUG || NIB_INK
                await BenchSeed.seedIfRequested(fixedRoot)
                #endif
                #if DEBUG
                await DebugSeed.seedIfRequested(fixedRoot)
                await PerfHarness.generateFixtureIfRequested(fixedRoot)
                #endif
                let prepared = LibraryStore(root: fixedRoot)
                await prepared.publishCatalog()
                store = prepared
            } catch {
                setupError = error.localizedDescription
            }
            return
        }
        guard let locator else { return }
        await locator.resolve()
        observeIdentityChanges()
        LaunchTrace.mark("launch.storageResolved")
        apply(prepared: true)
        // The library's first frame shows the saved listing with its first screenful of covers
        // (`LibraryStore.publishCatalog`, `LibraryLaunchCovers`), not an empty grid that fills in.
        if let pending = preparedStore {
            preparedStore = nil
            await pending.publishCatalog()
            store = pending
        }
    }

    /// `start`: the store made by `apply`, held back until its saved listing is in place.
    @ObservationIgnored private var preparedStore: LibraryStore?

    var mode: StorageMode? { store?.root.mode }
    var notice: StorageNotice? { locator?.notice }
    var canUseICloud: Bool { locator?.availability?.isAvailable ?? false }
    var canSwitch: Bool { locator != nil && !(store?.hasLiveEditor ?? false) }

    /// Settings: iCloud Drive. Keeps the device-only library where it is; the library then offers
    /// to move or copy its notebooks.
    func useICloud() async {
        guard let locator, canSwitch else { return }
        // Kept editors (open behind Home) close in the library they belong to, before it changes. One that cannot
        // save stays open and kept, and the library stays where it is.
        var hold: LibraryStore.KeptHold?
        if let store {
            guard let taken = await store.releaseKept() else {
                store.errorMessage = store.keptRefusal
                return
            }
            hold = taken
        }
        defer { hold?.end() }
        await locator.switchToICloud()
        apply()
    }

    /// Settings or the "iCloud is off" screen: use the device-only library. iCloud notebooks stay in iCloud.
    func useLocal() {
        guard let locator, canSwitch else { return }
        // Kept editors (open behind Home) close in the library they belong to; their closes are registered, and the
        // device-only library does not hold their files. One with work not saved stays, and the library stays.
        if let pinned = store?.pinnedKeptTitles, !pinned.isEmpty {
            store?.errorMessage = KeptNotebookBusy(unsaved: pinned).errorDescription
            return
        }
        store?.releaseKeptNow()
        locator.switchToLocal()
        apply()
    }

    func retry() async {
        guard let locator else { return }
        await locator.resolve()
        apply()
    }

    func acceptAccountChange() async {
        guard let locator else { return }
        await locator.acceptAccountChange()
        apply()
    }

    // MARK: Apple Account changes while Nib runs (plan C1)

    @ObservationIgnored private var identityTask: Task<Void, Never>?

    /// `StorageLocator.identityChanges` counts `NSUbiquityIdentityDidChange`. Watched for the rest of the launch.
    private func observeIdentityChanges() {
        guard let locator else { return }
        withObservationTracking {
            _ = locator.identityChanges
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.identityChanged()
                self?.observeIdentityChanges()
            }
        }
    }

    /// Signed out, signed in with another Apple Account, or iCloud Drive turned off while Nib runs. With the library
    /// in iCloud, every open document saves and closes first (its own safe exit: a failed save keeps it open with
    /// Retry, Keep Editing and Discard), then the root is decided again, so the existing "iCloud Account Changed" and
    /// "iCloud Drive Is Off" screens take over. The close request goes out again every 2 s for a minute, so a
    /// document opened meanwhile (opening ahead from the library, Keep Editing after a failed save) closes too; after
    /// that the library is never taken from under a document that stays open with unsaved work: the root is decided
    /// again once every document is closed. A device-only library only refreshes what Settings shows.
    private func identityChanged() {
        identityTask?.cancel()
        identityTask = Task { [weak self] in
            guard let self else { return }
            // Kept editors (open behind Home) close first; the closes of shown editors are asked for below. A kept
            // notebook with work not saved stays (pinned) until the user saves or discards it in its editor; the
            // release is tried again every 2 s.
            var keptReleased = await store?.releaseKept(hold: false) != nil || store == nil
            if store?.root.mode == .iCloud {
                let asking = ContinuousClock.now + Self.closeRequestWindow
                var lastAsk: ContinuousClock.Instant?
                var lastKeptTry = ContinuousClock.now
                // Keep editors: what keeps the change waiting is said, and asked again a minute after each answer.
                let asked = AskState()
                while store?.hasLiveEditor == true || !keptReleased {
                    let now = ContinuousClock.now
                    if now < asking, lastAsk.map({ now - $0 >= .seconds(2) }) ?? true {
                        lastAsk = now
                        NotificationCenter.default.post(name: Self.closeEditorsNotification, object: self)
                    }
                    if !keptReleased, now - lastKeptTry >= .seconds(2) {
                        lastKeptTry = now
                        keptReleased = await store?.releaseKept(hold: false) != nil || store == nil
                    }
                    // Keep editors: an orphan (its window closed, its save keeps failing) would hold the change for
                    // good: the user is asked whether to stop its save. A pinned kept notebook (work not saved) is
                    // named, to be opened and saved or discarded. Asked again a minute after each answer, and again
                    // at once when the alert could not be shown.
                    if !keptReleased, !asked.isAsking, asked.answered.map({ now - $0 >= .seconds(60) }) ?? true,
                       let store {
                        let blocked = store.keptBlocked
                        let answered: (Bool) -> Void = { onScreen in
                            asked.isAsking = false
                            // Not shown: asked again on the next pass; answered: a minute later.
                            if onScreen { asked.answered = ContinuousClock.now }
                        }
                        if !blocked.orphans.isEmpty {
                            asked.isAsking = true
                            KeptEditorPool.offerStopSaving(blocked.orphans, inside: store.root.documents,
                                                           done: { shown in answered(shown) })
                        } else if !blocked.unsaved.isEmpty {
                            asked.isAsking = true
                            KeptEditorPool.tell(title: "Notebook Not Saved",
                                                message: (blocked.errorDescription ?? "") + " The iCloud change waits for it.",
                                                shown: { shown in if !shown { answered(false) } },
                                                dismissed: { answered(true) })
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                    if Task.isCancelled { return }
                }
            }
            guard !Task.isCancelled else { return }
            await retry()
        }
    }

    /// Keep editors: the account change's question about what it waits for (`identityChanged`).
    private final class AskState {
        var isAsking = false
        var answered: ContinuousClock.Instant?
    }

    /// How long the close request is repeated after an Apple Account change.
    static let closeRequestWindow: Duration = .seconds(60)

    /// Posted when every open document must save and close (Apple Account change); `EditorTabsController` leaves
    /// for the library through the editor's own exit.
    static let closeEditorsNotification = Notification.Name("NibCloseEditorsForAccountChange")

    /// Builds the library for the locator's root. The same root keeps the same store.
    /// `prepared`: the new store goes to `preparedStore` for the caller to publish (launch).
    private func apply(prepared: Bool = false) {
        guard let locator else { return }
        guard let root = locator.root else {
            monitor.stop()
            store = nil
            return
        }
        if store?.root == root { return }
        monitor.stop()
        if root.mode == .iCloud { monitor.start(root: root) }
        let next = LibraryStore(root: root, monitor: root.mode == .iCloud ? monitor : nil,
                                localRoot: root.mode == .iCloud ? locator.localRoot : nil,
                                usesUbiquityMove: !fakeContainer)
        if prepared { preparedStore = next } else { store = next }
    }

    private static func argument(_ name: String, _ arguments: [String]) -> String? {
        // The shared rule (missing, last or empty: none), so hooks gated on a test library agree with storage.
        LaunchArguments.value(name, in: arguments)
    }

    private static func resolve(_ raw: String) -> URL {
        if raw.hasPrefix("/") { return URL(fileURLWithPath: raw, isDirectory: true) }
        return FileManager.default.temporaryDirectory.appending(path: raw, directoryHint: .isDirectory)
    }
}
