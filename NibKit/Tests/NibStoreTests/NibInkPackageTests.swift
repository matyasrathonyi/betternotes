import Foundation
import NibFormat
import NibInkFile
import Testing
@testable import NibStore

/// Nib's own ink file in the package (FORMAT.md sections 1 and 6): page ink is
/// `ink/<pageID>.nibink`; a notebook written before it keeps its `.pkdrawing` files untouched and its pages open blank
/// and writable (no converter). Each test fails on the PencilKit naming (`.pkdrawing` pages).
@Suite struct NibInkPackageTests {
    /// A notebook as a version 2 writer left it: page ink in `ink/<id>.pkdrawing`, `inked: true`, PencilKit content
    /// version 4 and a checksum of the old file. Returns the package, the page ids and the old files' bytes.
    private func legacyNotebook(_ lib: TempLibrary, pages: Int = 2) async throws -> (url: URL, ids: [PageID], old: [PageID: Data]) {
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Old", root: lib.root, attachPresenter: false)
        var ids = await pkg.manifest.pages.map(\.id)
        while ids.count < pages { ids.append(try await pkg.addPage()) }
        try await pkg.close()
        let url = await pkg.url
        var old: [PageID: Data] = [:]
        let data = try lib.read(url, NibFormat.manifestFileName)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var list = try #require(json["pages"] as? [[String: Any]])
        for i in list.indices {
            let id = try #require(list[i]["id"] as? String)
            let bytes = Data("wrd\u{F0}old PencilKit page \(id)".utf8)
            try lib.foreignWrite(bytes, url, "ink/\(id).pkdrawing")
            old[PageID(id)] = bytes
            list[i]["ink"] = "ink/\(id).pkdrawing"
            list[i]["inked"] = true
            list[i]["inkContentVersion"] = 4
            list[i]["inkSHA256"] = sha256Hex(bytes)
        }
        json["pages"] = list
        json["formatVersion"] = 2
        json["minReaderFormatVersion"] = 0
        try lib.foreignWrite(JSONSerialization.data(withJSONObject: json), url, NibFormat.manifestFileName)
        return (url, ids, old)
    }

