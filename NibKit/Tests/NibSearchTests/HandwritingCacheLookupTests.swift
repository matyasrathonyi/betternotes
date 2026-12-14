import AppKit
import Darwin
import Foundation
import NibSearch
import NibInkFile
import NibStroke
import Testing

/// The handwriting cache keyed on the stored ink bytes (`HandwritingCacheLookup`).
/// Generated ink only (Nib's own `.nibink` pages).
@Suite struct HandwritingCacheLookupTests {
    let recognizer = "pk9[en]+vision3/merge2"

    // MARK: Check (d): does the re-encode give back the stored bytes?

    // MARK: Lookup behaviour

    @Test func hitOnStoredBytesNeedsNoDecodeNoEncodeNoRecognition() async throws {
        let dir = try SearchInk.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HandwritingStore(directory: dir)
        let bytes = SearchInk.drawing(strokes: 50, seed: 7).fileData()
        let stored = RecognizedInk(engine: "vision3", lines: [.init(text: "hello")])
        await store.store(stored, for: HandwritingCacheKey.make(ink: bytes, recognizer: recognizer))

        var counts = Counts()
        let outcome = await resolve(bytes, store: store, counts: &counts)
        guard case .cached(let ink) = outcome else { Issue.record("expected a cache hit, got \(outcome)"); return }
        #expect(ink == stored)
        #expect(counts == Counts())

        // A fresh store (disk only) hits the same way.
        var again = Counts()
        #expect(await resolve(bytes, store: HandwritingStore(directory: dir), counts: &again).ink == stored)
        #expect(again == Counts())
    }

    @Test func changedInkMissesAndIsRecognisedOnce() async throws {
        let dir = try SearchInk.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HandwritingStore(directory: dir)
        let before = SearchInk.drawing(strokes: 50, seed: 7)
        await store.store(RecognizedInk(engine: "vision3", lines: [.init(text: "old")]),
                          for: HandwritingCacheKey.make(ink: before.fileData(), recognizer: recognizer))
        let after = NibDrawing(strokes: before.strokes + SearchInk.drawing(strokes: 1, seed: 99).strokes, createdAt: Date(timeIntervalSince1970: 1_800_000_000)).fileData()
        #expect(after != before.fileData())

        var counts = Counts()
        let outcome = await resolve(after, store: store, counts: &counts, text: "new")
        guard case .recognized(let ink) = outcome else { Issue.record("expected recognition, got \(outcome)"); return }
        #expect(ink.text == "new")
        #expect(counts.recognize == 1 && counts.decode == 1)
        // Stored under the new bytes: the next lookup is a hit with no work.
        var next = Counts()
        #expect(await resolve(after, store: store, counts: &next).ink?.text == "new")
        #expect(next == Counts())
    }

    /// If a re-encode ever differs from the stored bytes, entries written under the pre-U4 key are still
    /// found (after one decode), written forward under the bytes key, and fresh results land under both.
    @Test func preU4KeyIsFoundAndWrittenForwardWhenReencodeDiffers() async throws {
        let dir = try SearchInk.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HandwritingStore(directory: dir)
        let stored = Data("stored bytes".utf8), reencoded = Data("re-encoded bytes".utf8)
        let old = RecognizedInk(engine: "vision3", lines: [.init(text: "kept")])
        await store.store(old, for: HandwritingCacheKey.make(ink: reencoded, recognizer: recognizer))

        var decodes = 0, encodes = 0, recognitions = 0
        func run(_ bytes: Data, _ encoded: Data) async -> HandwritingCacheLookup.Outcome {
            await HandwritingCacheLookup.resolve(bytes: bytes, recognizer: recognizer, store: store, caches: true,
                                                 decode: { decodes += 1; return $0 }, encode: { _ in encodes += 1; return encoded },
                                                 recognize: { _ in recognitions += 1; return RecognizedInk(engine: "vision3", lines: [.init(text: "fresh")]) })
        }
        guard case .cachedLegacy(let found) = await run(stored, reencoded) else { Issue.record("expected the pre-U4 entry"); return }
        #expect(found == old)
        #expect(decodes == 1 && encodes == 1 && recognitions == 0)
        guard case .cached(let forward) = await run(stored, reencoded) else { Issue.record("expected a hit under the bytes key"); return }
        #expect(forward == old)
        #expect(decodes == 1 && encodes == 1)

        // Fresh recognition with differing encodings: stored under both keys.
        let other = Data("other stored".utf8), otherEncoded = Data("other re-encoded".utf8)
        guard case .recognized = await run(other, otherEncoded) else { Issue.record("expected recognition"); return }
        let fresh = HandwritingStore(directory: dir)
        #expect(await fresh.value(for: HandwritingCacheKey.make(ink: other, recognizer: recognizer))?.text == "fresh")
        #expect(await fresh.value(for: HandwritingCacheKey.make(ink: otherEncoded, recognizer: recognizer))?.text == "fresh")
    }

