import CryptoKit
import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Study set packages (FORMAT.md section 13): create, save, merge with another writer, lock,
/// trash and restore, duplicate.
@Suite(.serialized) struct StudySetStoreTests {
    let lib: TempLibrary
    init() throws { lib = try TempLibrary() }

    static let marker = "CARD-PLAINTEXT-7a2f"

    func files(_ pkg: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for rel in try DocumentLock.listing(pkg).files { out[rel] = try Data(contentsOf: pkg.appending(path: rel)) }
        return out
    }

    func hasMarker(_ d: Data) -> Bool { d.range(of: Data(Self.marker.utf8)) != nil }

    @Test func createOpenSaveAndFiles() async throws {
        defer { lib.cleanup() }
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "Spanish")
        let url = await pkg.url
        #expect(url.lastPathComponent == "Spanish.nibnote")
        #expect(DocumentKind.of(package: url) == .studySet)
        #expect(lib.exists(url, StudySet.path))
        let m = try lib.manifestOnDisk(url)
        #expect(m.kind == .studySet && m.pages.count == 1 && m.title == "Spanish")

        let inkPath = try await pkg.addInk(Data("wrd-ink".utf8))
        #expect(inkPath.hasPrefix("cards/ink/") && inkPath.hasSuffix(".nibink"))
        let img = try await pkg.addAsset(Data([0x89, 0x50]), ext: "PNG")
        #expect(img.hasPrefix("assets/") && img.hasSuffix(".png"))
        var set = await pkg.set
        set.cards = [StudyCard(id: "A", front: CardSide(text: "hola", ink: inkPath), back: CardSide(text: "hello", image: img))]
        #expect(try await pkg.save(set) != nil)
        #expect(try await pkg.save(set) == nil) // unchanged: no write
        #expect(lib.exists(url, StudySet.previousPath))

