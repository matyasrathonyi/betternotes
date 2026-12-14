import CryptoKit
import Foundation
import Testing
import NibFormat
@testable import NibStore

// Host tests for iCloud mode. Temp directories only; nothing here touches iCloud.

private func makeNotebook(_ lib: TempLibrary, _ rel: String, title: String, inkPages: [String: Data] = [:]) throws -> URL {
    let url = lib.root.documents.appending(path: rel, directoryHint: .isDirectory)
    var m = Manifest(title: title)
    m.pages = [m.makePage()]
    for (id, _) in inkPages.sorted(by: { $0.key < $1.key }) {
        var p = m.makePage()
        p.id = PageID(id)
        p.ink = "ink/\(id).nibink"
        p.inked = true
        m.pages.append(p)
    }
    try FileManager.default.createDirectory(at: url.appending(path: "ink"), withIntermediateDirectories: true)
    try NibJSON.encode(m).write(to: url.appending(path: NibFormat.manifestFileName))
    for (id, data) in inkPages { try data.write(to: url.appending(path: "ink/\(id).nibink")) }
    return url
}

@Suite struct ConflictPlanTests {
    let base = URL(filePath: "/v", directoryHint: .isDirectory)

    @Test func everyLoserIsKeptSomewhere() {
        let date = Date(timeIntervalSince1970: 1_793_000_000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let candidates = [
            ConflictCandidate(item: "", contentURL: base.appending(path: "a"), savingComputer: "iPad", modified: date),
            ConflictCandidate(item: "manifest.json", contentURL: base.appending(path: "b")),
            ConflictCandidate(item: "ink/p1.nibink", contentURL: base.appending(path: "c")),
            ConflictCandidate(item: "objects/p1.json", contentURL: base.appending(path: "d")),
            ConflictCandidate(item: "thumbs/p1.png", contentURL: base.appending(path: "e")),
        ]
        let actions = ConflictPlan.plan(candidates, title: "Biology",
                                        existingNames: ["Biology (conflict iPad 2026-10-26 0733).nibnote"],
                                        calendar: cal)
        #expect(actions == [
            .copyAsNotebook(candidate: 0, fileName: "Biology (conflict iPad 2026-10-26 0733) 2.nibnote",
                            title: "Biology (conflict iPad 2026-10-26 0733)"),
            .mergeManifest(candidate: 1),
            .keepAsConflictFile(candidate: 2),
            .keepAsConflictFile(candidate: 3),
            .discard(candidate: 4),
        ])
    }

    @Test func titleWithoutDeviceOrDate() {
        #expect(ConflictPlan.conflictTitle("Notes", device: "  ", date: nil) == "Notes (conflict)")
    }
}

@Suite struct ConflictApplyTests {
    @Test func inkLoserBecomesAConflictPageOnOpen() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio", inkPages: ["p1": ink("mine")])
        let loser = lib.base.appending(path: "loser.nibink")
        try ink("theirs").write(to: loser)
        let c = [ConflictCandidate(item: "ink/p1.nibink", contentURL: loser)]
        let actions = ConflictPlan.plan(c, title: "Bio", existingNames: [])
        let path = "ink/p1.conflict-\(ConflictPlan.contentTag(ink("theirs"))).nibink"
        let report = await ConflictApply.apply(actions, candidates: c, package: pkg, root: lib.root, io: PackageIO())
        #expect(report.kept == [0])
        #expect(report.conflictFiles == [path])
        #expect(try lib.read(pkg, "ink/p1.nibink") == ink("mine"))
        #expect(try lib.read(pkg, path) == ink("theirs"))
        let opened = try await NotebookPackage.open(pkg, root: lib.root, attachPresenter: false)
        let pages = await opened.manifest.pages
        #expect(pages.count == 3)
        #expect(pages[2].origin == .conflict)
        #expect(pages[2].ink == path)
    }

    @Test func manifestLoserPagesAreUnionMerged() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio")
        let current = try lib.manifestOnDisk(pkg)
        var loser = current
        var extra = loser.makePage()
        extra.id = PageID("extra")
        loser.pages.append(extra)
        loser.title = "Other title"
        let loserURL = lib.base.appending(path: "manifest-loser.json")
        try NibJSON.encode(loser).write(to: loserURL)
        let c = [ConflictCandidate(item: "manifest.json", contentURL: loserURL)]
        let report = await ConflictApply.apply(ConflictPlan.plan(c, title: "Bio", existingNames: []),
                                               candidates: c, package: pkg, root: lib.root, io: PackageIO())
        #expect(report.mergedManifest)
        let merged = try lib.manifestOnDisk(pkg)
        #expect(merged.pages.map(\.id) == current.pages.map(\.id) + [PageID("extra")])
        #expect(merged.title == "Bio")
        #expect(lib.exists(pkg, NibFormat.previousManifestFileName))
    }

    @Test func packageLoserBecomesANewNotebook() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio", inkPages: ["p1": ink("mine")])
        let loser = try makeNotebook(lib, "../loser.nibnote", title: "Bio", inkPages: ["p1": ink("theirs")])
        let c = [ConflictCandidate(item: "", contentURL: loser, savingComputer: "Mac", modified: nil)]
        let actions = ConflictPlan.plan(c, title: "Bio", existingNames: NameRules.existingNames(in: lib.root.documents))
        let report = await ConflictApply.apply(actions, candidates: c, package: pkg, root: lib.root, io: PackageIO())
        #expect(report.copies.map(\.lastPathComponent) == ["Bio (conflict Mac).nibnote"])
        let copy = report.copies[0]
        #expect(try lib.read(copy, "ink/p1.nibink") == ink("theirs"))
        #expect(try lib.manifestOnDisk(copy).id != lib.manifestOnDisk(pkg).id)
        #expect(try lib.manifestOnDisk(copy).title == "Bio (conflict Mac)")
        #expect(try lib.read(pkg, "ink/p1.nibink") == ink("mine"))
    }

    @Test func unreadableLoserIsNotMarkedKept() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio")
        let c = [ConflictCandidate(item: "ink/p1.nibink", contentURL: lib.base.appending(path: "missing"))]
        let report = await ConflictApply.apply(ConflictPlan.plan(c, title: "Bio", existingNames: []),
                                               candidates: c, package: pkg, root: lib.root, io: PackageIO())
        #expect(report.kept.isEmpty)
        #expect(report.failed.keys.sorted() == [0])
    }

    @Test func localFilesHaveNoConflicts() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio")
        #expect(CloudVersions.candidates(in: pkg).isEmpty)
        #expect(try await CloudVersions.resolveConflicts(at: pkg, root: lib.root) == nil)
    }
}