    @Test func pageInkIsANibInkFileNamedAfterThePage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, attachPresenter: false)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        #expect(await pkg.manifest.pages[0].ink == "ink/\(page).nibink")
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("one"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        #expect(lib.inkFiles(url) == ["\(page).nibink"])
        let m = try lib.manifestOnDisk(url)
        #expect(m.pages[0].inked && m.pages[0].inkContentVersion == 1)
        // Written as format version 3: an older build opens it read-only instead of writing PencilKit data into it.
        let raw = try #require(try JSONSerialization.jsonObject(with: lib.read(url, NibFormat.manifestFileName)) as? [String: Any])
        #expect(raw["formatVersion"] as? Int == 3 && raw["minReaderFormatVersion"] as? Int == 3)
        #expect(m.access(readerVersion: 2).isReadOnly)
    }

    /// The atomic write leaves no temporary file in `ink/` or anywhere in the package, and a rewrite replaces the file
    /// whole.
    @Test func savesLeaveNoTemporaryFiles() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, attachPresenter: false)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        for g in 1...5 {
            try await pkg.stage(page: page, data: ink("generation \(g)"), contentVersion: 1, editGeneration: UInt64(g))
            _ = try await pkg.flush()
        }
        try await pkg.close()
        #expect(lib.inkFiles(url) == ["\(page).nibink"])
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("generation 5"))
        let all = FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String] ?? []
        #expect(all.allSatisfy { !$0.contains(".tmp") && !$0.hasPrefix(".dat") && !$0.contains("/.dat") }, "\(all)")
    }

    @Test func conflictCopyIsANibInkPageNextToItsOriginal() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, attachPresenter: false)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("mine 1"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.flush()
        try lib.foreignWrite(ink("theirs"), url, "ink/\(page).nibink")
        try await pkg.stage(page: page, data: ink("mine 2"), contentVersion: 1, editGeneration: 2)
        let report = try await pkg.flush()
        let copy = try #require(report.conflicts.first)
        #expect(copy.path.hasPrefix("ink/\(page).conflict-") && copy.path.hasSuffix(".nibink"))
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("theirs"))
        #expect(try lib.read(url, copy.path) == ink("mine 2"))
        try await pkg.close()
        let m = try lib.manifestOnDisk(url)
        #expect(m.pages.map(\.ink) == ["ink/\(page).nibink", copy.path])
    }

    @Test func unlistedNibInkComesBackAsAPageAndPencilKitFilesDoNot() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, attachPresenter: false)
        let url = await pkg.url
        let first = await pkg.manifest.pages[0].id
        try await pkg.close()
        try lib.foreignWrite(ink("orphan"), url, "ink/ORPHAN.nibink")
        try lib.foreignWrite(ink("their copy"), url, "ink/\(first).conflict-0badf00d.nibink")
        let stray = Data("wrd-a PencilKit file nobody lists".utf8)
        try lib.foreignWrite(stray, url, "ink/STRAY.pkdrawing")
        try lib.foreignWrite(stray, url, "ink/\(first).conflict-12345678.pkdrawing")

        let opened = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false)
        let pages = await opened.manifest.pages
        #expect(pages.map(\.ink) == ["ink/\(first).nibink", "ink/\(first).conflict-0badf00d.nibink", "ink/ORPHAN.nibink"])
        #expect(pages[1].origin == .conflict && pages[2].origin == .recovered)
        #expect(try await opened.loadPage(PageID("ORPHAN")) == .ink(ink("orphan")))
        try await opened.flush()
        try await opened.close()
        #expect(try lib.read(url, "ink/STRAY.pkdrawing") == stray)
        #expect(try lib.read(url, "ink/\(first).conflict-12345678.pkdrawing") == stray)
    }

    /// The old-notebook rule: a page whose manifest entry names a `.pkdrawing` is blank and writable, not
    /// "downloading" (`inked` without its file), not damaged (the old bytes are never read as `.nibink`), and not
    /// removed (the interrupted-removal rule); writing it creates `<id>.nibink`; the `.pkdrawing` stays byte for byte.
    @Test func oldPencilKitPagesOpenBlankAndWritableAndTheirFilesAreNeverTouched() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, ids, old) = try await legacyNotebook(lib)
        // A finished removal of another old page sits in removed/ too; it must not take a live page with it.
        try lib.foreignWrite(Data("wrd-removed".utf8), url, "removed/\(ids[1]).pkdrawing")

        let pkg = try await NotebookPackage.open(url, root: lib.root, autosave: fastAutosave, attachPresenter: false)
        #expect(await pkg.readOnlyReason == nil)
        let pages = await pkg.manifest.pages
        #expect(pages.map(\.id) == ids)
        #expect(pages.allSatisfy { $0.ink == "ink/\($0.id).nibink" && !$0.inked && $0.inkContentVersion == nil })
        #expect(try await pkg.loadPage(ids[0]) == .blank)
        #expect(await pkg.pageState(ids[0]) == .blank)
        #expect(await pkg.damage(of: ids[0]) == nil)
        #expect(await pkg.checksumMismatches.isEmpty)
        try await pkg.stage(page: ids[0], data: ink("new writing"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.loadPage(ids[1])
        try await pkg.removePage(ids[1])
        try await pkg.close()

        #expect(try lib.read(url, "ink/\(ids[0]).nibink") == ink("new writing"))
        for (id, bytes) in old { #expect(try lib.read(url, "ink/\(id).pkdrawing") == bytes) }
        #expect(try lib.read(url, "removed/\(ids[1]).pkdrawing") == Data("wrd-removed".utf8))
        #expect(!lib.exists(url, "ink/\(ids[1]).nibink"))
        let quarantine = lib.root.quarantine
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: quarantine.path)) ?? []).isEmpty)
        let m = try lib.manifestOnDisk(url)
        #expect(m.pages.map(\.id) == [ids[0]])
        #expect(m.pages[0].ink == "ink/\(ids[0]).nibink" && m.pages[0].inked)

        // Reopened: the new page reads back; the old file is still ignored.
        let again = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false)
        #expect(try await again.loadPage(ids[0]) == .ink(ink("new writing")))
        #expect(await again.manifest.pages.count == 1)
        try await again.close()
    }

    /// Another device wrote the page's `.nibink` and this one still has the old manifest: the file is found and read,
    /// and its placeholder means "downloading" (read-only), never a blank page that could be written over it.
    @Test func aNibInkOtherDevicesWroteIsReadEvenUnderAnOldManifestEntry() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, ids, _) = try await legacyNotebook(lib)
        try lib.foreignWrite(ink("from the iPad"), url, "ink/\(ids[0]).nibink")
        try lib.foreignWrite(Data("x".utf8), url, "ink/.\(ids[1]).nibink.icloud")
        let pkg = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false)
        #expect(try await pkg.loadPage(ids[0]) == .ink(ink("from the iPad")))
        await #expect(throws: StoreError.pageNotDownloaded(ids[1])) { try await pkg.loadPage(ids[1]) }
        #expect(await pkg.pageState(ids[1]) == .downloading)
        // The file read makes the entry inked: the next save says so, and removing the page moves its
        // file to removed/ instead of leaving it to come back as a recovered page.
        #expect(await pkg.manifest.page(ids[0])?.inked == true)
        _ = try await pkg.flush()
        #expect(try lib.manifestOnDisk(url).page(ids[0])?.inked == true)
        try await pkg.removePage(ids[0])
        _ = try await pkg.flush()
        #expect(!lib.exists(url, "ink/\(ids[0]).nibink") && lib.exists(url, "removed/\(ids[0]).nibink"))
        _ = try await pkg.close()
        let again = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false)
        #expect(await again.manifest.pages.map(\.id) == Array(ids.dropFirst()))
        await again.abandon()
    }

    /// A page file of a newer format, or with extension blocks the editor cannot keep, opens read-only (`newerInk`)
    /// and is never written (FORMAT.md section 15).
    @Test func newerFormatAndExtensionBlocksAreReadOnly() throws {
        var newer = ink("newer")
        newer[4] = NibInkFile.formatVersion + 1   // formatVersion (byte 4); minReaderVersion (byte 5) still 1
        newer = Self.resealed(newer)
        #expect(try NibInkFile.header(newer).formatVersion == NibInkFile.formatVersion + 1)
        #expect(PageInkFile.damage(of: newer, validator: nil) == .newerVersion(Int(NibInkFile.formatVersion) + 1))
        let throwing = InkValidator.decoding { _ in throw PageInkFile.NeedsNewerReader(formatVersion: 1) }
        #expect(PageInkFile.damage(of: ink("ext"), validator: throwing) == .newerVersion(1))
        #expect(PageInkFile.damage(of: ink("plain"), validator: nil) == nil)
    }

    /// `data` with its last four bytes replaced by the CRC32C (Castagnoli, little endian) of the bytes before them.
    static func resealed(_ data: Data) -> Data {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data.dropLast(4) {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0x82F6_3B78 : 0) }
        }
        crc ^= 0xFFFF_FFFF
        var d = Data(data.dropLast(4))
        for k in 0..<4 { d.append(UInt8(truncatingIfNeeded: crc >> (8 * UInt32(k)))) }
        return d
    }

    /// iCloud's losing versions: a `.nibink` loser becomes a conflict page; a loser of an old `.pkdrawing` is kept beside
    /// it under a `.pkdrawing` conflict name (never dropped, never a page).
    @Test func losingVersionsOfOldFilesAreKeptNotDropped() {
        let url = URL(filePath: "/tmp/loser")
        let c = [ConflictCandidate(item: "ink/P.nibink", contentURL: url),
                 ConflictCandidate(item: "ink/Q.pkdrawing", contentURL: url)]
        let actions = ConflictPlan.plan(c, title: "Bio", existingNames: [])
        #expect(actions == [.keepAsConflictFile(candidate: 0), .keepAsConflictFile(candidate: 1)])
        #expect(ConflictPlan.conflictPath(for: "ink/P.nibink", tag: "abcdef01") == "ink/P.conflict-abcdef01.nibink")
        #expect(ConflictPlan.conflictPath(for: "ink/Q.pkdrawing", tag: "abcdef01") == "ink/Q.conflict-abcdef01.pkdrawing")
    }

    /// Recovered/ copies are `.nibink` too (salvage when a save cannot reach the package).
    @Test func salvagedPagesAreNibInkFiles() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, attachPresenter: false)
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("unsaved"), contentVersion: 1, editGeneration: 1)
        let files = await pkg.salvage()
        #expect(files.map(\.lastPathComponent) == ["\(page).nibink"])
        #expect(try Data(contentsOf: files[0]) == ink("unsaved"))
        await pkg.abandon()
    }
}
