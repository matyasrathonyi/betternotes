import Foundation
import NibFormat
import Testing
@testable import NibStore

@Suite struct RootDecisionTests {
    let url = URL(filePath: "/tmp/container")

    @Test func availabilityMatrix() {
        #expect(CloudAvailability.decide(containerID: nil, hasToken: true, containerURL: url) == .buildHasNoICloud)
        #expect(CloudAvailability.decide(containerID: " ", hasToken: true, containerURL: url) == .buildHasNoICloud)
        #expect(CloudAvailability.decide(containerID: "iCloud.x", hasToken: false, containerURL: url) == .signedOut)
        #expect(CloudAvailability.decide(containerID: "iCloud.x", hasToken: false, containerURL: nil) == .signedOut)
        #expect(CloudAvailability.decide(containerID: "iCloud.x", hasToken: true, containerURL: nil) == .notEntitled)
        #expect(CloudAvailability.decide(containerID: "iCloud.x", hasToken: true, containerURL: url) == .available(url))
    }

    @Test func savedICloudNeverFallsBackToLocal() {
        for a in [CloudAvailability.signedOut, .notEntitled, .buildHasNoICloud] {
            let d = RootDecision.decide(saved: .iCloud, availability: a)
            #expect(d == .iCloudUnavailable(a))
            #expect(d.modeToPersist == nil)
        }
        #expect(RootDecision.decide(saved: .iCloud, availability: .available(url)) == .useICloud(container: url))
    }

    @Test func firstLaunchAndLocal() {
        #expect(RootDecision.decide(saved: nil, availability: .available(url)) == .useICloud(container: url))
        #expect(RootDecision.decide(saved: nil, availability: .signedOut) == .useLocal(offerICloudMigration: false))
        #expect(RootDecision.decide(saved: .local, availability: .available(url)) == .useLocal(offerICloudMigration: true))
        #expect(RootDecision.decide(saved: .local, availability: .signedOut) == .useLocal(offerICloudMigration: false))
        #expect(RootDecision.decide(saved: nil, availability: .signedOut).modeToPersist == .local)
    }

    @Test func rootLayouts() {
        let support = URL(filePath: "/app/Library/Application Support")
        let local = StorageRoot.local(documents: URL(filePath: "/app/Documents"), applicationSupport: support)
        #expect(local.trash.path == "/app/Library/Application Support/Nib/Recently Deleted")
        #expect(local.snapshots.path == "/app/Library/Application Support/Nib/Snapshots")
        let cloud = StorageRoot.iCloud(container: url, applicationSupport: support)
        #expect(cloud.documents.path == "/tmp/container/Documents")
        #expect(cloud.trash.path == "/tmp/container/Recently Deleted")
        #expect(cloud.support.path == "/app/Library/Application Support/Nib")
    }
}

@Suite struct ManifestMergeTests {
    func manifest(_ ids: [String], title: String = "T") -> Manifest {
        var m = Manifest(id: "N", title: title, createdAt: Date(timeIntervalSince1970: 0))
        m.pages = ids.map { m.makePage(id: PageID($0)) }
        return m
    }

    @Test func remoteOrderPlusAddedMinusRemoved() {
        let local = manifest(["a", "x", "b", "c"])
        let remote = manifest(["c", "a", "b", "r"])
        let merged = ManifestMerge.merge(local: local, remote: remote, localAdded: [PageID("x")],
                                         localRemoved: [PageID("c")], localMetadataEdited: false)
        #expect(merged.pages.map(\.id.rawValue) == ["a", "x", "b", "r"])
    }

    @Test func addedPageWithNoPredecessorGoesFirst() {
        let merged = ManifestMerge.merge(local: manifest(["new", "a"]), remote: manifest(["a"]),
                                         localAdded: [PageID("new")], localRemoved: [], localMetadataEdited: false)
        #expect(merged.pages.map(\.id.rawValue) == ["new", "a"])
    }

    @Test func titleRule() {
        let local = manifest(["a"], title: "Mine")
        let remote = manifest(["a"], title: "Theirs")
        #expect(ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                    localMetadataEdited: false).title == "Theirs")
        #expect(ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                    localMetadataEdited: true).title == "Mine")
    }