@Suite struct MigrationTests {
    func entry(_ rel: String, _ kind: LibraryEntry.Kind) -> LibraryEntry {
        let parts = rel.split(separator: "/").map(String.init)
        return LibraryEntry(id: URL(filePath: "/x/\(rel)"), kind: kind, displayName: parts.last!, relativePath: rel,
                            parentPath: parts.dropLast().joined(separator: "/"), downloadState: .current,
                            hasConflicts: false, modified: nil)
    }

    @Test func planKeepsPathsAndRenamesClashes() {
        let local = [entry("School", .folder), entry("School/Bio.nibnote", .notebook), entry("Bio.nibnote", .notebook),
                     entry("School/Deep", .folder), entry("Math.nibnote", .notebook)]
        let steps = LibraryMigration.plan(local: local, existing: ["school", "School/bio.nibnote", "Math.nibnote"])
        #expect(steps.map(\.destination) == ["School", "School/Deep", "Bio.nibnote", "Math 2.nibnote", "School/Bio 2.nibnote"])
        #expect(steps.map(\.source) == ["School", "School/Deep", "Bio.nibnote", "Math.nibnote", "School/Bio.nibnote"])
    }

    func libraries() throws -> (TempLibrary, StorageRoot) {
        let lib = try TempLibrary()
        let cloud = StorageRoot.iCloud(container: lib.base.appending(path: "Container", directoryHint: .isDirectory),
                                       applicationSupport: lib.base.appending(path: "Support", directoryHint: .isDirectory),
                                       testFolder: "Nib Test")
        return (lib, cloud)
    }

    @Test func moveIsVerifiedAndLeavesNoEmptyFolders() async throws {
        let (lib, cloud) = try libraries()
        defer { lib.cleanup() }
        #expect(cloud.documents.path.hasSuffix("Container/Documents/Nib Test"))
        #expect(cloud.trash.lastPathComponent == "Nib Test Recently Deleted")
        try FileManager.default.createDirectory(at: lib.root.documents.appending(path: "School"), withIntermediateDirectories: true)
        try Data("{\"rgba\":null}".utf8).write(to: lib.root.documents.appending(path: "School/.nibfolder.json"))
        _ = try makeNotebook(lib, "School/Bio.nibnote", title: "Bio", inkPages: ["p1": ink("a")])
        _ = try makeNotebook(lib, "Top.nibnote", title: "Top")
        let local = try await LibraryScanner(root: lib.root).scan()
        let steps = LibraryMigration.plan(local: local, existing: [])
        let report = await LibraryMigration.run(steps, from: lib.root, to: cloud, mode: .move)
        #expect(report.problems.isEmpty)
        #expect(report.notebooksDone == 2)
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: cloud.documents.appending(path: "School/Bio.nibnote/ink/p1.nibink").path))
        #expect(fm.fileExists(atPath: cloud.documents.appending(path: "School/.nibfolder.json").path))
        #expect(!fm.fileExists(atPath: lib.root.documents.appending(path: "School").path))
        #expect(!fm.fileExists(atPath: lib.root.documents.appending(path: "Top.nibnote").path))
        // A local copy was kept outside both libraries before the move.
        #expect(!(try fm.contentsOfDirectory(atPath: lib.root.snapshots.path)).isEmpty)
    }

    @Test func copyKeepsBothAndRenamesClash() async throws {
        let (lib, cloud) = try libraries()
        defer { lib.cleanup() }
        let src = try makeNotebook(lib, "Bio.nibnote", title: "Bio", inkPages: ["p1": ink("a")])
        try FileManager.default.createDirectory(at: cloud.documents.appending(path: "Bio.nibnote"), withIntermediateDirectories: true)
        let local = try await LibraryScanner(root: lib.root).scan()
        let steps = LibraryMigration.plan(local: local, existing: ["Bio.nibnote"])
        let report = await LibraryMigration.run(steps, from: lib.root, to: cloud, mode: .copy)
        #expect(report.problems.isEmpty)
        let dest = cloud.documents.appending(path: "Bio 2.nibnote")
        #expect(try LibraryMigration.fingerprintNow(dest) == LibraryMigration.fingerprintNow(src))
        #expect(FileManager.default.fileExists(atPath: src.path))
        let staging = (try? FileManager.default.contentsOfDirectory(atPath: lib.root.support.appending(path: "Staging").path)) ?? []
        #expect(staging.isEmpty)
    }

    @Test func badMoveIsReportedAndNothingIsDeleted() async throws {
        let (lib, cloud) = try libraries()
        defer { lib.cleanup() }
        let src = try makeNotebook(lib, "Bio.nibnote", title: "Bio", inkPages: ["p1": ink("a")])
        let local = try await LibraryScanner(root: lib.root).scan()
        let steps = LibraryMigration.plan(local: local, existing: [])
        // A mover that copies and corrupts: verification must catch it, and the source stays.
        let report = await LibraryMigration.run(steps, from: lib.root, to: cloud, mode: .move, mover: { a, b in
            try FileManager.default.copyItem(at: a, to: b)
            try Data("wrd-broken".utf8).write(to: b.appending(path: "ink/p1.nibink"))
        })
        #expect(report.problems.map(\.result) == [.verifyFailed])
        #expect(FileManager.default.fileExists(atPath: src.appending(path: "ink/p1.nibink").path))
    }
}

