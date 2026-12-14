import Foundation

/// Where notebooks live for this session. Decided once at launch; never flips on its own.
public enum StorageMode: String, Codable, Sendable {
    case iCloud
    case local
}

/// The folders one storage mode uses.
public struct StorageRoot: Sendable, Hashable {
    public let mode: StorageMode
    /// Where notebooks and user folders live.
    public let documents: URL
    /// Recently Deleted.
    public let trash: URL
    /// `Application Support/Nib`: snapshots, quarantine, recovered pages, state. Never synced.
    public let support: URL

    public init(mode: StorageMode, documents: URL, trash: URL, support: URL) {
        self.mode = mode
        self.documents = documents
        self.trash = trash
        self.support = support
    }

    /// Local mode: notebooks in the app's `Documents/` (visible in Files with UIFileSharingEnabled),
    /// Recently Deleted under Application Support.
    public static func local(documents: URL, applicationSupport: URL) -> StorageRoot {
        let support = applicationSupport.appending(path: "Nib", directoryHint: .isDirectory)
        return StorageRoot(mode: .local, documents: documents,
                           trash: support.appending(path: "Recently Deleted", directoryHint: .isDirectory),
                           support: support)
    }

    /// iCloud mode: notebooks in `<container>/Documents/`, Recently Deleted in `<container>/Recently Deleted/`.
    /// `testFolder` (DEBUG checks only): notebooks in `<container>/Documents/<testFolder>/` and
    /// Recently Deleted in `<container>/<testFolder> Recently Deleted/`, so a check never touches
    /// the real library.
    public static func iCloud(container: URL, applicationSupport: URL, testFolder: String? = nil) -> StorageRoot {
        var documents = container.appending(path: "Documents", directoryHint: .isDirectory)
        var trash = container.appending(path: "Recently Deleted", directoryHint: .isDirectory)
        if let t = testFolder, !t.isEmpty {
            documents = documents.appending(path: t, directoryHint: .isDirectory)
            trash = container.appending(path: "\(t) Recently Deleted", directoryHint: .isDirectory)
        }
        return StorageRoot(mode: .iCloud, documents: documents, trash: trash,
                           support: applicationSupport.appending(path: "Nib", directoryHint: .isDirectory))
    }

    /// Local mode in this app's sandbox.
    public static func localDefault() throws -> StorageRoot {
        let fm = FileManager.default
        let documents = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return .local(documents: documents, applicationSupport: support)
    }

    public var snapshots: URL { support.appending(path: "Snapshots", directoryHint: .isDirectory) }
    public var quarantine: URL { support.appending(path: "Quarantine", directoryHint: .isDirectory) }
    public var recovered: URL { support.appending(path: "Recovered", directoryHint: .isDirectory) }
    public var stateFile: URL { support.appending(path: "state.json") }

    /// Creates the local folders. In iCloud mode it creates only the never-synced support folder;
    /// the container folders are created after the first gather.
    public func prepareLocalFolders() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var supportURL = support
        try supportURL.setResourceValues(values)
        if mode == .local {
            try fm.createDirectory(at: documents, withIntermediateDirectories: true)
            try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        }
    }
}

/// Whether the iCloud container can be used. Pure decision, unit tested.
public enum CloudAvailability: Sendable, Equatable {
    case available(URL)
    /// No ubiquity identity token: iCloud Drive off or signed out.
    case signedOut
    /// Signed in, but the container URL could not be resolved (entitlement or portal setup).
    case notEntitled
    /// This build has no container configured (`NibICloudContainer` empty).
    case buildHasNoICloud

    public static func decide(containerID: String?, hasToken: Bool, containerURL: URL?) -> CloudAvailability {
        guard let id = containerID?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return .buildHasNoICloud }
        guard hasToken else { return .signedOut }
        guard let containerURL else { return .notEntitled }
        return .available(containerURL)
    }

    public var isAvailable: Bool { if case .available = self { true } else { false } }
}

/// The root to use at launch, from the saved mode and what iCloud offers now.
public enum RootDecision: Sendable, Equatable {
    case useICloud(container: URL)
    /// `offerICloudMigration`: iCloud is available now; show a one-time "Move notebooks to iCloud Drive".
    case useLocal(offerICloudMigration: Bool)
    /// The library lives in iCloud but iCloud is not available. Never fall back to an empty
    /// local library silently; the UI explains and offers an explicit switch.
    case iCloudUnavailable(CloudAvailability)

    public static func decide(saved: StorageMode?, availability: CloudAvailability) -> RootDecision {
        switch (saved, availability) {
        case (nil, .available(let url)): return .useICloud(container: url)
        case (nil, _): return .useLocal(offerICloudMigration: false)
        case (.iCloud?, .available(let url)): return .useICloud(container: url)
        case (.iCloud?, let other): return .iCloudUnavailable(other)
        case (.local?, let a): return .useLocal(offerICloudMigration: a.isAvailable)
        }
    }

    /// The mode to persist after this decision, if any.
    public var modeToPersist: StorageMode? {
        switch self {
        case .useICloud: .iCloud
        case .useLocal: .local
        case .iCloudUnavailable: nil
        }
    }
}

/// State of the first library listing. In iCloud mode nothing is created before `.gathered`.
public enum GatherState: Sendable, Equatable {
    case gathering
    case gathered
    /// The first gather did not finish in time; new notebooks always get a unique name suffix.
    case timedOut
}