    @Test func lockedNotebooksStoreNothingAndUndecodableInkIsNotRecognised() async throws {
        let dir = try SearchInk.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HandwritingStore(directory: dir)
        let bytes = SearchInk.drawing(strokes: 20, seed: 3).fileData()
        var counts = Counts()
        let outcome = await HandwritingCacheLookup.resolve(
            bytes: bytes, recognizer: recognizer, store: store, caches: false,
            decode: { try? NibDrawing(fileData: $0) }, encode: { $0.fileData() },
            recognize: { _ in counts.recognize += 1; return RecognizedInk(engine: "vision3", lines: [.init(text: "x")]) })
        #expect(outcome.ink?.text == "x" && counts.recognize == 1)
        #expect(await HandwritingStore(directory: dir).value(for: HandwritingCacheKey.make(ink: bytes, recognizer: recognizer)) == nil)

        // Sealed ink (ciphertext) does not decode: no recognition, nothing stored.
        var sealed = Counts()
        let none = await resolve(Data("not a drawing".utf8), store: store, counts: &sealed)
        guard case .noInk = none else { Issue.record("expected noInk, got \(none)"); return }
        #expect(sealed.recognize == 0)
    }

    /// U7 (a) with U4, modelled on the export's page loop: a notebook whose pages in-notebook search has
    /// already read (keys from the loaded drawing's re-encode, as `NotebookSearchController` writes them).
    /// With the cache directory passed: zero recognitions, zero decodes. Without it (library export before
    /// U7 (a): `HandwritingText(cache: nil)`): every inked page is recognised.
    @Test func warmCacheExportRecognisesNothing() async throws {
        let dir = try SearchInk.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pages = (0..<30).map { SearchInk.drawing(strokes: 40, seed: UInt64(1000 + $0)).fileData() }
        let warm = HandwritingStore(directory: dir)
        for bytes in pages {
            let loaded = try NibDrawing(fileData: bytes)
            await warm.store(RecognizedInk(engine: "vision3", lines: [.init(text: "page")]),
                             for: HandwritingCacheKey.make(ink: loaded.fileData(), recognizer: recognizer))
        }
        // First export: entries are found (under the pre-U4 key when the re-encode differs, after one
        // decode each) and written forward; nothing is recognised.
        let first = await SearchInk.exportRecognitions(pages: pages, store: HandwritingStore(directory: dir), recognizer: recognizer)
        #expect(first.recognitions == 0)
        #expect(first.decodes <= pages.count)
        // Every later export (and library index lookup): hits on the bytes, no decode at all.
        let result = await SearchInk.exportRecognitions(pages: pages, store: HandwritingStore(directory: dir), recognizer: recognizer)
        #expect(result.recognitions == 0)
        #expect(result.decodes == 0)
        let before = await SearchInk.exportRecognitions(pages: pages, store: nil, recognizer: recognizer)
        #expect(before.recognitions == pages.count)
    }

    // MARK: Helpers

    struct Counts: Equatable {
        var decode = 0, encode = 0, recognize = 0
    }

