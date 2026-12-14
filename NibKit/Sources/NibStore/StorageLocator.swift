import Foundation
import Observation

/// `Application Support/Nib/state.json`. Never synced.
public struct StoreState: Codable, Sendable, Equatable {
    public var storageMode: StorageMode?
    /// Random per install; names conflict notebooks and tells devices apart.
    public var deviceID: String
    /// SHA-256 of the archived ubiquity identity token last seen.
    public var tokenHash: String?

    public init(storageMode: StorageMode? = nil, deviceID: String = UUID().uuidString, tokenHash: String? = nil) {
        self.storageMode = storageMode
        self.deviceID = deviceID
        self.tokenHash = tokenHash
    }

    public static func load(from url: URL) -> StoreState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StoreState.self, from: data)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writeChecked(try e.encode(self), to: url)
    }
}

public enum StorageNotice: Sendable, Equatable {
    /// The library is in iCloud but iCloud is off or signed out. Notebooks are safe in iCloud.
    case iCloudUnavailable(CloudAvailability)
    /// Signed in with a different Apple ID than last time. Libraries are never mixed.
    case accountChanged
    /// This build has no iCloud container (a fork built without a paid account).
    case buildHasNoICloud
    /// Local library while iCloud is available: one-time offer to move notebooks.
    case offerICloudMigration
}

/// Pure launch evaluation, unit tested.
public enum LaunchPlan {
    public struct Result: Sendable, Equatable {
        public var decision: RootDecision
        public var notice: StorageNotice?
        public var state: StoreState
    }

    public static func evaluate(saved: StoreState?, availability: CloudAvailability, tokenHash: String?) -> Result {
        var state = saved ?? StoreState()
        let decision = RootDecision.decide(saved: saved?.storageMode, availability: availability)
        var notice: StorageNotice?
        switch decision {
        case .iCloudUnavailable(let a): notice = .iCloudUnavailable(a)
        case .useLocal(let offer):
            if availability == .buildHasNoICloud { notice = .buildHasNoICloud }
            else if offer { notice = .offerICloudMigration }
        case .useICloud:
            if let old = saved?.tokenHash, let new = tokenHash, old != new { notice = .accountChanged }
        }
        if let mode = decision.modeToPersist { state.storageMode = mode }
        if case .useICloud = decision, notice != .accountChanged { state.tokenHash = tokenHash }
        return Result(decision: decision, notice: notice, state: state)
    }
}

/// Decides the storage root once per session.
///
/// Status: the decision logic is unit tested (`LaunchPlan`, `RootDecision`, `CloudAvailability`).
/// The live iCloud calls (identity token, container URL, identity-change notification) are
/// untested on device.
@MainActor @Observable
public final class StorageLocator {
    public private(set) var root: StorageRoot?
    public private(set) var decision: RootDecision?
    public private(set) var notice: StorageNotice?
    public private(set) var deviceID: String?
    /// Bumped on NSUbiquityIdentityDidChange. The app flushes and closes open notebooks, then calls `resolve()`.
    public private(set) var identityChanges = 0
    /// What iCloud offered at the last `resolve()` (settings show it; never switches the root by itself).
    public private(set) var availability: CloudAvailability?

    /// Injected so tests and previews never touch iCloud.
    public struct Environment: Sendable {
        /// Archived `FileManager.ubiquityIdentityToken`, nil when signed out. Called on main (cheap).
        public var tokenData: @MainActor @Sendable () -> Data?
        /// `url(forUbiquityContainerIdentifier:)`. Called off main, once per resolve.
        public var containerURL: @Sendable (String) -> URL?

        public init(tokenData: @escaping @MainActor @Sendable () -> Data?,
                    containerURL: @escaping @Sendable (String) -> URL?) {
            self.tokenData = tokenData
            self.containerURL = containerURL
        }

        public static let live = Environment(
            tokenData: {
                guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
                return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
            },
            containerURL: { FileManager.default.url(forUbiquityContainerIdentifier: $0) })
    }