    @Test func inkedIsOredAndContentVersionMaxed() {
        var local = manifest(["a"])
        local.pages[0].inked = true
        local.pages[0].inkContentVersion = 3
        var remote = manifest(["a"])
        remote.pages[0].inkContentVersion = 1
        let merged = ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                         localMetadataEdited: false)
        #expect(merged.pages[0].inked)
        #expect(merged.pages[0].inkContentVersion == 3)
    }

    @Test func orphansRecoveredDeterministically() {
        let m = manifest(["a", "b"])
        let files = ["b.nibink", "zz.nibink", "a.nibink", "a.conflict-0000beef.nibink",
                     "yy.nibink", "a.conflict-0000aaaa.nibink", "b.conflict-12345678.nibink",
                     "notes.txt"]
        let r1 = ManifestMerge.recoverOrphans(m, inkFiles: files)
        let r2 = ManifestMerge.recoverOrphans(m, inkFiles: files.reversed())
        #expect(r1 == r2)
        #expect(r1.manifest.pages.map(\.id.rawValue) == [
            "a", "a.conflict-0000aaaa", "a.conflict-0000beef",
            "b", "b.conflict-12345678",
            "yy", "zz",
        ])
        let byID = Dictionary(uniqueKeysWithValues: r1.manifest.pages.map { ($0.id.rawValue, $0) })
        #expect(byID["a.conflict-0000aaaa"]?.origin == .conflict)
        #expect(byID["a.conflict-0000aaaa"]?.ink == "ink/a.conflict-0000aaaa.nibink")
        #expect(byID["yy"]?.origin == .recovered)
        #expect(byID["yy"]?.inked == true)
        #expect(byID["a"]?.origin == nil)
        #expect(r1.recovered.count == 5)
    }

    @Test func conflictOfMissingOriginalIsAppended() {
        let r = ManifestMerge.recoverOrphans(manifest(["a"]), inkFiles: ["q.conflict-00000001.nibink"])
        #expect(r.manifest.pages.map(\.id.rawValue) == ["a", "q.conflict-00000001"])
        #expect(r.manifest.pages[1].origin == .conflict)
    }

    @Test func conflictOfAConflictLandsAfterIt() {
        let r = ManifestMerge.recoverOrphans(manifest(["a", "b"]), inkFiles: [
            "a.nibink", "a.conflict-11111111.conflict-22222222.nibink", "a.conflict-11111111.nibink",
        ])
        #expect(r.manifest.pages.map(\.id.rawValue) == [
            "a", "a.conflict-11111111", "a.conflict-11111111.conflict-22222222", "b",
        ])
    }

    /// Objects files no page lists come back as pages without ink.
    @Test func orphanObjectsFilesAreRecovered() {
        var m = manifest(["a", "b"])
        m.pages[1].objects = "objects/b.json"
        let r = ManifestMerge.recoverOrphans(m, inkFiles: ["a.nibink", "c.nibink"], removedFiles: ["gone.nibink"],
                                             objectsFiles: ["a.json", "b.json", "c.json", "x.json", "gone.json",
                                                            "a.conflict-0000beef.json", "notes.txt"])
        #expect(r.manifest.pages.map(\.id.rawValue) == ["a", "a.conflict-0000beef", "b", "c", "x"])
        let byID = Dictionary(uniqueKeysWithValues: r.manifest.pages.map { ($0.id.rawValue, $0) })
        #expect(byID["x"]?.origin == .recovered)
        #expect(byID["x"]?.inked == false)
        #expect(byID["x"]?.objects == "objects/x.json")
        #expect(byID["x"]?.ink == "ink/x.nibink")
        #expect(byID["a.conflict-0000beef"]?.origin == .conflict)
        #expect(byID["a.conflict-0000beef"]?.inked == false)
        #expect(byID["a.conflict-0000beef"]?.objects == "objects/a.conflict-0000beef.json")
        // c came back from its ink (the default objects path still finds its objects).
        #expect(byID["c"]?.inked == true)
        #expect(Set(r.recovered.map(\.rawValue)) == ["a.conflict-0000beef", "c", "x"])
        let again = ManifestMerge.recoverOrphans(m, inkFiles: ["c.nibink", "a.nibink"], removedFiles: ["gone.nibink"],
                                                 objectsFiles: ["x.json", "a.conflict-0000beef.json", "gone.json", "c.json"])
        #expect(again == r)
    }

    @Test func objectsOfAFinishedRemovalAreNotRecovered() {
        var m = manifest(["a", "b"])
        m.pages[1].inked = true
        // Removal of b was interrupted after its ink moved, before its objects did.
        let r = ManifestMerge.recoverOrphans(m, inkFiles: ["a.nibink"], removedFiles: ["b.nibink"],
                                             objectsFiles: ["b.json"])
        #expect(r.manifest.pages.map(\.id.rawValue) == ["a"])
        #expect(r.completedRemovals.map(\.rawValue) == ["b"])
    }

    @Test func nothingToRecoverIsUnchanged() {
        let m = manifest(["a"])
        let r = ManifestMerge.recoverOrphans(m, inkFiles: ["a.nibink"])
        #expect(!r.changed)
        #expect(r.manifest == m)
    }

    @Test func conflictPathNaming() {
        #expect(ManifestMerge.conflictPath(forInk: "ink/P.nibink", tag: "0badf00d") == "ink/P.conflict-0badf00d.nibink")
        #expect(ManifestMerge.originalInkFile(ofConflict: "P.conflict-0badf00d.nibink") == "P.nibink")
        #expect(ManifestMerge.originalInkFile(ofConflict: "P.nibink") == nil)
    }
}

