import Foundation
import NibFormat
import NibStore

/// What the editor's save badge shows for a `SaveStatus`.
///
/// Quiet by design: nothing while everything is saved, a dim "Saving" only
/// when unsaved work has waited a while, and a red "Not saved" that stays until it clears, with the
/// details and choices behind a tap.
public struct SaveBadge: Sendable, Equatable {
    public enum Tone: Sendable, Equatable {
        case quiet, warning, error
    }

    /// nil hides the badge.
    public var text: String?
    public var tone: Tone
    /// Shown when the badge is tapped; nil makes it not tappable.
    public var detail: String?
    /// "Try Again": flush now.
    public var canRetry = false
    /// "Keep Recovered Version": `confirmRecovery()`.
    public var canKeepRecovered = false
    /// "Save a Copy of My Pages": `salvage(extraPages:)` to Recovered on this device.
    public var canSaveCopy = false
    /// The canvases must not take ink (read-only, package gone, closing).
    public var blocksEditing = false

    public static let hidden = SaveBadge(text: nil, tone: .quiet, detail: nil)

    public init(text: String?, tone: Tone, detail: String?) {
        self.text = text
        self.tone = tone
        self.detail = detail
    }

    /// - Parameter showProgress: true once unsaved work has waited longer than the normal autosave,
    ///   so "Saving" does not flicker after every stroke.
    public static func make(_ status: SaveStatus, showProgress: Bool) -> SaveBadge {
        var badge: SaveBadge
        switch status.state {
        case .saved, .closed:
            badge = .hidden
        case .pending, .saving:
            badge = showProgress ? SaveBadge(text: "Saving", tone: .quiet, detail: nil) : .hidden
        case .closing:
            badge = SaveBadge(text: "Saving", tone: .quiet, detail: nil)
            badge.blocksEditing = true
        case .failed(let error, let retrying):
            var detail = "Betternotes could not save your latest changes: \(describe(error))."
            detail += retrying ? " It will try again by itself." : " Tap Try Again to save now."
            detail += " Keep this notebook open until this goes away."
            badge = SaveBadge(text: "Not saved", tone: .error, detail: detail)
            badge.canRetry = true
            badge.canSaveCopy = true
        case .readOnly(let reason):
            var detail = describe(reason)
            if status.hasUnsavedChanges {
                detail += " Changes made before it became read-only are not saved in the notebook."
                detail += " Save a copy of your pages to keep them on this device."
            }
            badge = SaveBadge(text: status.hasUnsavedChanges ? "Read-only, not saved" : "Read-only",
                              tone: status.hasUnsavedChanges ? .error : .warning, detail: detail)
            badge.canKeepRecovered = reason == .recoveredManifest
            badge.canSaveCopy = true
            badge.blocksEditing = true
        case .packageMissing:
            badge = SaveBadge(
                text: "Not saved", tone: .error,
                detail: "This notebook was moved or deleted outside Betternotes while it was open, and Betternotes cannot find it. "
                    + "Nothing is written to the old place. Save a copy of your pages to keep them on this device, "
                    + "or put the notebook back and tap Try Again.")
            badge.canRetry = true
            badge.canSaveCopy = true
            badge.blocksEditing = true
        }
        if badge.text == nil, let error = status.snapshotError {
            badge = SaveBadge(
                text: "No backup", tone: .warning,
                detail: "Betternotes could not make its safety copy of this notebook before the first save (\(describe(error))). "
                    + "Your changes are still being saved.")
        }
        return badge
    }

    public static func describe(_ reason: ReadOnlyReason?) -> String {
        switch reason {
        case .newerFormat:
            "This notebook was changed by a newer version of Betternotes, so this version can only show it."
        case .unknownFormat:
            "This notebook is in a format this version of Betternotes does not know, so it can only show it."
        case .recoveredManifest:
            "This notebook's page list was damaged and Betternotes rebuilt it. Check the pages, then tap Keep Recovered Version to edit it again."
        case nil:
            "This notebook can only be shown, not changed."
        }
    }

    public static func describe(_ error: StoreError) -> String {
        switch error {
        case .emptyWrite, .sizeMismatch: "a file was not written completely (the disk may be full)"
        case .readOnly: "the notebook is read-only"
        case .closed, .closing: "the notebook is closing"
        case .packageMissing: "the notebook was moved or deleted"
        case .coordinationTimedOut: "another app or device kept the notebook busy"
        case .coordinationFailed(let message): describeFileSystem(message)
        case .notDownloaded, .pageNotDownloaded: "part of the notebook has not downloaded"
        case .faultInjected: "a simulated failure"
        case .storageFull(let available, _):
            "storage is full (\(FreeSpace.describe(available)) free). Free up space in Settings > General > Storage"
        default: "\(error)"
        }
    }

    /// "storage is full (35 MB free)" when the free space can be read.
    static func storageFullText() -> String {
        guard let free = FreeSpace.available(at: URL.temporaryDirectory) else { return "storage is full" }
        return "storage is full (\(FreeSpace.describe(free)) free)"
    }

    /// Store errors carry the system's raw text (an `NSError` dump). Show the cause, not the dump.
    static func describeFileSystem(_ message: String) -> String {
        let m = message.lowercased()
        if m.contains("permission denied") || m.contains("errno 13") || m.contains("not permitted")
            || m.contains("code=513") || m.contains("code=257") {
            return "Betternotes is not allowed to write to the notebook's folder"
        }
        if m.contains("no space") || m.contains("errno 28") || m.contains("code=640") {
            return storageFullText()
        }
        if m.contains("read-only file system") || m.contains("errno 30") {
            return "the disk is read-only"
        }
        if m.contains("no such file") || m.contains("code=4 ") || m.contains("errno 2") {
            return "a file of the notebook is missing"
        }
        return "the file system refused to write it"
    }
}