    private func resolve(_ bytes: Data, store: HandwritingStore, counts: inout Counts,
                         text: String = "recognised") async -> HandwritingCacheLookup.Outcome {
        var c = counts
        defer { counts = c }
        return await HandwritingCacheLookup.resolve(
            bytes: bytes, recognizer: recognizer, store: store, caches: true,
            decode: { c.decode += 1; return (try? NibDrawing(fileData: $0)).flatMap { $0.strokes.isEmpty ? nil : $0 } },
            encode: { c.encode += 1; return $0.fileData() },
            recognize: { _ in c.recognize += 1; return RecognizedInk(engine: "vision3", lines: [.init(text: text)]) })
    }
}

/// Opt-in benchmark (`NIB_SPEED_BENCH=1`): per-page cost of a handwriting cache hit, old key path (decode,
/// re-encode, hash) against new (hash of the stored bytes), and recognitions in a warm-cache export.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1"), .serialized)
struct HandwritingCacheLookupBench {
    let recognizer = "pk9[en]+vision3/merge2"

    @Test func cacheHitCostOldAgainstNew() async throws {
        let dir = try SearchInk.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HandwritingStore(directory: dir)
        for strokes in [50, 200, 800] {
            let bytes = SearchInk.drawing(strokes: strokes, seed: UInt64(strokes)).fileData()
            // Both keys present, as after a write-forward: each path measures a hit.
            await store.store(.empty(engine: "vision3"), for: HandwritingCacheKey.make(ink: bytes, recognizer: recognizer))
            await store.store(.empty(engine: "vision3"),
                              for: HandwritingCacheKey.make(ink: try NibDrawing(fileData: bytes).fileData(), recognizer: recognizer))
            let load = SearchInk.load1()
            var old: [Double] = [], new: [Double] = []
            let rounds = strokes >= 800 ? 15 : 31
            for _ in 0..<rounds {
                // Old path (pre-U4 library, export and search): decode, re-encode, hash, look up.
                var t = SearchInk.nowNs()
                let drawing = try NibDrawing(fileData: bytes)
                let k1 = HandwritingCacheKey.make(ink: drawing.fileData(), recognizer: recognizer)
                let hit1 = await store.value(for: k1)
                old.append(Double(SearchInk.nowNs() - t) / 1e6)
                // New path: hash the bytes as read, look up; decode only on a miss.
                t = SearchInk.nowNs()
                let outcome = await HandwritingCacheLookup.resolve(
                    bytes: bytes, recognizer: recognizer, store: store, caches: true,
                    decode: { try? NibDrawing(fileData: $0) }, encode: { $0.fileData() }, recognize: { _ in nil })
                new.append(Double(SearchInk.nowNs() - t) / 1e6)
                #expect(hit1 != nil && outcome.ink != nil)
            }
            let o = SearchInk.median(old), n = SearchInk.median(new)
            SearchInk.emit("u4.hit.old_ms", o, "ms", load: load, extra: ["strokes": strokes, "bytes": bytes.count, "rounds": rounds])
            SearchInk.emit("u4.hit.new_ms", n, "ms", load: load, extra: ["strokes": strokes, "bytes": bytes.count, "rounds": rounds])
            SearchInk.emit("u4.hit.ratio", o / max(n, 1e-9), "x", load: load, extra: ["strokes": strokes])
        }
    }

