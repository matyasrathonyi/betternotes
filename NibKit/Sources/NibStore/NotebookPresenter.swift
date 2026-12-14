import Foundation
import Synchronization

/// The one file presenter of an open notebook package. Thin: it never coordinates and never does
/// file IO on its own queue; it forwards every message to the owner (the editor or the package actor).
///
/// Status: compiled and host-tested on local files only (move and subitem-change delivery).
/// Deletion, eviction, version and save-request behaviour from iCloud is untested on device.
///
/// Seen on the Mac host: a write made before the presenter registered can still arrive later as
/// `remoteChange`, and atomic writes can report their temp name (`manifest.json.sb-...`). Treat
/// `remoteChange` as a hint: revalidate by hash, and ignore names the package does not use.
public final class NotebookPresenter: NSObject, NSFilePresenter, Sendable {
    public enum Event: Sendable, Equatable {
        /// A file inside the package changed (another process or device).
        case remoteChange(URL)
        /// The package itself changed.
        case packageChanged
        /// The package moved or was renamed; the presenter already uses the new URL.
        case moved(URL)
        /// The package is being deleted; `onDelete` ran before the deletion went ahead.
        case deleted
        /// A conflict or other version appeared for the package or a file in it.
        case versionsChanged
        /// The system asked us to save before someone else reads; `onSave` ran.
        case saveRequested
        /// The system asked to evict the package while open; refused.
        case evictionRefused
    }

    public struct EvictionRefused: Error, LocalizedError {
        public var errorDescription: String? { "The notebook is open." }
    }

    private let url: Mutex<URL>
    public let presentedItemOperationQueue: OperationQueue
    private let onEvent: @Sendable (Event) -> Void
    private let onSave: @Sendable () async throws -> Void
    private let onDelete: @Sendable () async -> Void

    /// - Parameters:
    ///   - onSave: flush the package (`NotebookPackage.flush`).
    ///   - onDelete: salvage unsaved pages before the package goes away.
    public init(url: URL,
                onEvent: @escaping @Sendable (Event) -> Void,
                onSave: @escaping @Sendable () async throws -> Void = {},
                onDelete: @escaping @Sendable () async -> Void = {}) {
        self.url = Mutex(url)
        let q = OperationQueue()
        q.name = "nib.presenter"
        q.maxConcurrentOperationCount = 1
        presentedItemOperationQueue = q
        self.onEvent = onEvent
        self.onSave = onSave
        self.onDelete = onDelete
        super.init()
    }

    public var presentedItemURL: URL? { url.withLock { $0 } }

    /// Register while the notebook is open and the app is in the foreground.
    public func register() { NSFileCoordinator.addFilePresenter(self) }

    /// Unregister on close and on background (the header requires it), after the last flush.
    public func unregister() { NSFileCoordinator.removeFilePresenter(self) }

    /// The item moved without coordination (seen another way): present the new path.
    public func retarget(_ newURL: URL) {
        NSFileCoordinator.removeFilePresenter(self)
        url.withLock { $0 = newURL }
        NSFileCoordinator.addFilePresenter(self)
    }

    public func presentedSubitemDidChange(at url: URL) {
        onEvent(.remoteChange(url))
    }

    public func presentedItemDidChange() {
        onEvent(.packageChanged)
    }

    public func presentedItemDidMove(to newURL: URL) {
        url.withLock { $0 = newURL }
        onEvent(.moved(newURL))
    }

    public func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        let onDelete = onDelete
        let onEvent = onEvent
        Task {
            await onDelete()
            onEvent(.deleted)
            completionHandler(nil)
        }
    }

    public func accommodatePresentedItemEviction(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        onEvent(.evictionRefused)
        completionHandler(EvictionRefused())
    }

    public func savePresentedItemChanges(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        let onSave = onSave
        let onEvent = onEvent
        Task {
            do {
                try await onSave()
                onEvent(.saveRequested)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }

    public func presentedItemDidGain(_ version: NSFileVersion) {
        onEvent(.versionsChanged)
    }

    public func presentedSubitem(at url: URL, didGain version: NSFileVersion) {
        onEvent(.versionsChanged)
    }

    public func presentedItemDidResolveConflict(_ version: NSFileVersion) {
        onEvent(.versionsChanged)
    }
}
