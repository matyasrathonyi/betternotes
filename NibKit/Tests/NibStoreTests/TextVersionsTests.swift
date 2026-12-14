import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Version history of text documents (FORMAT.md section 11, `text/versions/<id>.json`; TextVersions.swift).
@Suite struct TextVersionsTests {
    let lib: TempLibrary
    init() throws { lib = try TempLibrary() }

    private func doc(_ body: String) -> TextDocument {
        TextDocument(blocks: [TextBlock(type: .title, text: "Notes"), TextBlock(type: .paragraph, text: body)])
    }

    private func info(_ id: String, minutes: Double, named: Bool = false, size: Int = 1000) -> TextVersionInfo {
        TextVersionInfo(id: id, created: Date(timeIntervalSince1970: minutes * 60), name: named ? id : nil,
                        reason: named ? .named : .auto, size: size, digest: id, plainLength: 0)
    }

    @Test func firstSaveKeepsAVersionAndQuickEditsDoNot() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("one"))
        try await pkg.save(doc("two"))
        try await pkg.save(doc("three"))
        await pkg.versionsSettled()
        let versions = try await pkg.versions()
        #expect(versions.count == 1)
        #expect(try await pkg.version(versions[0].id).document.blocks[1].text == "one")
    }

    @Test func aLargeChangeKeepsAVersionAtOnce() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("short"))
        try await pkg.save(doc(String(repeating: "x", count: TextVersionPolicy.lengthChange + 10)))
        await pkg.versionsSettled()
        #expect(try await pkg.versions().count == 2)
    }

    @Test func openingADocumentWithTextKeepsItsFirstState() async throws {
        defer { lib.cleanup() }
        let created = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes", document: doc("original"))
        let url = await created.url
        // A document made before version history: no versions folder.
        let pkg = try await TextDocumentPackage.open(url)
        try await pkg.save(doc("edited"))
        await pkg.versionsSettled()
        let versions = try await pkg.versions()
        #expect(versions.count == 1)
        #expect(try await pkg.version(versions[0].id).document.blocks[1].text == "original")
    }

    @Test func namedVersionsAndRenameSurviveReopen() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("draft"))
        await pkg.versionsSettled()
        let named = try await pkg.keepVersion(name: "  Draft 1 ", reason: .named)
        #expect(named.name == "Draft 1")
        let reopened = try await TextDocumentPackage.open(await pkg.url)
        let versions = try await reopened.versions()
        #expect(versions.first?.id == named.id)
        #expect(versions.first?.name == "Draft 1")
        #expect(versions.map(\.created) == versions.map(\.created).sorted(by: >))
    }

    @Test func restoringKeepsTheCurrentAndLaterVersions() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("v1"))
        await pkg.versionsSettled()
        let v1 = try await pkg.versions()[0]
        try await pkg.save(doc("v2"))
        await pkg.versionsSettled()
        let v2 = try await pkg.keepVersion(name: "two", reason: .named)
        try await pkg.save(doc("v3 current"))
        await pkg.versionsSettled()
        // Restore v1: the current document is kept first, then v1's text becomes current.
        let old = try await pkg.version(v1.id).document
        try await pkg.keepVersion(reason: .beforeRestore)
        try await pkg.save(old)
        await pkg.versionsSettled()
        let ids = try await pkg.versions().map(\.id)
        #expect(ids.contains(v1.id) && ids.contains(v2.id))
        let kept = try await pkg.versions().first { $0.reason == .beforeRestore }
        #expect(try await pkg.version(kept!.id).document.blocks[1].text == "v3 current")
        #expect(await pkg.document.blocks[1].text == "v1")
    }

    @Test func capsRemoveOldestAutomaticFirstAndNeverTheNewest() {
        var list = (0 ..< TextVersionPolicy.maxCount).map { info("a\($0)", minutes: Double($0)) }
        list.append(info("named-old", minutes: -10, named: true))
        list.append(info("new", minutes: 1000))
        let excess = TextVersionPolicy.excess(list)
        #expect(excess == ["a0", "a1"])
        // Size: one huge newest version is never removed; named ones go only after the automatic ones.
        let big = [info("old-named", minutes: 0, named: true, size: 6_000_000), info("old-auto", minutes: 1, size: 6_000_000),
                   info("newest", minutes: 2, size: 11_000_000)]
        #expect(TextVersionPolicy.excess(big) == ["old-auto"])   // the named one alone is under the caps
        let namedOver = [info("n1", minutes: 0, named: true, size: 6_000_000), info("n2", minutes: 1, named: true, size: 6_000_000),
                         info("newest", minutes: 2, size: 100)]
        #expect(TextVersionPolicy.excess(namedOver) == ["n1"])
    }

    @Test func theFolderStaysUnderTheCountCap() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("start"))
        await pkg.versionsSettled()
        for i in 0 ..< TextVersionPolicy.maxCount + 5 { try await pkg.keepVersion(doc("v\(i)"), reason: .auto) }
        let url = await pkg.url
        let files = try FileManager.default.contentsOfDirectory(atPath: url.appending(path: TextVersion.folder).path)
        #expect(files.count == TextVersionPolicy.maxCount)
        #expect(try await TextDocumentPackage.open(url).versions().count == TextVersionPolicy.maxCount)
    }

    @Test func aDamagedVersionFileIsSkipped() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("one"))
        await pkg.versionsSettled()
        let url = await pkg.url
        try Data("not json".utf8).write(to: url.appending(path: TextVersion.path("BROKEN")))
        #expect(try await TextDocumentPackage.open(url).versions().count == 1)
    }

    @Test func aConflictCopyInTheFolderIsNotListed() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("one"))
        await pkg.versionsSettled()
        let v = try await pkg.versions()[0]
        let url = await pkg.url
        let src = url.appending(path: TextVersion.path(v.id))
        try FileManager.default.copyItem(at: src, to: url.appending(path: "\(TextVersion.folder)/\(v.id).conflict-abcd1234.json"))
        #expect(try await TextDocumentPackage.open(url).versions().map(\.id) == [v.id])
    }

    @Test func overlappingCapturesKeepEveryVersionInTheIndex() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("one"))
        await pkg.versionsSettled()
        async let a = pkg.keepVersion(doc("a"), name: "A", reason: .named)
        async let b = pkg.keepVersion(doc("b"), name: "B", reason: .named)
        _ = try await (a, b)
        #expect(Set(try await pkg.versions().compactMap(\.name)) == ["A", "B"])
    }

    @Test func versionsFromOtherDevicesCountTowardTheCap() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("start"))
        await pkg.versionsSettled()
        _ = try await pkg.versions()
        let url = await pkg.url
        // Another device's versions arrive while this one has the folder listed.
        for i in 0 ..< TextVersionPolicy.maxCount {
            let v = TextVersion(created: Date(timeIntervalSince1970: Double(i)), reason: .auto, document: doc("other \(i)"))
            try NibJSON.encode(v).write(to: url.appending(path: TextVersion.path(v.id)))
        }
        try await pkg.keepVersion(doc("mine"), reason: .auto)
        let files = try FileManager.default.contentsOfDirectory(atPath: url.appending(path: TextVersion.folder).path)
        #expect(files.count == TextVersionPolicy.maxCount)
    }

    @Test func aNewerFormatVersionIsNotRead() throws {
        let json = #"{"format":"nib.text.version","formatVersion":1,"id":"X","created":"2026-12-08T00:00:00Z","reason":"auto","document":{"format":"nib.text","blocks":[]}}"#
        #expect(throws: (any Error).self) { try NibJSON.decode(TextVersion.self, from: Data(json.utf8)) }
    }

    @Test func versionsAnotherDeviceRemovedDoNotCountTowardTheCap() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        try await pkg.save(doc("start"))
        await pkg.versionsSettled()
        for i in 0 ..< TextVersionPolicy.maxCount - 1 {
            try await pkg.keepVersion(doc("v \(i)"), name: "N\(i)", reason: .named)
        }
        #expect(try await pkg.versions().count == TextVersionPolicy.maxCount)
        // Another device removes ten of them; this one still has them listed.
        let url = await pkg.url
        for v in try await pkg.versions().suffix(10) { try FileManager.default.removeItem(at: url.appending(path: TextVersion.path(v.id))) }
        try await pkg.keepVersion(doc("one more"), reason: .auto)
        let files = try FileManager.default.contentsOfDirectory(atPath: url.appending(path: TextVersion.folder).path)
        #expect(files.count == TextVersionPolicy.maxCount - 9)   // nothing pruned: 90 + 1 is under the cap
        #expect(try await pkg.versions().count == TextVersionPolicy.maxCount - 9)
    }

    @Test func versionsKeepContentWithoutSyncStamps() {
        var d = doc("text")
        d.writes = ["run.1"]
        d.blocks[0].sync = TextBlockSync(rev: "r", seq: 1, past: [], hash: "h")
        let v = TextVersion(created: Date(), reason: .auto, document: d)
        #expect(v.document.writes.isEmpty && v.document.blocks.allSatisfy { $0.sync == nil })
        var plain = d
        plain.writes = []
        plain.blocks[0].sync = nil
        #expect(TextVersion.digest(d) == TextVersion.digest(plain))
        d.blocks[0].sync = TextBlockSync(rev: "s", seq: 2, past: ["r.1"], hash: "h2")
        #expect(TextVersion.digest(d) == TextVersion.digest(plain))   // a new stamp alone is no change
    }
}
