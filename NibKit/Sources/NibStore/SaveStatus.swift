import Foundation
import NibFormat

/// What the editor shows as a persistent save badge. Published by `NotebookPackage.statusUpdates`
/// (newest value buffered, so a late subscriber still gets the current one) and readable as
/// `NotebookPackage.saveStatus`.
public struct SaveStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Everything is on disk.
        case saved
        /// Unsaved edits, an autosave is scheduled.
        case pending
        /// A flush is running.
        case saving
        /// The last save failed. `retrying` is true while an automatic retry is scheduled.
        case failed(StoreError, retrying: Bool)
        /// The notebook cannot be written (newer format, recovered manifest). Check `hasUnsavedChanges`:
        /// ink staged before the notebook turned read-only is kept until close salvages it.
        case readOnly(ReadOnlyReason?)
        /// The package folder is gone from its URL (moved without a presenter message, or deleted).
        /// Nothing is written until it is back or `didMove(to:)` gives the new place.
        case packageMissing
        /// `close()` has begun; edits are refused.
        case closing
        case closed
    }

    public var state: State
    public var hasUnsavedChanges: Bool
    /// The safety snapshot before the session's first write failed. Set once and kept for the session.
    public var snapshotError: StoreError?
    /// Where the package is now (changes after a presenter `.moved`).
    public var url: URL

    public init(state: State, hasUnsavedChanges: Bool, snapshotError: StoreError? = nil, url: URL) {
        self.state = state
        self.hasUnsavedChanges = hasUnsavedChanges
        self.snapshotError = snapshotError
        self.url = url
    }

    /// True when the user should see a warning that stays until it clears.
    public var needsAttention: Bool {
        switch state {
        case .failed, .packageMissing: true
        case .readOnly: hasUnsavedChanges
        case .saved, .pending, .saving, .closing, .closed: false
        }
    }
}

/// What `close()` did. On success everything is on disk and the package is closed.
public struct CloseReport: Sendable, Equatable {
    /// Flushes tried (at most the `attempts` passed to `close`).
    public var attempts = 0
    public var writtenPages: [PageID] = []
    public var conflicts: [ConflictCopy] = []
    /// Pages whose latest ink is not in the package (only in a failed close).
    public var unsavedPages: [PageID] = []
    /// Page adds, removals, moves or metadata that are not in the manifest yet (only in a failed close).
    public var unsavedPageOperations = false
    public var lastError: StoreError?
    /// Copies of unsaved pages in `Recovered/<notebookID>/`, outside the package.
    public var salvaged: [URL] = []

    public init() {}

    public var isClean: Bool { unsavedPages.isEmpty && !unsavedPageOperations }

    mutating func add(_ r: FlushReport) {
        writtenPages += r.writtenPages
        conflicts += r.conflicts
    }
}

/// Thrown by `close()` when work is still unsaved after its attempts. The package stays open in the
/// closing state (edits refused): call `close()` again to retry, `cancelClose()` to keep editing, or
/// `discardAndClose()` after the user chose to discard. Unsaved pages were already copied to `report.salvaged`.
public struct CloseFailure: Error, Equatable, LocalizedError {
    public let report: CloseReport

    public var errorDescription: String? {
        let n = report.unsavedPages.count
        let what = n == 0 ? "Page changes" : (n == 1 ? "1 page" : "\(n) pages")
        let kept = report.salvaged.isEmpty ? "" : " A copy of the ink was kept on this device."
        return "\(what) could not be saved.\(kept)"
    }
}
