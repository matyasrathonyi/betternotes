import SwiftUI
import QuartzCore
import Synchronization
import NibRender

/// The library's first frame at launch is its final one.
///
/// Before: the grid showed at once from the saved listing, then every cover arrived on its own: page covers decoded
/// on background tasks started by each cell, designed covers rendered the same way, each landing a frame or more
/// after the grid (a black-box timing saw the library "shown" about 200 ms before it was "sharp" on a warm launch).
///
/// Now: the covers seen in the first screenful of the last launch are written down (notebook ids for page covers, the
/// exact tile key and pixel size for designed covers; a small JSON file in Caches). The next launch decodes and
/// renders them in parallel, right after the saved listing is read and before the library's first frame, into the
/// same memory caches the cells read in their first frame. Nothing stored in the library is touched; deleting the
/// file only brings back the old behaviour for one launch. A deadline keeps a slow disk (a file still downloading
/// from iCloud) from holding the first frame: covers not done by then arrive as before.
@MainActor
enum LibraryLaunchCovers {
    /// Covers recorded per kind (a grid screen holds about 20; the list view shows fewer).
    nonisolated static let maxCovers = 30
    /// Longest the first frame waits for the decodes after the listing is read.
    static let deadline: Duration = .milliseconds(150)

    nonisolated struct Plan: Codable, Equatable, Sendable {
        /// Notebooks whose page cover (the editor's first-page thumbnail or paper) was in the first screenful.
        var notebooks: [String] = []
        /// Designed cover tiles in the first screenful, as `TemplateThumbnailCache` keys them.
        var tiles: [Tile] = []
    }

    nonisolated struct Tile: Codable, Hashable, Sendable {
        var key: String
        var design: String
        var variant: String
        var pixelWidth: Int
        var pixelHeight: Int
        var scale: Double
    }

    /// What the preload made, inserted into the memory caches on the main actor.
    nonisolated struct Decoded: Sendable {
        var covers: [(CoverRequest, UIImage)] = []
        var tiles: [(String, UIImage)] = []
    }

    private static var loaded = Plan()
    private static var recorded = Plan()
    private static var recording = true
    private static var planURL: URL?

    // MARK: Launch