@Suite struct CloudDownloadTests {
    @Test func policy() {
        #expect(CloudDownload.next(nil, elapsed: .zero) == .open)
        #expect(CloudDownload.next(.current, elapsed: .zero) == .open)
        #expect(CloudDownload.next(.stale, elapsed: .seconds(1)) == .wait)
        #expect(CloudDownload.next(.stale, elapsed: .seconds(6)) == .open)
        #expect(CloudDownload.next(.notDownloaded, elapsed: .seconds(30)) == .wait)
        #expect(CloudDownload.next(.downloading, elapsed: .seconds(61)) == .fail)
        #expect(CloudDownload.next(.error, elapsed: .seconds(6)) == .fail)
    }

    @Test func urlStatusStringsDifferFromMetadataOnes() {
        #expect(CloudDownload.from(urlStatus: .current, isDownloading: false, hasError: false) == .current)
        #expect(CloudDownload.from(urlStatus: .downloaded, isDownloading: false, hasError: false) == .stale)
        #expect(CloudDownload.from(urlStatus: .notDownloaded, isDownloading: true, hasError: false) == .downloading)
        #expect(URLUbiquitousItemDownloadingStatus.current.rawValue != NSMetadataUbiquitousItemDownloadingStatusCurrent)
    }

    /// From a field log: a package read as downloading for a moment right after the request, and the open slept a
    /// whole 400 ms poll. Now the first poll comes after 25 ms. Fails on the old code (400 ms). The waits asked for
    /// are recorded, not timed, so the test holds on a loaded Mac.
    @Test func briefDownloadingWaitsOneShortPoll() async throws {
        var answers: [DownloadState] = [.current, .downloading, .current]
        var requests = 0
        var waits: [Duration] = []
        try await CloudDownload.ensureDownloaded(URL(filePath: "/tmp/x.nibnote"), timeout: .seconds(60), progress: nil,
                                                 read: { _ in answers.isEmpty ? .current : answers.removeFirst() },
                                                 request: { _ in requests += 1 }, sleep: { waits.append($0) })
        #expect(requests == 1)
        #expect(answers.isEmpty)
        #expect(waits == [.milliseconds(25)])
    }

    /// A package iCloud only confirms (stale, then downloading for a moment, then current): the first polls are short.
    @Test func confirmationIsPolledShortFirst() async throws {
        var answers: [DownloadState] = [.stale, .downloading, .downloading, .current]
        var requests = 0
        var waits: [Duration] = []
        try await CloudDownload.ensureDownloaded(URL(filePath: "/tmp/x.nibnote"), timeout: .seconds(60), progress: nil,
                                                 read: { _ in answers.isEmpty ? .current : answers.removeFirst() },
                                                 request: { _ in requests += 1 }, sleep: { waits.append($0) })
        #expect(requests == 1)
        #expect(answers.isEmpty)
        // Two polls: 25 + 50 ms (before: 2 x 400 ms).
        #expect(waits == [.milliseconds(25), .milliseconds(50)])
    }

    @Test func pollDelaysGrowToTheOldInterval() {
        #expect(CloudDownload.pollDelay(0) == .milliseconds(25))
        #expect(CloudDownload.pollDelay(1) == .milliseconds(50))
        #expect(CloudDownload.pollDelay(3) == .milliseconds(200))
        #expect(CloudDownload.pollDelay(4) == .milliseconds(400))
        #expect(CloudDownload.pollDelay(40) == .milliseconds(400))
    }

    @Test func localFileIsNotUbiquitous() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        #expect(CloudDownload.state(of: lib.root.documents) == nil)
        try await CloudDownload.ensureDownloaded(lib.root.documents)
    }
}

