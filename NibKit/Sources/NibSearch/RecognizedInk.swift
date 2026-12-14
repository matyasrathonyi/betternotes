import CryptoKit
import Foundation
import NibFormat

/// Handwriting recognised on one page: lines of text with their boxes in page points, so a match can
/// be highlighted on the page. Produced in the app (PencilKit or Vision); stored and searched here.
public struct RecognizedInk: Codable, Sendable, Hashable {
    /// The engine that produced it, e.g. "pk9" (PencilKit `PKStrokeRecognizer`, recognition version 9)
    /// or "vision3" (Vision `RecognizeTextRequest`, revision 3).
    public var engine: String
    public var lines: [Line]

    public init(engine: String, lines: [Line]) {
        self.engine = engine
        self.lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// A page with no handwriting (or none recognised).
    public static func empty(engine: String) -> RecognizedInk { RecognizedInk(engine: engine, lines: []) }

    public struct Line: Codable, Sendable, Hashable {
        public var text: String
        /// The line's box in page points, or nil when the engine gives no geometry for it.
        public var box: Rect?
        /// Boxes of parts of the line (usually words), by UTF-16 range in `text`.
        public var words: [Word]

        public init(text: String, box: Rect? = nil, words: [Word] = []) {
            self.text = text
            self.box = box
            self.words = words
        }
    }

    public struct Word: Codable, Sendable, Hashable {
        public var start: Int
        public var length: Int
        public var box: Rect

        public init(start: Int, length: Int, box: Rect) {
            self.start = start
            self.length = length
            self.box = box
        }

        public var range: Range<Int> { start..<(start + length) }
    }

    /// The searchable text: the lines joined with line breaks (one `IndexEntry` per page).
    public var text: String { lines.map(\.text).joined(separator: "\n") }

    public var isEmpty: Bool { lines.isEmpty }

    /// This result plus the words of `other` that it does not already have (compared case and
    /// accent insensitively), as one extra line without geometry. Two engines read different things
    /// well (Vision: print, with word boxes; PencilKit: Pencil handwriting), so a page is found when
    /// either one read the word, and a word both read is counted once.
    public func adding(_ other: RecognizedInk) -> RecognizedInk {
        func folded(_ word: String) -> String? {
            SearchQuery(word).tokens.first.map { String(String.UnicodeScalarView($0)) }
        }
        var known = Set(SearchQuery(text).tokens.map { String(String.UnicodeScalarView($0)) })
        var extra: [String] = []
        for line in other.lines {
            for word in line.text.split(whereSeparator: { !Folding.isWordCharacter($0) }) {
                guard let key = folded(String(word)), !known.contains(key) else { continue }
                known.insert(key)
                extra.append(String(word))
            }
        }
        let engines = other.isEmpty ? engine : (isEmpty ? other.engine : "\(engine)+\(other.engine)")
        guard !extra.isEmpty else { return RecognizedInk(engine: engines, lines: lines) }
        return RecognizedInk(engine: engines, lines: lines + [Line(text: extra.joined(separator: " "))])
    }

    /// Boxes to highlight for a UTF-16 range of `text`: the boxes of the words it touches, else the
    /// boxes of the lines it touches. Empty when the engine gave no geometry.
    public func boxes(for range: Range<Int>) -> [Rect] {
        var out: [Rect] = []
        var lineStart = 0
        for line in lines {
            let length = line.text.utf16.count
            let lineRange = lineStart..<(lineStart + length)
            defer { lineStart += length + 1 }
            guard range.overlaps(lineRange) else { continue }
            let local = (max(range.lowerBound, lineRange.lowerBound) - lineStart)..<(min(range.upperBound, lineRange.upperBound) - lineStart)
            let words = line.words.filter { $0.range.overlaps(local) }.map(\.box)
            if !words.isEmpty {
                out.append(contentsOf: words)
            } else if let box = line.box {
                out.append(box)
            }
        }
        return out
    }
}

/// The cache key of a page's recognised handwriting: SHA-256 over the recogniser configuration and
/// the ink bytes (the page's `.nibink` file, `PageInk.encode`). Ink that has not changed is never recognised
/// again, even after the notebook was closed, moved, duplicated or opened on another page index.
public enum HandwritingCacheKey {
    public static func make(ink: Data, recognizer: String) -> String {
        var h = SHA256()
        h.update(data: Data("nib.handwriting 1\n\(recognizer)\n".utf8))
        h.update(data: ink)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A page's recognised handwriting looked up by the ink bytes as stored, so a cache hit needs
/// no decode and no re-encode. The key formula is `HandwritingCacheKey.make` over those bytes.
///
/// Earlier, every caller keyed on `PKDrawing(data: bytes).dataRepresentation()`. That re-encode is
/// usually NOT the stored bytes (host check, macOS PencilKit: a first round trip adds 22
/// bytes to 8,915 of 8,918 app-written ink files, and is stable after that), so the two keys differ for
/// most pages. A miss under the bytes key therefore also looks under the re-encoded key; that costs one
/// encode on a miss only (the strokes are decoded for recognition anyway), so pages recognised under
/// the old key are never sent to Vision again. An entry found there is written forward under the bytes key, and a
/// fresh result is stored under both, because in-notebook search keys on the loaded drawing's re-encode.
public enum HandwritingCacheLookup {
    public enum Outcome: Sendable {
        /// Found in the cache: nothing was decoded or recognised.
        case cached(RecognizedInk)
        /// Found under the re-encoded (older) key after decoding; now stored under the bytes key too.
        case cachedLegacy(RecognizedInk)
        /// Recognised now (and stored when `caches`).
        case recognized(RecognizedInk)
        /// Decoded, but `recognize` gave nothing (cancelled or switched off): nothing stored.
        case skipped
        /// The bytes do not decode, or the page has no ink worth reading: nothing looked up further.
        case noInk

        public var ink: RecognizedInk? {
            switch self {
            case .cached(let i), .cachedLegacy(let i), .recognized(let i): i
            case .skipped, .noInk: nil
            }
        }
    }

    /// The page's result for its stored ink `bytes`.
    /// - `decode`: the ink for recognition, nil when it does not decode or has nothing to read. Called only on a miss.
    /// - `encode`: the ink's re-encoding (the older key). Called only on a miss; return `bytes` when they are the encoding.
    /// - `recognize`: called only when neither key hits. Nil means do not store.
    /// - `caches`: false keeps results out of the store (locked notebooks); lookups still run.
    public static func resolve<Ink>(bytes: Data, recognizer: String, store: HandwritingStore?, caches: Bool,
                                    decode: (Data) -> Ink?, encode: (Ink) -> Data,
                                    recognize: (Ink) async -> RecognizedInk?) async -> Outcome {
        guard let store else {
            // No cache: nothing to look up or store (no key, no encode).
            guard let ink = decode(bytes) else { return .noInk }
            return await recognize(ink).map { .recognized($0) } ?? .skipped
        }
        let key = HandwritingCacheKey.make(ink: bytes, recognizer: recognizer)
        if let hit = await store.value(for: key) { return .cached(hit) }
        guard let ink = decode(bytes) else { return .noInk }
        let encoded = encode(ink)
        let legacyKey = encoded == bytes ? key : HandwritingCacheKey.make(ink: encoded, recognizer: recognizer)
        if legacyKey != key, let hit = await store.value(for: legacyKey) {
            if caches { await store.store(hit, for: key) }
            return .cachedLegacy(hit)
        }
        guard let result = await recognize(ink) else { return .skipped }
        if caches {
            await store.store(result, for: key)
            if legacyKey != key { await store.store(result, for: legacyKey) }
        }
        return .recognized(result)
    }
}

/// Recognised handwriting cached on disk, content addressed: `<directory>/<key prefix>/<key>.json`.
/// Lives in Application Support (never inside the synced package). Reads hit memory first.
public actor HandwritingStore {
    public let directory: URL
    private var memory: [String: RecognizedInk] = [:]
    private let memoryLimit: Int

    public init(directory: URL, memoryLimit: Int = 500) {
        self.directory = directory
        self.memoryLimit = max(1, memoryLimit)
    }

    func file(for key: String) -> URL {
        let safe = String(key.filter { $0.isLetter || $0.isNumber })
        return directory.appending(path: String(safe.prefix(2)), directoryHint: .isDirectory)
            .appending(path: safe + ".json")
    }

    /// The cached result for `key`, or nil.
    public func value(for key: String) -> RecognizedInk? {
        if let m = memory[key] { return m }
        guard let data = try? Data(contentsOf: file(for: key)),
              let ink = try? JSONDecoder().decode(RecognizedInk.self, from: data) else { return nil }
        remember(key, ink)
        return ink
    }

    /// Stores a result in memory and on disk (best effort: a failed write only costs a re-run).
    public func store(_ ink: RecognizedInk, for key: String) {
        remember(key, ink)
        let url = file(for: key)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(ink).write(to: url, options: .atomic)
        } catch {
            // Ignored on purpose, see above.
        }
    }

    private func remember(_ key: String, _ ink: RecognizedInk) {
        if memory.count >= memoryLimit { memory.removeAll(keepingCapacity: true) }
        memory[key] = ink
    }

    /// Deletes cached results not used since `date` (file modification date; reads do not touch it,
    /// so this is "not recognised since"). Returns how many files were removed.
    @discardableResult
    public func prune(olderThan date: Date) -> Int {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return 0 }
        var removed = 0
        for case let url as URL in walker where url.pathExtension == "json" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < date {
                if (try? fm.removeItem(at: url)) != nil { removed += 1 }
            }
        }
        memory.removeAll()
        return removed
    }
}
