import Foundation
import NibStore

/// Where a library import writes, and the app's own data for its journal.
public struct LibraryImportRequest: Sendable {
    /// The folder the imported tree goes under (created when a notebook lands in it).
    public var destination: URL
    /// The library's Documents folder: re-import lookup and relative paths.
    public var library: URL
    /// Local, never synced (`<support>/Staging`).
    public var staging: URL
    /// The run journal; nil runs without one.
    public var journal: URL?
    /// For PDF notebooks.
    public var root: StorageRoot?
    /// Kept in the journal for the app (bookmarks of the sources).
    public var appData: Data?

    public init(destination: URL, library: URL, staging: URL, journal: URL? = nil, root: StorageRoot? = nil,
                appData: Data? = nil) {
        self.destination = destination
        self.library = library
        self.staging = staging
        self.journal = journal
        self.root = root
        self.appData = appData
    }
}

/// Reads picked files into notebooks. The app holds one engine (`App/Library/ImportEngine.swift`); the app's
/// import screens and the onboarding reach the files only through it.
public protocol LibraryImportEngine: Sendable {
    /// What the URLs hold (ZIP directories and folder listings only; no notebook is read yet).
    func plan(_ urls: [URL]) -> LibraryImportPlan

    /// Imports every planned notebook. Never throws: each notebook's outcome is in the report. Task cancellation
    /// stops the run. A `resuming` journal skips the notebooks it already lists.
    func run(_ plan: LibraryImportPlan, request: LibraryImportRequest, resuming journal: LibraryImportJournal?,
             progress: @escaping @Sendable (LibraryImportProgress) -> Void) async -> LibraryImportReport
}

/// The engine of a build that has no importer: every picked file is refused with one plain reason, and nothing is
/// written.
public struct UnavailableImportEngine: LibraryImportEngine {
    public static let reason = "This build of Betternotes cannot import these files."

    public init() {}

    public func plan(_ urls: [URL]) -> LibraryImportPlan {
        LibraryImportPlan(sources: urls.map { .init(url: $0, kind: .unsupported) }, items: [],
                             refused: urls.map { .init(name: $0.lastPathComponent, reason: Self.reason) })
    }

    public func run(_ plan: LibraryImportPlan, request: LibraryImportRequest, resuming journal: LibraryImportJournal?,
                    progress: @escaping @Sendable (LibraryImportProgress) -> Void) async -> LibraryImportReport {
        var report = journal?.report ?? LibraryImportReport(startedAt: Date())
        report.total = plan.items.count
        report.refused = plan.refused
        report.stop = nil
        report.finishedAt = Date()
        return report
    }
}
