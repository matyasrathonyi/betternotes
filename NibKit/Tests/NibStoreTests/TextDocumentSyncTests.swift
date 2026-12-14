import Foundation
import NibFormat
import Synchronization
import Testing
@testable import NibStore

/// Two writers on one text document in a temporary folder, standing in for two devices on one iCloud Drive file
/// (FORMAT.md section 11 "Merging"). Each "device" is its own `TextDocumentPackage` with an editor document on top.
@Suite struct TextDocumentSyncTests {
    final class Counter: Sendable {
        private let count = Mutex(0)
        func add() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    /// One device: its package and the document its editor shows (edits applied, maybe unsaved).
    final class Device {
        let pkg: TextDocumentPackage
        var editor: TextDocument
        init(_ pkg: TextDocumentPackage, _ editor: TextDocument) { self.pkg = pkg; self.editor = editor }

        var wrote = 0

        /// The editor's save: the merge, when there was one, is what the editor shows next.
        func save() async throws {
            let outcome = try await pkg.saveMerging(editor)
            if outcome.wrote { wrote += 1 }
            if let merged = outcome.merged { editor = merged.document }
        }

        /// A settled presenter message: merge the file into the editor, and save when the file lacks something of
        /// ours (the editor marks itself edited then).
        func remote() async throws {
            guard let merged = try await pkg.takeRemote(ours: editor) else { return }
            editor = merged.result.document
            if merged.needsSave { try await save() }
        }

        /// A remote read while the user types (`TextDocumentViewController.showMerged`): the read takes the editor as it
        /// was, `typing` changes it meanwhile, and the typing is merged onto the read's merge against what the read
        /// took; copies that merge makes go to the package. Then the editor saves.
        func remote(typing: (inout TextDocument) -> Void) async throws {
            let captured = editor
            guard let merged = try await pkg.takeRemote(ours: captured) else { return }
            var now = captured
            typing(&now)
            let typed = TextMerge.merge(base: captured, ours: now, theirs: merged.result.document)
            editor = typed.document
            await pkg.adoptEditorCopies(typed.conflicts.compactMap { id in typed.document.blocks.first { $0.id == id } })
            try await save()
        }
    }

    private func pair(_ lib: TempLibrary, _ blocks: [TextBlock]) async throws -> (Device, Device) {
        let a = try await TextDocumentPackage.create(in: lib.root.documents, title: "Doc", document: TextDocument(blocks: blocks))
        let url = await a.url
        let b = try await TextDocumentPackage.open(url)
        return (Device(a, await a.document), Device(b, await b.document))
    }

    private func onDisk(_ d: Device) async throws -> TextDocument {
        let url = await d.pkg.url
        return try NibJSON.decode(TextDocument.self, from: Data(contentsOf: url.appending(path: TextDocument.path)))
    }

    private func start() -> [TextBlock] {
        [TextBlock(id: "T", type: .title, text: "Doc"), TextBlock(id: "A", type: .paragraph, text: "one"),
         TextBlock(id: "B", type: .paragraph, text: "two")]
    }

    /// Typing during a remote read lands in a block the other device changed: the editor's merge keeps both, the
    /// other device's version as a copy. That copy drops as one a package merge made does: when the other device
    /// edits its version further, the newer version replaces it. Before, the copy was saved
    /// with a new run and stayed next to the newer one, and the block claimed the other version as its past.
    @Test func aCopyTheEditorMadeDropsWhenItsVersionMovesOn() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        b.editor.blocks[1].text = "one, B"
        try await b.save()
        let theirs = try #require(await b.pkg.document.blocks[1].sync)
        try await a.remote { $0.blocks[1].text = "one, A" }
        #expect(a.editor.blocks.map(\.text) == ["Doc", "one, A", "one, B", "two"])
        let written = try await onDisk(a)
        #expect(written.blocks.map(\.text) == ["Doc", "one, A", "one, B", "two"])
        // The copy keeps the other device's stamp; the block does not claim it.
        let copy = try #require(written.blocks.first { $0.conflict?.of == "A" })
        #expect(TextMerge.valid(copy).map { $0.rev == theirs.rev && $0.seq == theirs.seq } == true)
        #expect(written.blocks.first { $0.id == "A" }.flatMap(TextMerge.valid).map { !$0.descends(from: theirs) } == true)
        // The other device edits its version further: its save merges, and the older version's copy goes.
        b.editor.blocks[1].text = "one, B2"
        try await b.save()
        #expect(b.editor.blocks.map(\.text) == ["Doc", "one, B2", "one, A", "two"])
        try await a.remote()
        #expect(a.editor.blocks.map(\.text) == ["Doc", "one, B2", "one, A", "two"])
        #expect(try await onDisk(a).blocks.map(\.text) == ["Doc", "one, B2", "one, A", "two"])
    }