@Suite struct CombinedListingTests {
    func e(_ rel: String, _ kind: LibraryEntry.Kind, _ state: DownloadState = .current, conflicts: Bool = false) -> LibraryEntry {
        let parts = rel.split(separator: "/").map(String.init)
        return LibraryEntry(id: URL(filePath: "/d/\(rel)"), kind: kind, displayName: parts.last!, relativePath: rel,
                            parentPath: parts.dropLast().joined(separator: "/"), downloadState: state,
                            hasConflicts: conflicts, modified: nil)
    }

    @Test func metadataWinsAndNothingIsDropped() {
        let metadata = [e("A", .folder), e("A/Bio.nibnote", .notebook, .notDownloaded, conflicts: true),
                        e("Cloud only.nibnote", .notebook, .notDownloaded)]
        let scanned = [e("A", .folder), e("A/Bio.nibnote", .notebook), e("Empty", .folder), e("New.nibnote", .notebook)]
        let out = LibraryListing.combine(metadata: metadata, scanned: scanned)
        #expect(out.map(\.relativePath) == ["A", "A/Bio.nibnote", "Cloud only.nibnote", "Empty", "New.nibnote"])
        #expect(out[1].downloadState == .notDownloaded)
        #expect(out[1].hasConflicts)
        #expect(out[4].downloadState == .current)
    }

    /// A notebook trashed and a folder moved by the app leave the listing at once, though the query still lists them.
    @Test func droppingDeparted() {
        let metadata = [e("Math.nibnote", .notebook), e("Work/Plan.nibnote", .notebook), e("Work 2/A.nibnote", .notebook),
                        e("Keep.nibnote", .notebook)]
        let none = LibraryListing.dropping(departed: [], from: metadata)
        #expect(none.entries.count == 4 && none.stillListed.isEmpty)
        let out = LibraryListing.dropping(departed: ["math.nibnote", "work", "gone.nibnote"], from: metadata)
        #expect(out.entries.map(\.relativePath) == ["Work 2/A.nibnote", "Keep.nibnote"])
        #expect(out.stillListed == ["math.nibnote", "work"])
    }
}

@Suite @MainActor struct LocatorSwitchTests {
    @Test func explicitSwitchToICloudAndTestFolder() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let container = lib.base.appending(path: "Container", directoryHint: .isDirectory)
        let support = lib.base.appending(path: "AppSupport", directoryHint: .isDirectory)
        var state = StoreState()
        state.storageMode = .local
        try state.save(to: support.appending(path: "Nib/state.json"))
        let env = StorageLocator.Environment(tokenData: { Data("token".utf8) }, containerURL: { _ in container })
        let locator = StorageLocator(containerID: "iCloud.test", documents: lib.root.documents, applicationSupport: support,
                                     environment: env, testFolder: "Nib Test")
        await locator.resolve()
        #expect(locator.root?.mode == .local)
        #expect(locator.notice == .offerICloudMigration)
        await locator.switchToICloud()
        #expect(locator.root?.mode == .iCloud)
        #expect(locator.root?.documents.lastPathComponent == "Nib Test")
        #expect(StoreState.load(from: support.appending(path: "Nib/state.json"))?.storageMode == .iCloud)
        locator.switchToLocal()
        #expect(locator.root?.mode == .local)
    }

    @Test func switchToICloudWithoutAccountKeepsLocal() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let support = lib.base.appending(path: "AppSupport", directoryHint: .isDirectory)
        let env = StorageLocator.Environment(tokenData: { nil }, containerURL: { _ in nil })
        let locator = StorageLocator(containerID: "iCloud.test", documents: lib.root.documents, applicationSupport: support,
                                     environment: env)
        await locator.resolve()
        await locator.switchToICloud()
        #expect(locator.root?.mode == .local)
        #expect(locator.availability == .signedOut)
    }
}

/// The conflict audit of every document kind's files. One test per rule; the rule table
/// is in `ConflictPlan.rule(for:)` and FORMAT.md section 5.
@Suite(.serialized) struct ConflictAuditTests {
    let lib: TempLibrary
    init() throws { lib = try TempLibrary() }

    func tag(_ d: Data) -> String { ConflictPlan.contentTag(d) }

