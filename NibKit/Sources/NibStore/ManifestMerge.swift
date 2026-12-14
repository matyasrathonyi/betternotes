import Foundation
import NibFormat

/// Pure manifest policies. No IO, unit tested.
public enum ManifestMerge {
    public struct Recovery: Sendable, Equatable {
        public var manifest: Manifest
        /// Pages added for ink files the manifest did not list, in the order added.
        public var recovered: [PageID]
        /// Pages dropped because their ink had already moved to `removed/` (an interrupted removal).
        public var completedRemovals: [PageID]

        public var changed: Bool { !recovered.isEmpty || !completedRemovals.isEmpty }
    }

    static let conflictMarker = ".conflict-"

    /// `ink/<stem>.conflict-<tag>.nibink` for the page whose ink is `ink/<stem>.nibink`. A pre-version 3
    /// `ink/<stem>.pkdrawing` (an iCloud losing version of an old file, `ConflictPlan`) keeps its own extension, so it
    /// is kept beside the old file and, like it, never read as a page.
    public static func conflictPath(forInk inkPath: String, tag: String) -> String {
        let legacy = "." + NibFormat.legacyInkExtension
        let ext = inkPath.hasSuffix(legacy) ? legacy : "." + NibFormat.inkExtension
        let stem = inkPath.hasSuffix(ext) ? String(inkPath.dropLast(ext.count)) : inkPath
        return "\(stem)\(conflictMarker)\(tag)\(ext)"
    }

    /// Page id of the page recovered from an ink file: the file name without its extension.
    public static func pageID(forInkFile name: String) -> PageID {
        PageID(String(name.dropLast(NibFormat.inkExtension.count + 1)))
    }

    /// For `<orig>.conflict-<tag>.nibink`, the ink file name of the original, `<orig>.nibink`.
    static func originalInkFile(ofConflict name: String) -> String? {
        let ext = "." + NibFormat.inkExtension
        guard name.hasSuffix(ext) else { return nil }
        let stem = name.dropLast(ext.count)
        guard let r = stem.range(of: conflictMarker, options: .backwards), r.lowerBound > stem.startIndex,
              r.upperBound < stem.endIndex else { return nil }
        return String(stem[..<r.lowerBound]) + ext
    }

    /// Brings back every `.nibink` file in `ink/` that no page lists (a `.pkdrawing` from before format version 3
    /// is never a page: no converter, FORMAT.md section 1). Plain files are appended at the end
    /// with `origin: recovered`; conflict copies go right after their original (after any earlier
    /// copies) with `origin: conflict`. `inkFiles` are file names in `ink/` with placeholders
    /// already mapped to real names. Also finishes removals interrupted after the ink moved to
    /// `removed/`. Deterministic: the same files give the same result on every device.
    ///
    /// Objects files get the same rule: an `objects/<id>.json` that no page lists
    /// (by id, or by its `objects` pointer) is a page without ink (`inked: false`, `objects` set),
    /// appended with `origin: recovered`, or placed after its original with `origin: conflict` when
    /// `<id>` is `<orig>.conflict-<tag>`. Objects of a page whose removal was just finished are left alone.
    public static func recoverOrphans(_ m: Manifest, inkFiles: [String], removedFiles: [String] = [],
                                      objectsFiles: [String] = []) -> Recovery {
        var result = m
        var recovered: [PageID] = []
        var completed: [PageID] = []
        let ext = "." + NibFormat.inkExtension
        let inkFolder = NibFormat.inkFolder + "/"
        let present = Set(inkFiles)
        let removed = Set(removedFiles)

        // Interrupted removals: inked, gone from ink/, present in removed/.
        result.pages.removeAll { page in
            let name = String(page.ink.dropFirst(inkFolder.count))
            let drop = page.inked && page.ink.hasPrefix(inkFolder) && !present.contains(name) && removed.contains(name)
            if drop { completed.append(page.id) }
            return drop
        }

        var listed = Set(result.pages.map(\.ink))
        var ids = Set(result.pages.map(\.id))
        let orphans = inkFiles.filter { $0.hasSuffix(ext) && !listed.contains(inkFolder + $0) }.sorted()

        // Plain orphans first, so a conflict copy of an orphan finds its original.
        let plain = orphans.filter { originalInkFile(ofConflict: $0) == nil }
        let conflicts = orphans.filter { originalInkFile(ofConflict: $0) != nil }

        for name in plain {
            var id = pageID(forInkFile: name)
            if ids.contains(id) { id = PageID(id.rawValue + "-recovered") }
            var page = result.makePage(id: id)
            page.ink = inkFolder + name
            page.inked = true
            page.origin = .recovered
            result.pages.append(page)
            listed.insert(page.ink)
            ids.insert(id)
            recovered.append(id)
        }

        // Shortest names first, so a conflict of a conflict lands after its own original.
        for name in conflicts.sorted(by: { ($0.count, $0) < ($1.count, $1) }) {
            var id = pageID(forInkFile: name)
            if ids.contains(id) { id = PageID(id.rawValue + "-recovered") }
            let originalPath = inkFolder + originalInkFile(ofConflict: name)!
            insertConflictCopy(&result, copyID: id, copyPath: inkFolder + name, originalPath: originalPath)
            listed.insert(inkFolder + name)
            ids.insert(id)
            recovered.append(id)
        }

        // Objects files no page lists: pages that only have objects.
        let objectsFolder = NibFormat.objectsFolder + "/"
        let pointers = Set(result.pages.compactMap(\.objects))
        let removedIDs = Set(completed).union(removed.filter { $0.hasSuffix(ext) }.map { pageID(forInkFile: $0) })
        let objectOrphans = objectsFiles.filter { name in
            guard name.hasSuffix(".json"), name.count > 5 else { return false }
            let id = PageID(String(name.dropLast(5)))
            return !ids.contains(id) && !pointers.contains(objectsFolder + name) && !removedIDs.contains(id)
        }
        // Plain ones first, then conflict copies shortest first (as for ink).
        let objectPlain = objectOrphans.filter { originalInkFile(ofConflict: inkName(ofObjects: $0)) == nil }.sorted()
        let objectConflicts = objectOrphans.filter { originalInkFile(ofConflict: inkName(ofObjects: $0)) != nil }
            .sorted { ($0.count, $0) < ($1.count, $1) }
        for name in objectPlain + objectConflicts {
            let id = PageID(String(name.dropLast(5)))
            let inkPath = inkFolder + inkName(ofObjects: name)
            if let original = originalInkFile(ofConflict: inkName(ofObjects: name)) {
                let originalID = pageID(forInkFile: original)
                let originalPath = result.page(originalID)?.ink ?? inkFolder + original
                insertConflictCopy(&result, copyID: id, copyPath: inkPath, originalPath: originalPath)
            } else {
                var page = result.makePage(id: id)
                page.origin = .recovered
                result.pages.append(page)
            }
            guard let i = result.index(of: id) else { continue }
            result.pages[i].ink = inkPath
            result.pages[i].inked = present.contains(inkName(ofObjects: name))
            result.pages[i].objects = objectsFolder + name
            ids.insert(id)
            recovered.append(id)
        }

        return Recovery(manifest: result, recovered: recovered, completedRemovals: completed)
    }