    /// Holds a coordinated write on `url` on a thread of its own (never a cooperative pool thread) until `release()`.
    final class CoordinationHold: @unchecked Sendable {
        private let entered = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
        init(_ url: URL) {
            let entered = entered, gate = gate
            let thread = Thread {
                var error: NSError?
                NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { _ in
                    entered.signal()
                    gate.wait()
                }
            }
            thread.start()
        }
        /// Returns once the hold has the file (the wait runs on a GCD thread).
        func held() async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async { self.entered.wait(); c.resume() }
            }
        }
        func release() { gate.signal() }
    }

    /// Keep This Version while a save is waiting for the file: the kept block's absorbed lineage survives the save
    /// (before the fix the save put its own document back over it, and a stale copy could come back).
    @Test func keepThisVersionDuringASaveIsKept() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, _) = try await pair(lib, start())
        a.editor.blocks[1].text = "one, A"
        try await a.save()
        a.editor = await a.pkg.document
        let url = await a.pkg.url
        let hold = CoordinationHold(url)
        await hold.held()
        a.editor.blocks[2].text = "two, A"
        let pkg = a.pkg, editor = a.editor
        let save = Task { try await pkg.saveMerging(editor) }
        // The save holds the package's gate across its write, which waits for the file. Checked on the gate, not after
        // a fixed sleep (300 ms could fail on a loaded run).
        #expect(await eventuallyAsync { await pkg.gateState.busy })
        let done = Mutex(false)
        let absorbed = Task {
            await pkg.absorbConflict(into: "A", copies: [], stamps: [TextBlockSync(rev: "cafe0001", seq: 3)])
            done.withLock { $0 = true }
        }
        #expect(await eventuallyAsync { await pkg.gateState.waiting == 1 })
        // The absorb waits for the save (which waits for the file); unfixed, it ran inside the save's suspension.
        #expect(!done.withLock { $0 }, "absorb did not wait for the save in progress")
        hold.release()
        _ = try await save.value
        await absorbed.value
        let kept = try #require(await pkg.document.blocks.first { $0.id == "A" }?.sync)
        #expect(kept.descends(from: TextBlockSync(rev: "cafe0001", seq: 3)), "absorbed lineage lost: \(kept)")
        #expect(await pkg.document.blocks.map(\.text) == ["Doc", "one, A", "two, A"])
    }

    @Test func editsInDifferentBlocksReachBothDevices() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        a.editor.blocks[1].text = "one, A"
        try await a.save()
        b.editor.blocks[2].text = "two, B"
        try await b.remote()
        #expect(b.editor.blocks.map(\.text) == ["Doc", "one, A", "two, B"])
        try await b.save()
        try await a.remote()
        #expect(a.editor.blocks.map(\.text) == ["Doc", "one, A", "two, B"])
        #expect(try await onDisk(a).blocks.map(\.text) == ["Doc", "one, A", "two, B"])
    }

    @Test func aSaveThatFindsTheFileChangedMergesInsteadOfForking() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        a.editor.blocks[1].text = "one, A"
        try await a.save()
        // B never saw A's save (no presenter message yet) and saves its own edit.
        b.editor.blocks.append(TextBlock(id: "C", type: .paragraph, text: "three, B"))
        try await b.save()
        #expect(b.editor.blocks.map(\.text) == ["Doc", "one, A", "two", "three, B"])
        #expect(try await onDisk(b).blocks.map(\.text) == ["Doc", "one, A", "two", "three, B"])
        #expect(await b.pkg.conflictCopies.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path)
        #expect(names.count == 1)
    }

    /// Both devices type into one block at once, round after round. Every word survives; a copy is kept only for a
    /// version that holds words no other block has, so no two blocks ever hold the same text.
    @Test func typingInOneBlockOnBothDevicesNeverRepeatsABlock() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        for round in 1...6 {
            a.editor.blocks[1].text += " a\(round)"
            b.editor.blocks[1].text += " b\(round)"
            try await a.save()
            try await b.save()
            try await a.remote()
        }
        let copies = a.editor.blocks.filter { $0.conflict != nil }
        #expect(copies.count <= 6)
        let texts = a.editor.blocks.map(\.text)
        #expect(Set(texts).count == texts.count, "\(texts)")
        // Every word typed on either device is still in the document.
        let all = a.editor.plainText
        for round in 1...6 { #expect(all.contains("b\(round)") && all.contains("a\(round)"), "round \(round)") }
    }

    private struct RNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// Random typing, new blocks and moves on both devices with saves and presenter reads in random order. No device
    /// deletes, so every word ever typed must survive; after a final exchange both devices show the same document.
    @Test(arguments: 0..<40)
    func randomSessionsConvergeAndLoseNoWord(seed: Int) async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        var rng = RNG(state: UInt64(seed) &* 7919)
        var typed: [String] = []
        for step in 0..<30 {
            let d = Bool.random(using: &rng) ? a : b
            let name = d === a ? "a" : "b"
            switch Int.random(in: 0..<6, using: &rng) {
            case 0, 1:
                let i = Int.random(in: 1..<d.editor.blocks.count, using: &rng)
                let word = "\(name)w\(step)"
                d.editor.blocks[i].text += " \(word)"
                typed.append(word)
            case 2:
                let word = "\(name)n\(step)"
                d.editor.blocks.insert(TextBlock(type: .paragraph, text: word),
                                       at: Int.random(in: 1...d.editor.blocks.count, using: &rng))
                typed.append(word)
            case 3 where d.editor.blocks.count > 2:
                let block = d.editor.blocks.remove(at: Int.random(in: 1..<d.editor.blocks.count, using: &rng))
                d.editor.blocks.insert(block, at: Int.random(in: 1...d.editor.blocks.count, using: &rng))
            case 4:
                try await d.save()
            default:
                try await d.remote()
            }
        }
        try await a.save()
        try await b.remote()
        try await b.save()
        try await a.remote()
        try await a.save()
        try await b.remote()
        #expect(a.editor.blocks.map(\.text) == b.editor.blocks.map(\.text),
                "seed \(seed)\nA \(a.editor.blocks.map { "\($0.id.prefix(12)):\($0.text)" })\nB \(b.editor.blocks.map { "\($0.id.prefix(12)):\($0.text)" })")
        #expect(try await onDisk(a).blocks.map(\.text) == a.editor.blocks.map(\.text), "seed \(seed)")
        let all = a.editor.plainText
        for word in typed { #expect(all.contains(word), "seed \(seed) lost \(word)") }
    }

    /// The same race when this device only added a paragraph: the stale file lacks it, which must not read as deleted.
    @Test func aVersionMadeFromAnOlderFileKeepsOurNewParagraph() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        try await a.save()
        try await b.remote()
        a.editor.blocks.append(TextBlock(id: "N", type: .paragraph, text: "new on A"))
        try await a.save()
        b.editor.blocks[2].text = "two, B"
        var minted = Set<String>()
        var bDoc = TextStamps.stamp(b.editor, previous: await b.pkg.document, minted: &minted)
        bDoc.writes = ["b-write"] + (await b.pkg.document).writes
        let url = await a.pkg.url
        try lib.foreignWrite(try NibJSON.encode(bDoc), url, TextDocument.path)
        // The save path too: an edit here, then a save that finds the stale file.
        a.editor.blocks[1].text = "one, A"
        try await a.save()
        let all = try await onDisk(a).plainText
        #expect(all.contains("new on A") && all.contains("two, B") && all.contains("one, A"), "\(all)")
        #expect(a.editor.plainText.contains("new on A"))
    }

    /// Two open devices that agree stop writing: no rewrite ping-pong of write ids or stamps.
    @Test(arguments: 0..<10)
    func openDevicesStopWritingOnceTheyAgree(seed: Int) async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        var rng = RNG(state: UInt64(seed) &* 104729)
        for step in 0..<12 {
            let d = Bool.random(using: &rng) ? a : b
            let i = Int.random(in: 1..<d.editor.blocks.count, using: &rng)
            d.editor.blocks[i].text += " w\(step)"
            try await d.save()
            try await a.remote()
            try await b.remote()
        }
        // Keep This Version style: one side absorbs nothing new; just let them settle.
        for _ in 0..<3 {
            try await a.remote()
            try await b.remote()
        }
        a.wrote = 0
        b.wrote = 0
        for _ in 0..<4 {
            try await a.remote()
            try await b.remote()
            try await a.save()
            try await b.save()
        }
        #expect(a.wrote == 0 && b.wrote == 0, "seed \(seed): still writing a=\(a.wrote) b=\(b.wrote)")
        #expect(a.editor.blocks.map(\.text) == b.editor.blocks.map(\.text), "seed \(seed)")
        #expect((await a.pkg.document).writes.count <= 2, "one write run per session")
    }

    @Test func remoteReadOfAnUnchangedFileIsNothing() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, _) = try await pair(lib, start())
        a.editor.blocks[1].text = "unsaved"
        #expect(try await a.pkg.takeRemote(ours: a.editor) == nil)
        try await a.save()
        #expect(try await a.pkg.takeRemote(ours: a.editor) == nil)
    }

    @Test func aDamagedFileIsNotMergedAndNotWrittenOver() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, _) = try await pair(lib, start())
        let url = await a.pkg.url
        try lib.foreignWrite(Data("{".utf8), url, TextDocument.path)
        #expect(try await a.pkg.takeRemote(ours: a.editor) == nil)
        a.editor.blocks[1].text = "mine"
        try await a.save()
        a.editor.blocks[1].text = "mine, later"
        try await a.save()
        // Never written over, also by the second save; one conflict file holding the latest.
        #expect(try lib.read(url, TextDocument.path) == Data("{".utf8))
        let copies = await a.pkg.conflictCopies
        #expect(copies.count == 1)
        let kept = try NibJSON.decode(TextDocument.self, from: lib.read(url, copies[0]))
        #expect(kept.blocks[1].text == "mine, later")
    }

    /// iCloud puts in place a version another device made from an older file (this device's save lost the race): the
    /// presenter read must not take this device's last edits for deletions.
    @Test func aVersionMadeFromAnOlderFileDoesNotUndoOurSave() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        // Both have saved once (stamped) and agree.
        try await a.save()
        try await b.remote()
        a.editor.blocks[1].text = "one, A"
        a.editor.blocks.append(TextBlock(id: "N", type: .paragraph, text: "new on A"))
        try await a.save()
        // B edits from the version before A's save and its file replaces A's (written without merging).
        b.editor.blocks[2].text = "two, B"
        var minted = Set<String>()
        let bDoc = TextStamps.stamp(b.editor, previous: await b.pkg.document, minted: &minted)
        let url = await a.pkg.url
        try lib.foreignWrite(try NibJSON.encode(bDoc), url, TextDocument.path)
        try await a.remote()
        let all = a.editor.plainText
        #expect(all.contains("one, A") && all.contains("new on A") && all.contains("two, B"), "\(a.editor.blocks.map(\.text))")
    }

    /// The presenter reports another writer's coordinated write once, after the settle delay.
    @Test func aForeignWriteReachesTheRemoteStream() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (a, b) = try await pair(lib, start())
        // Messages from create() can arrive late (Mac host): let them settle before watching.
        try await Task.sleep(for: .milliseconds(600))
        let pkg = a.pkg
        await pkg.watchRemoteChanges()
        let seen = Counter()
        let task = Task { for await _ in pkg.remoteChanges { seen.add() } }
        b.editor.blocks[2].text = "two, B"
        try await b.save()
        #expect(await eventually { seen.value >= 1 })
        try await a.remote()
        #expect(a.editor.blocks[2].text == "two, B")
        task.cancel()
        await a.pkg.stopWatching()
    }
}