    func loser(_ data: Data, _ name: String = UUID().uuidString) throws -> URL {
        let url = lib.base.appending(path: "versions/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func apply(_ item: String, _ data: Data, to pkg: URL, title: String = "Doc") async throws -> ConflictReport {
        let c = [ConflictCandidate(item: item, contentURL: try loser(data), savingComputer: "Mac")]
        let actions = ConflictPlan.plan(c, title: title, existingNames: NameRules.existingNames(in: pkg.deletingLastPathComponent()))
        return await ConflictApply.apply(actions, candidates: c, package: pkg, root: lib.root, io: PackageIO())
    }

    @Test func everyPathOfEveryKindHasARule() {
        let rules: [(String, ConflictPlan.Rule)] = [
            ("", .copyPackage),
            ("manifest.json", .mergeManifest),
            ("manifest.prev.json", .discard),
            ("lock.json", .keepBeside),
            ("ink/p1.nibink", .keepBeside),
            ("ink/p1.conflict-0000aaaa.nibink", .keepBeside),
            ("ink/p1.pkdrawing", .keepBeside),
            ("objects/p1.json", .keepBeside),
            ("assets/0123abcd.pdf", .discard),
            ("thumbs/p1.png", .discard),
            ("removed/p1.nibink", .keepBeside),
            ("boards/B1/board.json", .keepBeside),
            ("boards/B1/ink/0_-1.nibink", .keepBeside),
            ("boards/B1/objects/0_-1.json", .keepBeside),
            ("removed/boards/B1/ink/0_0.nibink", .keepBeside),
            ("text/document.json", .mergeTextDocument),
            ("text/document.prev.json", .discard),
            ("text/document.conflict-0000aaaa.json", .keepBeside),
            ("cards/set.json", .mergeStudySet),
            ("cards/set.prev.json", .discard),
            ("cards/ink/0123abcd.nibink", .discard),
            ("audio/recordings.json", .mergeAudioList),
            ("audio/recordings.prev.json", .discard),
            ("audio/R1.m4a", .discard),
            ("removed/audio/R1.m4a", .discard),
            ("future/unknown.bin", .keepBeside),
            ("README", .keepBeside),
        ]
        for (path, rule) in rules { #expect(ConflictPlan.rule(for: path) == rule, "\(path)") }
        #expect(ConflictPlan.conflictPath(for: "boards/B1/board.json", tag: "t") == "boards/B1/board.conflict-t.json")
        #expect(ConflictPlan.conflictPath(for: "README", tag: "t") == "README.conflict-t")
        #expect(ConflictPlan.conflictPath(for: "ink/p1.pkdrawing", tag: "t") == "ink/p1.conflict-t.pkdrawing")
    }

    @Test func whiteboardTileLoserShowsOnTheBoard() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Plan")
        let id = await wb.boardList[0].id
        _ = try await wb.loadBoard(id)
        let tile = BoardTile(x: 0, y: -1)
        try await wb.saveBoard(id, ink: [tile: boardInk("mine")], objects: [:])
        let url = await wb.url
        let report = try await apply("boards/\(id)/ink/0_-1.nibink", boardInk("theirs"), to: url)
        #expect(report.kept == [0])
        #expect(report.conflictFiles == ["boards/\(id)/ink/0_-1.conflict-\(tag(boardInk("theirs"))).nibink"])
        let content = try await WhiteboardPackage.open(url).loadBoard(id)
        #expect(Set(content.ink.map(\.data)) == [boardInk("mine"), boardInk("theirs")])
    }

    @Test func whiteboardObjectsLoserShowsOnTheBoard() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Plan")
        let id = await wb.boardList[0].id
        _ = try await wb.loadBoard(id)
        func note(_ s: String) -> PageItem {
            .text(TextObject(header: ObjectHeader(id: "T-\(s)", z: "a1", frame: Rect(x: 10, y: 10, w: 100, h: 40),
                                                  createdAt: Date(timeIntervalSince1970: 1_800_000_000)), text: s))
        }
        let tile = BoardTile(x: 0, y: 0)
        try await wb.saveBoard(id, ink: [:], objects: [tile: [note("mine")]])
        let url = await wb.url
        let theirs = try lib.read(url, "boards/\(id)/objects/0_0.json")
        // The loser: the same tile file as another device wrote it, with its own note.
        let loserData = String(decoding: theirs, as: UTF8.self).replacingOccurrences(of: "mine", with: "theirs")
        let report = try await apply("boards/\(id)/objects/0_0.json", Data(loserData.utf8), to: url)
        #expect(report.kept == [0])
        let content = try await WhiteboardPackage.open(url).loadBoard(id)
        #expect(Set(content.objects) == [note("mine"), note("theirs")])
    }