    /// Reads the plan for `documents` and decodes its covers among `items` (the saved listing), up to the deadline.
    /// Returns once the decodes are in the caches or the deadline passed (the rest land in the caches later).
    static func preload(items: [LibraryItem], documents: URL) async {
        let url = planFile(for: documents)
        planURL = url
        let directory = LibraryCoverCache.shared.directory
        let start = ContinuousClock.now
        let work = Task.detached(priority: .userInitiated) { () -> (Plan, Decoded) in
            let plan = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Plan.self, from: $0) } ?? Plan()
            return (plan, decode(plan, items: items, directory: directory))
        }
        let inTime = await waitUpTo(deadline, work)
        let finish: @MainActor ((Plan, Decoded)) -> Void = { result in
            loaded = result.0
            for (request, image) in result.1.covers { LibraryCoverCache.shared.insert(image, for: request) }
            for (key, image) in result.1.tiles { TemplateThumbnailCache.shared.insert(image, for: key) }
        }
        if let inTime {
            finish(inTime)
            LibraryPerf.report("launch.covers", ms: LibraryPerf.milliseconds(since: start),
                               detail: "covers=\(inTime.1.covers.count) tiles=\(inTime.1.tiles.count)")
        } else {
            LibraryPerf.report("launch.covers", ms: LibraryPerf.milliseconds(since: start), detail: "deadline")
            Task { finish(await work.value) }
        }
    }

    /// The library is on screen: what appears in the next moment is the first screenful; written down for the next
    /// launch when it changed.
    static func libraryShown() {
        guard recording else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated { finishRecording() }
        }
    }

    /// A page cover is in the grid or list (`LibraryCover`).
    static func noteCover(notebookID: String) {
        guard recording, recorded.notebooks.count < maxCovers, !recorded.notebooks.contains(notebookID) else { return }
        recorded.notebooks.append(notebookID)
    }

    /// A designed cover tile is drawn (`RenderedThumbnail` with a `cover|design|variant` key).
    static func noteTile(baseKey: String, fullKey: String, pixels: CGSize, scale: CGFloat) {
        guard recording, recorded.tiles.count < maxCovers else { return }
        let parts = baseKey.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "cover" else { return }
        let tile = Tile(key: fullKey, design: String(parts[1]), variant: String(parts[2]),
                        pixelWidth: Int(pixels.width), pixelHeight: Int(pixels.height), scale: Double(scale))
        guard !recorded.tiles.contains(tile) else { return }
        recorded.tiles.append(tile)
    }

    /// A notebook was locked: its cover is not decoded at the next launch either (the listing marks it locked too).
    static func forget(notebookID: String) {
        recorded.notebooks.removeAll { $0 == notebookID }
        loaded.notebooks.removeAll { $0 == notebookID }
    }

    private static func finishRecording() {
        guard recording else { return }
        recording = false
        // What this launch saw first, then what the last plan had that this launch missed (a cell that appeared
        // after the window), up to the caps.
        var plan = recorded
        for id in loaded.notebooks where plan.notebooks.count < maxCovers && !plan.notebooks.contains(id) {
            plan.notebooks.append(id)
        }
        for tile in loaded.tiles where plan.tiles.count < maxCovers && !plan.tiles.contains(tile) {
            plan.tiles.append(tile)
        }
        guard plan != loaded, let url = planURL else { return }
        loaded = plan
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(plan) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: Off the main thread

    /// One plan file per library root (test roots and the real library do not share one), in Caches.
    nonisolated static func planFile(for documents: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in documents.standardizedFileURL.path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return caches.appending(path: "Nib/LaunchCovers/\(String(hash, radix: 16)).json")
    }

    nonisolated static func decode(_ plan: Plan, items: [LibraryItem], directory: URL?) -> Decoded {
        let wanted = Set(plan.notebooks.prefix(maxCovers))
        // The same rule and request as `LibraryCover` (locked notebooks never decode their pages).
        let requests: [CoverRequest] = items.compactMap { item in
            guard let info = item.info, wanted.contains(info.id), info.cover?.kind != .color || info.coverHasMarks == true,
                  !info.locked else { return nil }
            return CoverRequest(info: info, package: item.url)
        }
        let tiles = Array(plan.tiles.prefix(maxCovers))
        let jobs = requests.count + tiles.count
        guard jobs > 0 else { return Decoded() }
        let out = Mutex(Decoded())
        DispatchQueue.concurrentPerform(iterations: jobs) { i in
            if i < requests.count {
                let request = requests[i]
                guard let image = LibraryCoverCache.load(request, directory: directory) else { return }
                out.withLock { $0.covers.append((request, image)) }
            } else {
                let tile = tiles[i - requests.count]
                guard let design = CoverCatalog.design(id: tile.design),
                      let variant = design.variants.first(where: { $0.id == tile.variant }),
                      let cg = CoverRenderer.makeImage(design, variant: variant, pixelWidth: tile.pixelWidth,
                                                       pixelHeight: tile.pixelHeight) else { return }
                let image = UIImage(cgImage: cg, scale: tile.scale, orientation: .up)
                out.withLock { $0.tiles.append((tile.key, image)) }
            }
        }
        return out.withLock { $0 }
    }

    /// The task's value, or nil when `limit` passes first (the task keeps running).
    private static func waitUpTo<T: Sendable>(_ limit: Duration, _ task: Task<T, Never>) async -> T? {
        let once = Once()
        return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            Task.detached(priority: .userInitiated) {
                let value = await task.value
                if once.claim() { c.resume(returning: value) }
            }
            Task.detached(priority: .userInitiated) {
                try? await Task.sleep(for: limit)
                if once.claim() { c.resume(returning: nil) }
            }
        }
    }

    private nonisolated final class Once: Sendable {
        private let done = Mutex(false)
        func claim() -> Bool { done.withLock { d in defer { d = true }; return !d } }
    }
}