@Suite struct NameTests {
    @Test func sanitize() {
        #expect(NameRules.sanitize("  Biology  ") == "Biology")
        #expect(NameRules.sanitize("a/b:c") == "a-b-c")
        #expect(NameRules.sanitize("..hidden") == "hidden")
        #expect(NameRules.sanitize("   ") == "Untitled")
        #expect(NameRules.sanitize("tab\there\u{0}") == "tabhere")
        #expect(NameRules.sanitize(String(repeating: "x", count: 300)).count == 200)
    }

    @Test func collisionWithExistingName() {
        #expect(NameRules.notebookPackageName(title: "Bio", notebookID: "ABCD", existing: [], gather: .gathered) == "Bio.nibnote")
        #expect(NameRules.notebookPackageName(title: "Bio", notebookID: "ABCD", existing: ["Bio.nibnote"],
                                              gather: .gathered) == "Bio 2.nibnote")
        #expect(NameRules.notebookPackageName(title: "Bio", notebookID: "ABCD", existing: ["bio.nibnote", "Bio 2.nibnote"],
                                              gather: .gathered) == "Bio 3.nibnote")
    }

    @Test func placeholderCountsAsExisting() throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        try lib.foreignWrite(Data("x".utf8), lib.root.documents, ".Bio.nibnote.icloud")
        let names = NameRules.existingNames(in: lib.root.documents)
        #expect(names == ["Bio.nibnote"])
        #expect(NameRules.notebookPackageName(title: "Bio", notebookID: "1", existing: names, gather: .gathered) == "Bio 2.nibnote")
    }

    @Test func timedOutGatherAlwaysSuffixes() {
        #expect(NameRules.notebookPackageName(title: "Bio", notebookID: "6F1C2D9E-0000", existing: [],
                                              gather: .timedOut) == "Bio (6f1c).nibnote")
    }

    @Test func createUsesNextFreeName() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let a = try await NotebookPackage.create(in: lib.root.documents, title: "Bio")
        let b = try await NotebookPackage.create(in: lib.root.documents, title: "Bio")
        let c = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", knownNames: ["Bio 3.nibnote"])
        #expect(await a.url.lastPathComponent == "Bio.nibnote")
        #expect(await b.url.lastPathComponent == "Bio 2.nibnote")
        #expect(await c.url.lastPathComponent == "Bio 4.nibnote")
        let d = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", gather: .timedOut)
        let id = await d.manifest.id.lowercased().prefix(4)
        #expect(await d.url.lastPathComponent == "Bio (\(id)).nibnote")
    }
}