    @Test func boardMetadataLoserIsKeptBeside() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Plan")
        let id = await wb.boardList[0].id
        let url = await wb.url
        let renamed = Data("{\"id\":\"\(id)\",\"title\":\"Renamed\"}".utf8)
        let report = try await apply("boards/\(id)/board.json", renamed, to: url)
        #expect(report.kept == [0])
        #expect(try lib.read(url, "boards/\(id)/board.conflict-\(tag(renamed)).json") == renamed)
        // Not read as a board or a tile: the board list is unchanged.
        #expect(try await WhiteboardPackage.open(url).boardList.map(\.id) == [id])
    }

    @Test func textDocumentLoserIsMergedIntoTheDocument() async throws {
        defer { lib.cleanup() }
        let start = TextDocument(blocks: [TextBlock(id: "T", type: .title, text: "Essay"), TextBlock(id: "A", type: .paragraph, text: "one"),
                                          TextBlock(id: "B", type: .paragraph, text: "two")])
        let doc = try await TextDocumentPackage.create(in: lib.root.documents, title: "Essay", document: start)
        let url = await doc.url
        // Both devices saved from the same stamped version: this one edited A, the other edited B and A.
        try await doc.save(start)
        let stamped = await doc.document
        var mine = stamped
        mine.blocks[1].text = "one, mine"
        try await doc.save(mine)
        var other = Set<String>()
        var theirs = stamped
        theirs.blocks[1].text = "one, theirs"
        theirs.blocks[2].text = "two, theirs"
        theirs = TextStamps.stamp(theirs, previous: stamped, minted: &other)
        let report = try await apply(TextDocument.path, try NibJSON.encode(theirs), to: url, title: "Essay")
        #expect(report.kept == [0])
        #expect(report.copies.isEmpty)
        #expect(report.mergedFiles == [TextDocument.path])
        let merged = try await TextDocumentPackage.open(url).document
        // Both versions of A stay; which one keeps the id comes from the content (the same on every device).
        #expect(merged.blocks.map(\.text).first == "Essay" && merged.blocks.map(\.text).last == "two, theirs")
        #expect(Set(merged.blocks[1...2].map(\.text)) == ["one, mine", "one, theirs"])
        #expect(merged.blocks[1].id == "A" && merged.blocks[2].conflict?.of == "A")
        // The same loser again changes nothing.
        let again = try await apply(TextDocument.path, try NibJSON.encode(theirs), to: url, title: "Essay")
        #expect(again.kept == [0])
        #expect(try await TextDocumentPackage.open(url).document == merged)
    }

    @Test func twoDevicesMergingTheSameTextLoserWriteTheSameBytesAndThenStop() throws {
        var minted = Set<String>(), other = Set<String>()
        let start = TextStamps.stamp(TextDocument(blocks: [TextBlock(id: "T", type: .title, text: "Essay"),
                                                           TextBlock(id: "A", type: .paragraph, text: "one")]),
                                     previous: TextDocument(blocks: []), minted: &minted)
        var current = start, loser = start
        current.blocks[1].text = "one, current"
        current = TextStamps.stamp(current, previous: start, minted: &minted)
        current.writes = ["c.1"]
        loser.blocks[1].text = "one, loser"
        loser = TextStamps.stamp(loser, previous: start, minted: &other)
        loser.writes = ["l.1"]
        let m1 = ConflictMerge.textDocument(current: current, loser: loser, device: "iPad")
        let m2 = ConflictMerge.textDocument(current: current, loser: loser, device: "iPad")
        #expect(try NibJSON.encode(m1) == NibJSON.encode(m2))
        #expect(m1 != current)
        // The same loser again: nothing to write.
        #expect(ConflictMerge.textDocument(current: m1, loser: loser, device: "iPad") == m1)
        // Two merges that differ only in their write lists: nothing left to write.
        var m3 = m1
        m3.writes = ["x.1"] + m1.writes.dropFirst()
        #expect(ConflictMerge.textDocument(current: m1, loser: m3, device: "iPad") == m1)
    }

    @Test func studySetLoserIsMergedAndAnEditedCardKeptTwice() async throws {
        defer { lib.cleanup() }
        let early = Date(timeIntervalSince1970: 1_800_000_000), late = early.addingTimeInterval(86_400)
        let current = StudySet(cards: [
            StudyCard(id: "A", front: CardSide(text: "a")),
            StudyCard(id: "B", front: CardSide(text: "b"), review: CardReview(due: early, lastReviewed: early)),
            StudyCard(id: "D", front: CardSide(text: "only here")),
        ], startWith: .back)
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "Spanish", set: current)
        let url = await pkg.url
        let loserSet = StudySet(cards: [
            StudyCard(id: "A", front: CardSide(text: "a, edited there")),
            StudyCard(id: "B", front: CardSide(text: "b"), review: CardReview(interval: 1, repetitions: 1, due: late, lastReviewed: late)),
            StudyCard(id: "C", front: CardSide(text: "new there")),
        ])
        let report = try await apply(StudySet.path, try NibJSON.encode(loserSet), to: url)
        #expect(report.kept == [0])
        #expect(report.mergedFiles == [StudySet.path])
        let merged = try NibJSON.decode(StudySet.self, from: lib.read(url, StudySet.path))
        #expect(merged.cards.map(\.front.text) == ["a", "a, edited there", "b", "new there", "only here"])
        #expect(Set(merged.cards.map(\.id)).count == 5)
        #expect(merged.cards.first { $0.id == "B" }?.review?.lastReviewed == late)
        #expect(merged.startWith == .back)
        #expect(lib.exists(url, StudySet.previousPath))
    }

    @Test func audioListLoserIsMerged() async throws {
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Lecture.nibnote", title: "Lecture")
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let r1 = AudioRecording(id: "R1", title: "Here", createdAt: t, duration: 3, spans: [])
        try lib.foreignWrite(try NibJSON.encode(AudioIndex(recordings: [r1])), pkg, AudioIndex.fileName)
        var r1There = r1
        r1There.title = "There"
        let r2 = AudioRecording(id: "R2", title: "Made there", createdAt: t.addingTimeInterval(60), duration: 5, spans: [])
        let report = try await apply(AudioIndex.fileName, try NibJSON.encode(AudioIndex(recordings: [r1There, r2])), to: pkg)
        #expect(report.kept == [0])
        let merged = try NibJSON.decode(AudioIndex.self, from: lib.read(pkg, AudioIndex.fileName))
        #expect(merged.recordings.map(\.id) == ["R1", "R2"])
        #expect(merged.recordings[0].title == "Here")
        #expect(lib.exists(pkg, AudioIndex.previousFileName))
    }

    @Test func removedAndUnknownLosersAreKeptBeside() async throws {
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio")
        try lib.foreignWrite(ink("removed here"), pkg, "removed/p9.nibink")
        let report = try await apply("removed/p9.nibink", ink("removed there"), to: pkg)
        #expect(report.conflictFiles == ["removed/p9.conflict-\(tag(ink("removed there"))).nibink"])
        let newer = Data("newer nib".utf8)
        let unknown = try await apply("future/x.bin", newer, to: pkg)
        #expect(unknown.conflictFiles == ["future/x.conflict-\(tag(newer)).bin"])
        #expect(try lib.read(pkg, "future/x.conflict-\(tag(newer)).bin") == newer)
        // Neither comes back as a page.
        let opened = try await NotebookPackage.open(pkg, root: lib.root, attachPresenter: false)
        #expect(await opened.manifest.pages.count == 1)
    }

    @Test func writeOnceAndPreviousCopiesAreResolvedWithoutACopy() async throws {
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio")
        for item in ["thumbs/p1.png", "assets/ab.pdf", "audio/R1.m4a", "cards/ink/ab.nibink", "manifest.prev.json"] {
            let report = try await apply(item, Data("x".utf8), to: pkg)
            #expect(report.kept == [0], "\(item)")
            #expect(report.isEmpty, "\(item)")
        }
    }

    @Test func lockedLoserIsSealedOnce() async throws {
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Secret.nibnote", title: "Secret", inkPages: ["p1": ink("mine")])
        let setup = try DocumentLock.setUp(password: "test-password-3", hint: nil, useBiometrics: false,
                                           store: MemoryLockStore(), iterations: 1_000)
        let info = try await DocumentLock.lock(pkg, libraryKey: setup.libraryKey, master: setup.master)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        // The losing version is an envelope too (another device wrote it into the locked package).
        let key = try #require(PackageKeyRing.shared.key(for: info.lockID))
        let sealed = try PackageLock.seal(ink("theirs"), key: key, lockID: info.lockID)
        let report = try await apply("ink/p1.nibink", sealed, to: pkg)
        #expect(report.kept == [0])
        let path = "ink/p1.conflict-\(tag(ink("theirs"))).nibink"
        let onDisk = try lib.read(pkg, path)
        #expect(PackageLock.isSealed(onDisk))
        #expect(try PackageFiles.read(pkg.appending(path: path)) == ink("theirs"))

        // Without the key in memory nothing is written and the version stays unresolved.
        PackageKeyRing.shared.remove(info.lockID)
        let other = try PackageLock.seal(ink("third"), key: key, lockID: info.lockID)
        let refused = try await apply("ink/p1.nibink", other, to: pkg)
        #expect(refused.kept.isEmpty)
        #expect(refused.failed.keys.sorted() == [0])
        #expect(!lib.exists(pkg, "ink/p1.conflict-\(tag(ink("third"))).nibink"))
    }

    @Test func repeatedRunsAddNothingTwice() async throws {
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio", inkPages: ["p1": ink("mine")])
        let first = try await apply("ink/p1.nibink", ink("theirs"), to: pkg)
        let second = try await apply("ink/p1.nibink", ink("theirs"), to: pkg)
        #expect(first.conflictFiles.count == 1)
        #expect(second.kept == [0])
        #expect(second.conflictFiles.isEmpty)
        #expect(lib.inkFiles(pkg).count == 2)
        // A loser equal to the current file needs no copy.
        let same = try await apply("ink/p1.nibink", ink("mine"), to: pkg)
        #expect(same.kept == [0])
        #expect(same.isEmpty)
        #expect(lib.inkFiles(pkg).count == 2)

        // Text document: merged once, also when the same loser comes again; no second document.
        let doc = try await TextDocumentPackage.create(in: lib.root.documents, title: "Essay",
                                                       document: TextDocument(blocks: [TextBlock(id: "T", type: .title, text: "mine")]))
        let docURL = await doc.url
        let theirs = try NibJSON.encode(TextDocument(blocks: [TextBlock(id: "T", type: .title, text: "theirs")]))
        let a = try await apply(TextDocument.path, theirs, to: docURL, title: "Essay")
        let afterA = try lib.read(docURL, TextDocument.path)
        let b = try await apply(TextDocument.path, theirs, to: docURL, title: "Essay")
        #expect(a.copies.isEmpty && b.copies.isEmpty)
        #expect(b.kept == [0])
        #expect(try lib.read(docURL, TextDocument.path) == afterA)
        #expect(Set(try NibJSON.decode(TextDocument.self, from: afterA).blocks.map(\.text)) == ["mine", "theirs"])
        let names = try FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path).filter { $0.hasPrefix("Essay") }
        #expect(names.count == 1)

        // Study set: the loser's edited card is added once.
        let set = try await StudySetPackage.create(in: lib.root.documents, title: "Set",
                                                   set: StudySet(cards: [StudyCard(id: "A", front: CardSide(text: "a"))]))
        let setURL = await set.url
        let loserSet = try NibJSON.encode(StudySet(cards: [StudyCard(id: "A", front: CardSide(text: "a there"))]))
        _ = try await apply(StudySet.path, loserSet, to: setURL)
        _ = try await apply(StudySet.path, loserSet, to: setURL)
        let merged = try NibJSON.decode(StudySet.self, from: lib.read(setURL, StudySet.path))
        #expect(merged.cards.map(\.front.text) == ["a", "a there"])
    }

    @Test func unmergeableLoserIsKeptBeside() async throws {
        defer { lib.cleanup() }
        let set = try await StudySetPackage.create(in: lib.root.documents, title: "Set",
                                                   set: StudySet(cards: [StudyCard(id: "A", front: CardSide(text: "a"))]))
        let url = await set.url
        let garbage = Data("{not json".utf8)
        let report = try await apply(StudySet.path, garbage, to: url)
        #expect(report.kept == [0])
        #expect(report.conflictFiles == ["cards/set.conflict-\(tag(garbage)).json"])
        var newer = StudySet(cards: [StudyCard(id: "N", front: CardSide(text: "from a newer Nib"))])
        newer.minReaderFormatVersion = 99
        let newerData = try NibJSON.encode(newer)
        let report2 = try await apply(StudySet.path, newerData, to: url)
        #expect(report2.kept == [0])
        #expect(try lib.read(url, "cards/set.conflict-\(tag(newerData)).json") == newerData)
        #expect(try NibJSON.decode(StudySet.self, from: lib.read(url, StudySet.path)).cards.map(\.id) == ["A"])
    }

    @Test func sealedLoserInAnUnlockedPackageStaysUnresolved() async throws {
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio", inkPages: ["p1": ink("mine")])
        let key = SymmetricKey(size: .bits256)
        let sealed = try PackageLock.seal(ink("theirs"), key: key, lockID: "gone")
        let report = try await apply("ink/p1.nibink", sealed, to: pkg)
        #expect(report.kept.isEmpty)
        #expect(report.failed.keys.sorted() == [0])
        #expect(lib.inkFiles(pkg) == ["p1.nibink"])
    }

    @Test func audioMergeKeepsTheLosersRenameOfADefaultTitle() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let current = AudioIndex(recordings: [AudioRecording(id: "R1", title: "Recording 1", createdAt: t, duration: 1, spans: []),
                                              AudioRecording(id: "R2", title: "Lecture", createdAt: t, duration: 1, spans: [])])
        var loser = current
        loser.recordings[0].title = "Intro"
        loser.recordings[1].title = "Other name"
        let merged = ConflictMerge.audio(current: current, loser: loser)
        #expect(merged.recordings.map(\.title) == ["Intro", "Lecture"])
    }

    @Test func walkDoesNotFollowLinks() throws {
        defer { lib.cleanup() }
        let pkg = try makeNotebook(lib, "Bio.nibnote", title: "Bio")
        try FileManager.default.createSymbolicLink(at: pkg.appending(path: "ink/loop"), withDestinationURL: pkg)
        #expect(CloudVersions.candidates(in: pkg).isEmpty)
    }
}

