import NibImportWording
import SwiftUI
import UniformTypeIdentifiers
import NibImportModel

/// Files reaching the guide screen (screen B) from its file picker or a drop: is it a backup?
/// A wrong file (a PDF, a Nib backup, a ZIP or folder with no notebooks to import) keeps the person on B with one
/// line; anything else starts the import, which moves the onboarding to screen C.
enum GuideFiles {
    /// The picker's types: a notebook document, a backup ZIP, a backup folder, and PDFs so that picking one
    /// gets the clear line instead of a greyed-out file.
    static let pickerTypes: [UTType] = [.importNotebookDocument, .zip, .folder, .pdf]
    /// What the drop target accepts (anything with a file; the check decides).
    static let dropTypes: [UTType] = [.importNotebookDocument, .zip, .folder, .item]

    static let wrongFileLine = ImportWording.wrongFile

    enum Verdict: Equatable { case backup, wrongFile }

    /// The verdict from the kinds the importer's own planner gives each source. A source not yet on this device
    /// (an iCloud Drive file still in the cloud) passes: the importer downloads it and screen C reports a failure.
    nonisolated static func verdict(_ kinds: [ImportSourceKind?], itemCounts: [Int]) -> Verdict {
        for (kind, count) in zip(kinds, itemCounts) {
            switch kind {
            case nil: return .backup // not downloaded: let the importer decide
            case .document, .libraryArchive, .folder: if count > 0 { return .backup }
            case .pdf, .nibBackup, .unsupported: continue
            }
        }
        return .wrongFile
    }

    /// Looks at the sources off the main thread: ZIP directories and folder listings only, no notebook is read.
    nonisolated static func check(_ urls: [URL]) async -> Verdict {
        await Task.detached(priority: .userInitiated) {
            var kinds: [ImportSourceKind?] = []
            var counts: [Int] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if !isLocal(url) {
                    kinds.append(nil)
                    counts.append(0)
                    continue
                }
                let plan = ImportEngine.current.plan([url])
                kinds.append(plan.sources.first?.kind ?? .unsupported)
                counts.append(plan.items.count)
            }
            return verdict(kinds, itemCounts: counts)
        }.value
    }

    /// False for an iCloud Drive (or other provider) file whose contents are not on this device yet.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true else { return true }
        return values.ubiquitousItemDownloadingStatus == .current
    }

    /// Dropped files arrive as item providers. In-place when the source app allows it; otherwise the copy the
    /// system hands over is moved into Nib's import staging so it outlives the drop.
    static func load(_ providers: [NSItemProvider], staging: URL) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            let type = dropTypes.first { provider.hasItemConformingToTypeIdentifier($0.identifier) } ?? .item
            if let url = await loadOne(provider, type: type, staging: staging) { urls.append(url) }
        }
        return urls
    }

    private static func loadOne(_ provider: NSItemProvider, type: UTType, staging: URL) async -> URL? {
        await withCheckedContinuation { (done: CheckedContinuation<URL?, Never>) in
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: type.identifier) { url, inPlace, _ in
                guard let url else { return done.resume(returning: nil) }
                if inPlace { return done.resume(returning: url) }
                let folder = staging.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                let target = folder.appending(path: url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: url, to: target)
                    done.resume(returning: target)
                } catch {
                    done.resume(returning: nil)
                }
            }
        }
    }

    /// Where dropped copies go. Not the importer's own Staging folder, which it clears during a run. Picked files
    /// are opened in place (security scoped), so only drops leave copies here.
    static func dropStaging(_ store: LibraryStore) -> URL {
        store.root.support.appending(path: "Import", directoryHint: .isDirectory)
            .appending(path: "Dropped", directoryHint: .isDirectory)
    }

    /// Removes the dropped copies once no import needs them: now if none is running, else when the running one
    /// ends (finished, cancelled or stopped). A run killed with the app keeps them for Resume; the next guide visit
    /// or drop clears them once that run is over.
    static func removeDropsWhenIdle(_ store: LibraryStore) {
        let folder = dropStaging(store)
        let center = LibraryImportCenter.shared
        guard center.isRunning else {
            remove(folder)
            return
        }
        withObservationTracking {
            _ = center.isRunning
        } onChange: {
            Task { @MainActor in removeDropsWhenIdle(store) }
        }
    }

    private static func remove(_ folder: URL) {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Starts the import as the share sheet would on a first run: an empty library takes the imported tree at the
    /// top, a library with notebooks gets it in the usual folder.
    static func startImport(_ urls: [URL], store: LibraryStore) {
        let destination: LibraryImportCenter.Destination = store.items.isEmpty
            ? .folder("") : .newFolder(LibraryImportView.defaultFolder)
        LibraryImportCenter.shared.start(urls, destination: destination, store: store)
    }
}