@Suite struct TrashTests {
    @Test func trashRestoreAndClash() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        let folder = try await scanner.createFolder(named: "Folder A")
        let pkg = try await NotebookPackage.create(in: folder, title: "Biology", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("keep me"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()

        let item = try await scanner.delete(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(item.record?.originalPath == "Folder A/Biology.nibnote")
        #expect(item.kind == .notebook)
        #expect(item.displayName == "Biology.nibnote")
        #expect(item.url.lastPathComponent.hasPrefix("Biology "))
        #expect(item.url.pathExtension == "nibnote")
        #expect(FileManager.default.fileExists(atPath: item.url.appending(path: "trash.json").path))
        let listed = try await scanner.trash.items()
        #expect(listed == [item])

        // Something new took the name meanwhile: restore gets " 2".
        _ = try await NotebookPackage.create(in: folder, title: "Biology")
        let restored = try await scanner.trash.restore(item)
        #expect(restored.lastPathComponent == "Biology 2.nibnote")
        #expect(!FileManager.default.fileExists(atPath: restored.appending(path: "trash.json").path))
        #expect(try lib.read(restored, "ink/\(p1).nibink") == ink("keep me"))
        #expect(try await scanner.trash.items().isEmpty)
    }

    @Test func restoreRecreatesMissingParentFolder() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        let folder = try await scanner.createFolder(named: "Gone")
        let pkg = try await NotebookPackage.create(in: folder, title: "N")
        let item = try await scanner.delete(await pkg.url)
        try FileManager.default.removeItem(at: folder)
        let restored = try await scanner.trash.restore(item)
        #expect(relativePath(of: restored, in: lib.root.documents) == "Gone/N.nibnote")
    }

    @Test func folderTrashAndRestore() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        let folder = try await scanner.createFolder(named: "Physics")
        _ = try await NotebookPackage.create(in: folder, title: "Waves")
        let item = try await scanner.delete(folder)
        #expect(item.kind == .folder)
        #expect(try await scanner.scan().isEmpty)
        let restored = try await scanner.trash.restore(item)
        #expect(restored.lastPathComponent == "Physics")
        #expect(try await scanner.scan().map(\.relativePath) == ["Physics", "Physics/Waves.nibnote"])
    }

    @Test func expiryPolicy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func item(daysAgo: Double?) -> TrashItem {
            TrashItem(url: URL(filePath: "/t/\(UUID().uuidString)"),
                      record: daysAgo.map { TrashRecord(originalPath: "x", trashedAt: now.addingTimeInterval(-$0 * 86_400), kind: .notebook) })
        }
        let d29 = item(daysAgo: 29), d31 = item(daysAgo: 31), d30 = item(daysAgo: 30), unknown = item(daysAgo: nil)
        let expired = TrashPolicy.expired([d29, d31, d30, unknown], now: now)
        #expect(Set(expired) == [d31, d30])
    }

    @Test func purgeSkippedBeforeGatherAndRemovesExpired() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        let old = try await NotebookPackage.create(in: lib.root.documents, title: "Old")
        let fresh = try await NotebookPackage.create(in: lib.root.documents, title: "Fresh")
        let now = Date.nibNow()
        let oldItem = try await scanner.trash.trash(await old.url, now: now.addingTimeInterval(-31 * 86_400))
        let freshItem = try await scanner.trash.trash(await fresh.url, now: now)

        #expect(try await scanner.trash.purgeExpired(now: now, gather: .gathering).isEmpty)
        #expect(try await scanner.trash.purgeExpired(now: now, gather: .timedOut).isEmpty)
        #expect(FileManager.default.fileExists(atPath: oldItem.url.path))

        let purged = try await scanner.trash.purgeExpired(now: now, gather: .gathered)
        #expect(purged.map(\.url) == [oldItem.url])
        #expect(!FileManager.default.fileExists(atPath: oldItem.url.path))
        #expect(FileManager.default.fileExists(atPath: freshItem.url.path))
    }

    @Test func itemWithoutRecordIsNeverPurged() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let store = TrashStore(root: lib.root)
        let stray = lib.root.trash.appending(path: "Stray 12345678.nibnote")
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        let purged = try await store.purgeExpired(now: Date().addingTimeInterval(400 * 86_400), gather: .gathered)
        #expect(purged.isEmpty)
        #expect(FileManager.default.fileExists(atPath: stray.path))
    }
}