        let again = try await StudySetPackage.open(url)
        #expect(await again.set.cards == set.cards)
        #expect(try await again.readFile(inkPath) == Data("wrd-ink".utf8))
        try await again.setTitle("Spanish Verbs")
        #expect(try lib.manifestOnDisk(url).title == "Spanish Verbs")
        #expect(try lib.manifestOnDisk(url).kind == .studySet)
    }

    @Test func concurrentWriterIsMergedNotOverwritten() async throws {
        defer { lib.cleanup() }
        let start = StudySet(cards: [StudyCard(id: "A", front: CardSide(text: "a")), StudyCard(id: "B", front: CardSide(text: "b"))])
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "Merge", set: start)
        let url = await pkg.url
        // Another device adds a card and edits B.
        var theirs = try NibJSON.decode(StudySet.self, from: lib.read(url, StudySet.path))
        theirs.cards[1].front.text = "b (other device)"
        theirs.cards.append(StudyCard(id: "T", front: CardSide(text: "theirs")))
        try lib.foreignWrite(NibJSON.encode(theirs), url, StudySet.path)
        // We edit A and add O.
        var ours = await pkg.set
        ours.cards[0].front.text = "a (here)"
        ours.cards.append(StudyCard(id: "O", front: CardSide(text: "ours")))
        let written = try #require(try await pkg.save(ours))
        #expect(written.cards.map(\.id) == ["A", "B", "T", "O"] || written.cards.map(\.id) == ["A", "B", "O", "T"])
        #expect(written.card("A")?.front.text == "a (here)")
        #expect(written.card("B")?.front.text == "b (other device)")
        #expect(await pkg.mergeCount == 1)
        let disk = try NibJSON.decode(StudySet.self, from: lib.read(url, StudySet.path))
        #expect(disk == written)
        // The next save is a plain write against the merged base.
        var next = written
        next.cards.removeAll { $0.id == "T" }
        try await pkg.save(next)
        #expect(await pkg.mergeCount == 1)
        #expect(try NibJSON.decode(StudySet.self, from: lib.read(url, StudySet.path)).card("T") == nil)
    }

    @Test func damagedSetOpensReadOnlyFromPrevious() async throws {
        defer { lib.cleanup() }
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "Damaged",
                                                   set: StudySet(cards: [StudyCard(id: "A", front: CardSide(text: "one"))]))
        var set = await pkg.set
        set.cards.append(StudyCard(id: "B", front: CardSide(text: "two")))
        try await pkg.save(set)
        let url = await pkg.url
        try lib.foreignWrite(Data("{not json".utf8), url, StudySet.path)
        let opened = try await StudySetPackage.open(url)
        #expect(await opened.isReadOnly)
        #expect(await opened.set.cards.map(\.id) == ["A"])
        await #expect(throws: StoreError.self) { try await opened.save(set) }
        #expect(try lib.read(url, StudySet.path) == Data("{not json".utf8))
    }

    @Test func lockSealsCardsAndUnlockReadsThem() async throws {
        defer { lib.cleanup() }
        let r = try DocumentLock.setUp(password: "test-password-7", hint: nil, useBiometrics: false,
                                       store: MemoryLockStore(), iterations: 1_000)
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "Secret",
                                                   set: StudySet(cards: [StudyCard(id: "A", front: CardSide(text: "q \(Self.marker)"))]))
        let ink = try await pkg.addInk(Data("wrd \(Self.marker)".utf8))
        let url = await pkg.url
        #expect(try files(url).values.contains(where: hasMarker))

        let info = try await DocumentLock.lock(url, libraryKey: r.libraryKey, master: r.master)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        for (rel, data) in try files(url) {
            #expect(!hasMarker(data), "plaintext left in \(rel)")
            if rel != LockInfo.fileName && !data.isEmpty { #expect(PackageLock.isSealed(data), "\(rel) not sealed") }
        }
        #expect(DocumentKind.of(package: url) == .studySet)

        let opened = try await StudySetPackage.open(url)
        var set = await opened.set
        #expect(set.cards[0].front.text?.contains(Self.marker) == true)
        #expect(try await opened.readFile(ink) == Data("wrd \(Self.marker)".utf8))
        set.cards.append(StudyCard(id: "B", back: CardSide(text: "more \(Self.marker)")))
        try await opened.save(set)
        for (rel, data) in try files(url) { #expect(!hasMarker(data), "plaintext after save in \(rel)") }

        DocumentLock.relock(url)
        await #expect(throws: PackageLockError.locked) { _ = try await StudySetPackage.open(url) }
        // Locked and its manifest unreadable: the `cards` folder still names the kind.
        #expect(DocumentKind.of(package: url) == .studySet)
        _ = try DocumentLock.unlock(url, password: "test-password-7")
        #expect(await (try StudySetPackage.open(url)).set.cards.count == 2)

        try await DocumentLock.removeLock(url)
        #expect(try files(url).values.contains(where: hasMarker))
        #expect(await (try StudySetPackage.open(url)).set.cards.count == 2)
    }

    @Test func trashRestoreAndDuplicateKeepCards() async throws {
        defer { lib.cleanup() }
        let cards = [StudyCard(id: "A", front: CardSide(text: "uno"), back: CardSide(text: "one"))]
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "Numbers", set: StudySet(cards: cards))
        let ink = try await pkg.addInk(Data("wrd-2".utf8))
        let url = await pkg.url
        let trash = TrashStore(root: lib.root)
        let item = try await trash.trash(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let back = try await trash.restore(item)
        #expect(back.lastPathComponent == "Numbers.nibnote")
        let restored = try await StudySetPackage.open(back)
        #expect(await restored.set.cards == cards)
        #expect(try await restored.readFile(ink) == Data("wrd-2".utf8))
        #expect(DocumentKind.of(package: back) == .studySet)

        let copy = try await NotebookCopy.duplicate(back, to: lib.root.documents.appending(path: "Numbers 2.nibnote"),
                                                    title: "Numbers 2", root: lib.root)
        let dup = try await StudySetPackage.open(copy)
        #expect(await dup.set.cards == cards)
        #expect(await dup.manifest.kind == .studySet)
        #expect(await dup.manifest.id != (await restored.manifest.id))
    }

    @Test func appendFromNotesAddsCardsWithSource() async throws {
        defer { lib.cleanup() }
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "From Notes",
                                                   set: StudySet(cards: [StudyCard(id: "A", front: CardSide(text: "a"))]))
        let url = await pkg.url
        let ink = Data("wrd-lasso".utf8)
        let rel = "\(StudySet.inkFolder)/\(sha256Hex(ink)).nibink"
        let card = StudyCard(id: "L", front: CardSide(ink: rel),
                             source: CardSource(notebookID: "NB", pageID: PageID("P3"), title: "Biology", pageNumber: 3))
        try await StudySetPackage.append([card], files: [rel: ink], to: url)
        let opened = try await StudySetPackage.open(url)
        #expect(await opened.set.cards.map(\.id) == ["A", "L"])
        #expect(await opened.set.card("L")?.source?.pageID == PageID("P3"))
        #expect(try await opened.readFile(rel) == ink)
    }
}