    @Test func warmCacheExportRecognitionsOldAgainstNew() async throws {
        let dir = try SearchInk.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pages = (0..<40).map { SearchInk.drawing(strokes: 60, seed: UInt64(5000 + $0)).fileData() }
        let warm = HandwritingStore(directory: dir)
        for bytes in pages {
            await warm.store(.empty(engine: "vision3"), for: HandwritingCacheKey.make(ink: try NibDrawing(fileData: bytes).fileData(), recognizer: recognizer))
        }
        let load = SearchInk.load1()
        let old = await SearchInk.exportRecognitions(pages: pages, store: nil, recognizer: recognizer)
        let new = await SearchInk.exportRecognitions(pages: pages, store: HandwritingStore(directory: dir), recognizer: recognizer)
        let again = await SearchInk.exportRecognitions(pages: pages, store: HandwritingStore(directory: dir), recognizer: recognizer)
        SearchInk.emit("u7a.export.recognitions.old", Double(old.recognitions), "count", load: load, extra: ["pages": pages.count, "decodes": old.decodes])
        SearchInk.emit("u7a.export.recognitions.new", Double(new.recognitions), "count", load: load, extra: ["pages": pages.count, "decodes": new.decodes, "pass": 1])
        SearchInk.emit("u7a.export.recognitions.new", Double(again.recognitions), "count", load: load, extra: ["pages": pages.count, "decodes": again.decodes, "pass": 2])
        #expect(new.recognitions == 0 && again.recognitions == 0 && again.decodes == 0)
    }
}

/// Generated PencilKit ink and small bench helpers for this target (NibInkTests has its own).
enum SearchInk {

    /// A page of `strokes` handwriting-like strokes of 24 points each, mixed tools, deterministic (Nib's own page
    /// model, stored as `.nibink`).
    static func drawing(strokes: Int, seed: UInt64) -> NibDrawing {
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        let tools: [EngineTool] = [.fountainPen, .pencil, .highlighter, .ballPen, .brushPen]
        let colors = [InkColor(r: 0, g: 0, b: 0), InkColor(r: 0, g: 0, b: 1), InkColor(r: 1, g: 1, b: 0),
                      InkColor(r: 1, g: 0, b: 0), InkColor(r: 0, g: 0, b: 0)]
        var out: [EngineStroke] = []
        for s in 0..<strokes {
            let x0 = 30 + next() * 520, y0 = 40 + next() * 700
            let pts = (0..<24).map { i -> StrokePoint in
                let f = Double(i)
                return StrokePoint(x: x0 + f * 1.6 + sin(f * 0.7) * 4, y: y0 + cos(f * 0.9) * 6, t: f / 240,
                                   r: 1 + next() / 2, force: 0.5 + next() * 0.5, altitude: .pi / 3, azimuth: next() * .pi)
            }
            out.append(EngineStroke(tool: tools[s % tools.count], color: colors[s % colors.count], width: 2, points: pts))
        }
        return NibDrawing(strokes: out, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// The export's handwriting loop over stored page bytes, counting decodes and recognitions.
    static func exportRecognitions(pages: [Data], store: HandwritingStore?, recognizer: String) async -> (recognitions: Int, decodes: Int) {
        var recognitions = 0, decodes = 0
        for bytes in pages {
            _ = await HandwritingCacheLookup.resolve(
                bytes: bytes, recognizer: recognizer, store: store, caches: true,
                decode: { decodes += 1; return (try? NibDrawing(fileData: $0)).flatMap { $0.strokes.isEmpty ? nil : $0 } },
                encode: { $0.fileData() },
                recognize: { _ in recognitions += 1; return .empty(engine: "vision3") })
        }
        return (recognitions, decodes)
    }

    static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "nib-hw-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Wall clock (an `await` can resume on another thread, so thread CPU time would mix threads).
    static func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    static func load1() -> Double {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? l[0] : -1
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? .nan : s[s.count / 2]
    }

    static func emit(_ name: String, _ value: Double, _ unit: String, load: Double, extra: [String: Any] = [:]) {
        var buf = [CChar](repeating: 0, count: 256)
        gethostname(&buf, buf.count)
        let host = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        var o: [String: Any] = ["name": name, "value": (value * 1000).rounded() / 1000, "unit": unit,
                                "host": host.split(separator: ".").first.map(String.init) ?? host,
                                "configuration": configuration, "load1": (load * 100).rounded() / 100]
        for (k, v) in extra { o[k] = v }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        print("NIBBENCH " + String(decoding: d, as: UTF8.self))
    }
}