@Suite struct SnapshotTests {
    func info(_ id: String, _ date: Date, bytes: Int64 = 10, reason: SnapshotReason = .periodic) -> SnapshotInfo {
        let folder = URL(filePath: "/s/\(id)/\(Stamp.string(date))-\(reason.rawValue)")
        return SnapshotInfo(notebookID: id, folder: folder, package: folder.appending(path: "x.nibnote"),
                            date: date, reason: reason, bytes: bytes)
    }

    /// The newest `beforeInkConversion` snapshot of a notebook survives every rule (age, the
    /// per-notebook byte cap, the global cap); older ones go as usual.
    @Test func newestConversionSnapshotIsNeverPruned() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        let older = info("N", now.addingTimeInterval(-30 * day), reason: .beforeInkConversion)
        let conversion = info("N", now.addingTimeInterval(-20 * day), bytes: 400 << 20, reason: .beforeInkConversion)
        var snaps = [older, conversion]
        snaps += (0..<8).map { info("N", now.addingTimeInterval(-Double($0) * 3600), bytes: 300 << 20) }
        // Another notebook over the global cap on its own.
        snaps += (0..<3).map { info("M", now.addingTimeInterval(-Double($0) * 60), bytes: 900 << 20) }
        let doomed = Set(SnapshotPolicy.toDelete(snaps, now: now).map(\.folder))
        #expect(!doomed.contains(conversion.folder))
        #expect(doomed.contains(older.folder))
        // The usual rules still apply to the rest: the per-notebook cap left at most 1 GB of periodic ones.
        let keptN = snaps.filter { $0.notebookID == "N" && !doomed.contains($0.folder) && $0.reason == .periodic }
        #expect(keptN.reduce(Int64(0)) { $0 + $1.bytes } + conversion.bytes <= SnapshotPolicy.byteCap)
    }

    @Test func snapshotBeforeFirstWriteOfSession() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.id
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        let store = SnapshotStore(root: lib.root)
        // Creating a notebook takes no snapshot (nothing to protect yet).
        #expect(await store.list(notebookID: id).isEmpty)

        // A new session: opening alone takes none; the first write does, with the pre-write content.
        let session = try await NotebookPackage.open(url, root: lib.root)
        #expect(await store.list(notebookID: id).isEmpty)
        _ = try await session.loadPage(p1)
        try await session.stage(page: p1, data: ink("v2"), contentVersion: 1, editGeneration: 1)
        try await session.flush()
        try await session.stage(page: p1, data: ink("v3"), contentVersion: 1, editGeneration: 2)
        try await session.flush()
        let snaps = await store.list(notebookID: id)
        #expect(snaps.count == 1)
        #expect(snaps[0].reason == .sessionStart)
        #expect(try Data(contentsOf: snaps[0].package.appending(path: "ink/\(p1).nibink")) == ink("v1"))
        #expect(snaps[0].package.lastPathComponent == "A.nibnote")
    }

    @Test func atMostOnePerTenMinutes() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A")
        let url = await pkg.url
        let store = SnapshotStore(root: lib.root)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try await store.take(url, notebookID: "N", reason: .sessionStart, now: t0) != nil)
        #expect(try await store.take(url, notebookID: "N", reason: .sessionStart, now: t0.addingTimeInterval(60)) == nil)
        #expect(try await store.take(url, notebookID: "N", reason: .periodic, now: t0.addingTimeInterval(599)) == nil)
        // Conflict and migration snapshots are never throttled.
        #expect(try await store.take(url, notebookID: "N", reason: .beforeConflict, now: t0.addingTimeInterval(61)) != nil)
        #expect(try await store.take(url, notebookID: "N", reason: .periodic, now: t0.addingTimeInterval(700)) != nil)
        // Same second twice still gives two folders.
        #expect(try await store.take(url, notebookID: "N", reason: .manual, now: t0.addingTimeInterval(700)) != nil)
        #expect(await store.list(notebookID: "N").count == 4)
    }

    @Test func retentionPolicy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hour: TimeInterval = 3600
        // 8 snapshots today (an hour apart), then one per day for 10 days back.
        var snaps = (0..<8).map { info("N", now.addingTimeInterval(-Double($0) * hour)) }
        snaps += (1...10).map { info("N", now.addingTimeInterval(-Double($0) * 86_400)) }
        let doomed = Set(SnapshotPolicy.toDelete(snaps, now: now).map(\.folder))
        let kept = snaps.filter { !doomed.contains($0.folder) }
        // Newest 5 today, plus one per day for days 1...6 (day 7 is at the 7-day edge and goes).
        #expect(kept.count == 5 + 6)
        #expect(kept.contains(snaps[0]))
        #expect(!kept.contains(snaps[7]))
        #expect(!kept.contains { now.timeIntervalSince($0.date) >= 7 * 86_400 })
    }

    @Test func byteCapDropsOldestButKeepsNewest() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snaps = (0..<3).map { info("N", now.addingTimeInterval(-Double($0) * 60), bytes: 600 << 20) }
        let doomed = SnapshotPolicy.toDelete(snaps, now: now)
        #expect(doomed.map(\.date) == [snaps[2].date, snaps[1].date])
        let single = [info("M", now, bytes: 5 << 30)]
        #expect(SnapshotPolicy.toDelete(single, now: now).isEmpty)
    }

    @Test func globalCapAcrossNotebooksKeepsEachNewest() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Three notebooks, two snapshots each of 500 MB: 3 GB in all, over the 2 GB cap.
        var snaps: [SnapshotInfo] = []
        for (n, id) in ["A", "B", "C"].enumerated() {
            snaps.append(info(id, now.addingTimeInterval(-Double(n) * 60), bytes: 500 << 20))
            snaps.append(info(id, now.addingTimeInterval(-Double(n) * 60 - 3600), bytes: 500 << 20))
        }
        let doomed = SnapshotPolicy.toDelete(snaps, now: now)
        // The two oldest older-copies go (C's, then B's); every notebook keeps its newest.
        #expect(doomed.count == 2)
        for id in ["A", "B", "C"] {
            let newest = snaps.filter { $0.notebookID == id }.max { $0.date < $1.date }!
            #expect(!doomed.contains(newest))
        }
        // Under the cap nothing extra goes.
        #expect(SnapshotPolicy.toDelete(snaps, now: now, globalByteCap: 4 << 30).isEmpty)
    }

    @Test func snapshotSizeIsStoredWhenTaken() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Sized")
        let url = await pkg.url
        let id = await pkg.manifest.id
        _ = try await pkg.close()
        let store = SnapshotStore(root: lib.root)
        let taken = try #require(try await store.take(url, notebookID: id, reason: .manual))
        #expect(taken.bytes > 0)
        #expect(SnapshotStore.readSize(in: taken.folder) == taken.bytes)
        let listed = await store.list(notebookID: id)
        #expect(listed.count == 1 && listed[0].bytes == taken.bytes && listed[0].package == taken.package)
        #expect(await store.list(notebookID: id, sizes: false)[0].bytes == 0)
    }

    @Test func pruneDeletesOnDisk() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A")
        let url = await pkg.url
        let store = SnapshotStore(root: lib.root)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<7 {
            try await store.take(url, notebookID: "N", reason: .manual, now: t0.addingTimeInterval(Double(i) * 60))
        }
        let deleted = await store.prune(now: t0.addingTimeInterval(400))
        #expect(deleted.count == 2)
        #expect(await store.list(notebookID: "N").count == 5)
    }
}