    /// `<id>.nibink` for the objects file `<id>.json`.
    static func inkName(ofObjects name: String) -> String {
        String(name.dropLast(5)) + "." + NibFormat.inkExtension
    }

    /// Inserts a conflict page after its original and after the original's earlier conflict copies.
    /// Does nothing if a page already uses `copyPath`. Without an original it is appended.
    public static func insertConflictCopy(_ m: inout Manifest, copyID: PageID, copyPath: String, originalPath: String) {
        guard !m.pages.contains(where: { $0.ink == copyPath }) else { return }
        let ext = "." + NibFormat.inkExtension
        let originalStem = String(originalPath.dropLast(ext.count))
        var page: Page
        var insertAt = m.pages.count
        if let i = m.pages.firstIndex(where: { $0.ink == originalPath }) {
            let original = m.pages[i]
            page = Page(id: copyID, size: original.size, paper: original.paper, ink: copyPath, inked: true,
                        inkContentVersion: original.inkContentVersion, origin: .conflict)
            insertAt = i + 1
            while insertAt < m.pages.count, m.pages[insertAt].ink.hasPrefix(originalStem + conflictMarker) {
                insertAt += 1
            }
        } else {
            page = m.makePage(id: copyID)
            page.ink = copyPath
            page.inked = true
            page.origin = .conflict
        }
        m.pages.insert(page, at: insertAt)
    }

    /// Three-way-ish merge after someone else rewrote the manifest: the remote page order, plus pages
    /// we added (placed after the nearest page before them in our order), minus pages we removed,
    /// plus our title, cover and defaults if we edited them. Unknown fields come from remote.
    /// Pages in both keep the remote entry with `inked` OR-ed and the higher `inkContentVersion`.
    /// The outline is ours when we edited it, else remote's, as a whole; bookmark flags we changed
    /// (`localBookmarks`) and page labels we set (`localLabels`, "" for removed) are applied on top. The outline
    /// is then pruned against the merged pages.
    public static func merge(local: Manifest, remote: Manifest, localAdded: Set<PageID>,
                             localRemoved: Set<PageID>, localMetadataEdited: Bool,
                             localOutlineEdited: Bool = false,
                             localBookmarks: [PageID: Bool] = [:],
                             localLabels: [PageID: String] = [:]) -> Manifest {
        var result = remote
        let localByID = Dictionary(local.pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var pages = remote.pages.filter { !localRemoved.contains($0.id) }.map { page -> Page in
            guard let mine = localByID[page.id] else { return page }
            var p = page
            p.inked = page.inked || mine.inked
            p.inkContentVersion = [page.inkContentVersion, mine.inkContentVersion].compactMap { $0 }.max()
            if p.objects == nil { p.objects = mine.objects }
            return p
        }
        var present = Set(pages.map(\.id))
        for (i, page) in local.pages.enumerated() where localAdded.contains(page.id) && !present.contains(page.id) {
            var at = 0
            for prior in local.pages[..<i].reversed() {
                if let j = pages.firstIndex(where: { $0.id == prior.id }) { at = j + 1; break }
            }
            pages.insert(page, at: at)
            present.insert(page.id)
        }
        for i in pages.indices {
            if let flag = localBookmarks[pages[i].id] { pages[i].bookmarked = flag }
            if let label = localLabels[pages[i].id] { pages[i].label = Page.normalizedLabel(label) }
        }
        if pages.contains(where: { $0.label != nil }) { result.formatVersion = max(result.formatVersion, 2) }
        result.pages = pages
        result.outline = OutlineEntry.pruned(localOutlineEdited ? local.outline : remote.outline,
                                             keeping: present)
        if localMetadataEdited {
            result.title = local.title
            result.cover = local.cover
            result.defaults = local.defaults
        }
        result.modifiedAt = max(local.modifiedAt, remote.modifiedAt)
        return result
    }
}