@Suite struct UploadStateTests {
    @Test func mapping() {
        #expect(UploadState.from(isUploaded: true, isUploading: false, hasError: false) == .uploaded)
        #expect(UploadState.from(isUploaded: false, isUploading: true, hasError: false) == .uploading)
        #expect(UploadState.from(isUploaded: false, isUploading: false, hasError: false) == .waiting)
        #expect(UploadState.from(isUploaded: false, isUploading: true, hasError: true) == .error)
        #expect(UploadState.from(isUploaded: true, isUploading: false, hasError: true) == .error)
    }

    @Test func listingCarriesUploadState() {
        let docs = URL(filePath: "/c/Documents", directoryHint: .isDirectory)
        let items = [
            MetadataSnapshot(url: docs.appending(path: "A.nibnote"), downloadingStatus: nil, isUploaded: true),
            MetadataSnapshot(url: docs.appending(path: "B.nibnote"), downloadingStatus: nil, isUploaded: false, isUploading: true),
            MetadataSnapshot(url: docs.appending(path: "C.nibnote"), downloadingStatus: nil, isUploaded: false, hasUploadError: true),
        ]
        let entries = LibraryListing.entries(from: items, documents: docs)
        #expect(entries.map(\.uploadState) == [.uploaded, .uploading, .error])
        // A notebook only the walk found (not indexed yet) has no upload state until iCloud reports it.
        let scanned = LibraryEntry(id: docs.appending(path: "D.nibnote"), kind: .notebook, displayName: "D",
                                   relativePath: "D.nibnote", parentPath: "", downloadState: .current,
                                   hasConflicts: false, modified: nil)
        let combined = LibraryListing.combine(metadata: entries, scanned: [scanned])
        #expect(combined.map(\.uploadState) == [.uploaded, .uploading, .error, nil])
    }

    @Test func summary() {
        #expect(UploadSummary.of([.uploaded, .uploaded]) == .allUploaded)
        #expect(UploadSummary.of([]) == .allUploaded)
        #expect(UploadSummary.of([.uploaded, .uploading, .waiting, nil]) == .uploading(count: 2))
        #expect(UploadSummary.of([.uploading, .error]) == .failed(count: 1))
        #expect(UploadSummary.of([.uploaded, nil]) == .checking(count: 1))
        #expect(UploadSummary.allUploaded.text == "All notebooks are in iCloud")
        #expect(UploadSummary.uploading(count: 1).text == "Uploading 1 notebook")
        #expect(UploadSummary.uploading(count: 3).text == "Uploading 3 notebooks")
        #expect(UploadSummary.failed(count: 2).text == "2 notebooks could not be uploaded. iCloud will try again.")
    }
}