@Suite struct LibraryScannerTests {
    @Test func scanCreateRenameMoveDelete() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        let school = try await scanner.createFolder(named: "School")
        let physics = try await scanner.createFolder(named: "Physics", in: school)
        let school2 = try await scanner.createFolder(named: "School")
        #expect(school2.lastPathComponent == "School 2")
        _ = try await NotebookPackage.create(in: lib.root.documents, title: "Diary")
        let waves = try await NotebookPackage.create(in: physics, title: "Waves")
        try lib.foreignWrite(Data("x".utf8), lib.root.documents, ".nib")
        try lib.foreignWrite(Data("x".utf8), lib.root.documents, "stray.txt")

        var entries = try await scanner.scan()
        #expect(entries.map(\.relativePath) == ["Diary.nibnote", "School", "School/Physics",
                                                 "School/Physics/Waves.nibnote", "School 2"])
        #expect(entries.first { $0.relativePath == "Diary.nibnote" }?.kind == .notebook)
        #expect(entries.first { $0.relativePath == "Diary.nibnote" }?.displayName == "Diary")
        #expect(entries.first { $0.relativePath == "School/Physics/Waves.nibnote" }?.parentPath == "School/Physics")
        #expect(try await scanner.entries(in: "").map(\.displayName) == ["Diary", "School", "School 2"])

        // Rename keeps the extension; a clash throws.
        let wavesURL = await waves.url
        let renamed = try await scanner.rename(wavesURL, to: "Optics")
        #expect(renamed.lastPathComponent == "Optics.nibnote")
        await #expect(throws: StoreError.nameTaken("School 2")) { _ = try await scanner.rename(school, to: "School 2") }

        // Move to the root; a folder cannot move into its own subfolder.
        let moved = try await scanner.move(renamed)
        #expect(relativePath(of: moved, in: lib.root.documents) == "Optics.nibnote")
        await #expect(throws: StoreError.invalidMove("School")) { _ = try await scanner.move(school, to: physics) }
        let movedFolder = try await scanner.move(school2, to: school)
        #expect(relativePath(of: movedFolder, in: lib.root.documents) == "School/School 2")

        // Delete goes to Recently Deleted, not away.
        let item = try await scanner.delete(moved)
        entries = try await scanner.scan()
        #expect(!entries.contains { $0.displayName == "Optics" })
        #expect(try await scanner.trash.items().map(\.url) == [item.url])
    }

    @Test func moveClashGetsSuffix() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        let folder = try await scanner.createFolder(named: "F")
        _ = try await NotebookPackage.create(in: lib.root.documents, title: "N")
        let inner = try await NotebookPackage.create(in: folder, title: "N")
        let moved = try await scanner.move(await inner.url)
        #expect(moved.lastPathComponent == "N 2.nibnote")
    }

    @Test func refusesItemsOutsideTheLibrary() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        await #expect(throws: StoreError.self) { _ = try await scanner.delete(lib.base) }
        await #expect(throws: StoreError.self) { _ = try await scanner.delete(lib.root.documents) }
    }

    @Test func placeholdersAreListedAsNotDownloaded() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        try lib.foreignWrite(Data("x".utf8), lib.root.documents, ".Remote.nibnote.icloud")
        let entries = try await LibraryScanner(root: lib.root).scan()
        #expect(entries.count == 1)
        #expect(entries[0].displayName == "Remote")
        #expect(entries[0].downloadState == .notDownloaded)
    }
}

@Suite struct PackageIOTests {
    @Test func coordinatedReadAndWrite() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let io = PackageIO()
        let file = lib.root.documents.appending(path: "f.json")
        try await io.write(file) { u in try io.writeFile(Data("hello".utf8), to: u) }
        let back = try await io.read(file) { u in try Data(contentsOf: u) }
        #expect(back == Data("hello".utf8))
    }

    @Test func moveRefusesExistingDestination() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let io = PackageIO()
        let a = lib.root.documents.appending(path: "a")
        let b = lib.root.documents.appending(path: "b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        await #expect(throws: StoreError.nameTaken("b")) { try await io.move(from: a, to: b) }
        #expect(FileManager.default.fileExists(atPath: a.path))
    }

    @Test func faultInjectorCounts() throws {
        let f = FaultInjector(failFromWrite: 2)
        let url = URL(filePath: "/tmp/x")
        try f.beforeWrite(url)
        #expect(throws: StoreError.faultInjected("x")) { try f.beforeWrite(url) }
        f.disarm()
        try f.beforeWrite(url)
        #expect(f.writesSeen == 3)
    }
}