    private let containerID: String?
    private let documents: URL
    private let applicationSupport: URL
    private let environment: Environment
    private let testFolder: String?
    @ObservationIgnored private var cachedContainer: (token: String?, url: URL)?
    @ObservationIgnored private var identityObserver: (any NSObjectProtocol)?

    /// - Parameter containerID: from Info.plist `NibICloudContainer`; empty or nil means no iCloud in this build.
    /// - Parameter testFolder: DEBUG checks only; see `StorageRoot.iCloud(container:applicationSupport:testFolder:)`.
    public init(containerID: String?, documents: URL, applicationSupport: URL, environment: Environment = .live,
                testFolder: String? = nil) {
        self.containerID = containerID
        self.documents = documents
        self.applicationSupport = applicationSupport
        self.environment = environment
        self.testFolder = testFolder
    }

    /// The device-only library (also used as the source of a migration while in iCloud mode).
    public var localRoot: StorageRoot { .local(documents: documents, applicationSupport: applicationSupport) }

    /// Reads `NibICloudContainer` from the main bundle. Never hard-code the container string.
    public static func bundleContainerID() -> String? {
        Bundle.main.object(forInfoDictionaryKey: "NibICloudContainer") as? String
    }

    private var stateURL: URL {
        applicationSupport.appending(path: "Nib", directoryHint: .isDirectory).appending(path: "state.json")
    }

    public func resolve() async {
        let saved = StoreState.load(from: stateURL)
        let token = environment.tokenData()
        let tokenHash = token.map(sha256Hex)
        var containerURL: URL?
        if let cached = cachedContainer, cached.token == tokenHash {
            // `url(forUbiquityContainerIdentifier:)` once per session and account.
            containerURL = cached.url
        } else if token != nil, let id = containerID?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
            let lookup = environment.containerURL
            containerURL = await Task.detached(priority: .utility) { lookup(id) }.value
            if let containerURL { cachedContainer = (tokenHash, containerURL) }
        }
        let availability = CloudAvailability.decide(containerID: containerID, hasToken: token != nil,
                                                    containerURL: containerURL)
        self.availability = availability
        let plan = LaunchPlan.evaluate(saved: saved, availability: availability, tokenHash: tokenHash)
        try? plan.state.save(to: stateURL)
        decision = plan.decision
        notice = plan.notice
        deviceID = plan.state.deviceID
        switch plan.decision {
        case .useICloud(let container):
            root = plan.notice == .accountChanged ? nil
                : .iCloud(container: container, applicationSupport: applicationSupport, testFolder: testFolder)
        case .useLocal:
            root = .local(documents: documents, applicationSupport: applicationSupport)
        case .iCloudUnavailable:
            root = nil
        }
        try? root?.prepareLocalFolders()
        observeIdentity()
    }

    /// The user chose "Use Nib on this device only" after confirming. Explicit, never automatic.
    public func switchToLocal() {
        var state = StoreState.load(from: stateURL) ?? StoreState()
        state.storageMode = .local
        try? state.save(to: stateURL)
        root = .local(documents: documents, applicationSupport: applicationSupport)
        try? root?.prepareLocalFolders()
        decision = .useLocal(offerICloudMigration: false)
        notice = nil
    }

    /// The user chose iCloud Drive in settings. Explicit, never automatic. When iCloud is not
    /// available the mode is not changed and `notice` says why.
    public func switchToICloud() async {
        await resolve()
        guard case .available? = availability else { return }
        var state = StoreState.load(from: stateURL) ?? StoreState()
        state.storageMode = .iCloud
        try? state.save(to: stateURL)
        await resolve()
    }

    /// The user accepted the new Apple ID's library.
    public func acceptAccountChange() async {
        var state = StoreState.load(from: stateURL) ?? StoreState()
        state.tokenHash = environment.tokenData().map(sha256Hex)
        try? state.save(to: stateURL)
        await resolve()
    }

    private func observeIdentity() {
        guard identityObserver == nil else { return }
        identityObserver = NotificationCenter.default.addObserver(
            forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.identityChanges += 1 }
        }
    }
}
