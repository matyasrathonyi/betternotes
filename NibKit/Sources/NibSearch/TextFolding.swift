import Foundation

/// Search normalisation: case, diacritic, width and compatibility insensitive ("TÖRÉKENY" matches
/// "torekeny", the "ﬁ" ligature of a PDF matches "fi"). Every folded scalar remembers the
/// character it came from, so a match maps back to a range of the original text.
enum Folding {
    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// The folded scalars of one character. ASCII takes a fast path.
    static func fold(_ ch: Character) -> [Unicode.Scalar] {
        if let ascii = ch.asciiValue {
            let lowered = (65...90).contains(ascii) ? ascii + 32 : ascii
            return [Unicode.Scalar(lowered)]
        }
        let folded = String(ch).decomposedStringWithCompatibilityMapping.folding(options: options, locale: nil)
        return Array(folded.unicodeScalars)
    }

    /// Letters and digits make words; everything else separates them.
    static func isWordCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber
    }

    /// Scripts written without spaces between words (Han, kana): every character starts a word,
    /// so a word prefix match there is a plain substring match.
    static func isUnspaced(_ ch: Character) -> Bool {
        guard let s = ch.unicodeScalars.first else { return false }
        if s.properties.isIdeographic { return true }
        return (0x3040...0x30FF).contains(s.value) || (0x31F0...0x31FF).contains(s.value)
    }
}

/// A text prepared for word prefix search.
struct FoldedText: Sendable {
    /// Folded scalars of the whole text.
    let scalars: [Unicode.Scalar]
    /// For each folded scalar, the UTF-16 range in the original text of the character it came from.
    let starts: [Int32]
    let ends: [Int32]
    /// Indices into `scalars` where a word begins.
    let wordStarts: [Int32]

    init(_ text: String) {
        var scalars: [Unicode.Scalar] = []
        var starts: [Int32] = []
        var ends: [Int32] = []
        var wordStarts: [Int32] = []
        scalars.reserveCapacity(text.utf16.count)
        starts.reserveCapacity(text.utf16.count)
        ends.reserveCapacity(text.utf16.count)
        var offset = 0
        var previousWasWord = false
        var previousUnspaced = false
        for ch in text {
            let length = ch.utf16.count
            let isWord = Folding.isWordCharacter(ch)
            let unspaced = isWord && Folding.isUnspaced(ch)
            let folded = Folding.fold(ch)
            if isWord, !folded.isEmpty, !previousWasWord || unspaced || previousUnspaced {
                wordStarts.append(Int32(scalars.count))
            }
            for s in folded {
                scalars.append(s)
                starts.append(Int32(offset))
                ends.append(Int32(offset + length))
            }
            offset += length
            previousWasWord = isWord
            previousUnspaced = unspaced
        }
        self.scalars = scalars
        self.starts = starts
        self.ends = ends
        self.wordStarts = wordStarts
    }

    /// UTF-16 ranges of the original text where `token` is the prefix of a word.
    func matches(_ token: [Unicode.Scalar]) -> [Range<Int>] {
        guard !token.isEmpty else { return [] }
        var out: [Range<Int>] = []
        let n = scalars.count
        for w in wordStarts {
            let start = Int(w)
            guard start + token.count <= n else { continue }
            var equal = true
            for (k, s) in token.enumerated() where scalars[start + k] != s {
                equal = false
                break
            }
            if equal {
                out.append(Int(starts[start])..<Int(ends[start + token.count - 1]))
            }
        }
        return out
    }
}

/// What the user typed, split into folded words. A text matches when every word of the query is
/// the start of some word in the text (any order), so "tore" finds "TÖRÉKENY" and
/// "research nib" finds "Nib Research Scratch".
public struct SearchQuery: Sendable, Hashable {
    public let text: String
    let tokens: [[Unicode.Scalar]]

    public init(_ text: String) {
        self.text = text
        var tokens: [[Unicode.Scalar]] = []
        var current: [Unicode.Scalar] = []
        for ch in text {
            if Folding.isWordCharacter(ch) {
                current.append(contentsOf: Folding.fold(ch))
            } else if !current.isEmpty {
                tokens.append(current)
                current = []
            }
        }
        if !current.isEmpty { tokens.append(current) }
        self.tokens = tokens
    }

    /// No searchable words (empty, or only punctuation and spaces).
    public var isEmpty: Bool { tokens.isEmpty }

    /// Folded length of all words together.
    public var length: Int { tokens.reduce(0) { $0 + $1.count } }

    /// Page contents are searched from 2 characters on; a single character only filters titles
    /// (it would match nearly every page of a PDF).
    public var searchesContent: Bool { length >= 2 }

    public static func == (a: SearchQuery, b: SearchQuery) -> Bool { a.tokens == b.tokens }
    public func hash(into hasher: inout Hasher) {
        for t in tokens { hasher.combine(t.map(\.value)) }
    }

    /// Matched UTF-16 ranges in `text`, sorted, or nil when some query word has no match.
    func ranges(in folded: FoldedText) -> [Range<Int>]? {
        guard !tokens.isEmpty else { return nil }
        var all: [Range<Int>] = []
        for token in tokens {
            let found = folded.matches(token)
            if found.isEmpty { return nil }
            all.append(contentsOf: found)
        }
        return Self.merged(all)
    }

    /// Whether `string` matches, with its highlighted ranges. Used for titles in the library.
    public func match(_ string: String) -> Snippet? {
        guard let ranges = ranges(in: FoldedText(string)) else { return nil }
        return Snippet(text: string, highlights: ranges)
    }

    static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, r.lowerBound <= last.upperBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }
}

/// A short piece of text with the matched parts marked. Ranges are UTF-16 offsets into `text`
/// (the same units as `NSRange`).
public struct Snippet: Sendable, Hashable {
    public var text: String
    public var highlights: [Range<Int>]

    public init(text: String, highlights: [Range<Int>]) {
        self.text = text
        self.highlights = highlights
    }

    public struct Part: Sendable, Hashable {
        public var text: String
        public var highlighted: Bool
    }

    /// The text cut into plain and highlighted parts, in order.
    public var parts: [Part] {
        let utf16 = Array(text.utf16)
        var out: [Part] = []
        var cursor = 0
        func piece(_ r: Range<Int>) -> String {
            String(decoding: utf16[max(0, r.lowerBound)..<min(utf16.count, r.upperBound)], as: UTF16.self)
        }
        for h in highlights where h.lowerBound >= cursor && h.upperBound <= utf16.count {
            if h.lowerBound > cursor { out.append(Part(text: piece(cursor..<h.lowerBound), highlighted: false)) }
            out.append(Part(text: piece(h), highlighted: true))
            cursor = h.upperBound
        }
        if cursor < utf16.count { out.append(Part(text: piece(cursor..<utf16.count), highlighted: false)) }
        return out
    }

    /// The text around the first match: up to `before` characters ahead of it and `length` in total,
    /// whitespace runs (line breaks too) collapsed to one space, "…" where text was cut.
    static func around(_ ranges: [Range<Int>], in text: String, before: Int = 40, length: Int = 140) -> Snippet {
        guard let first = ranges.first else { return Snippet(text: String(text.prefix(length)), highlights: []) }
        let chars = Array(text)
        // UTF-16 offset of each character start.
        var offsets: [Int] = []
        offsets.reserveCapacity(chars.count + 1)
        var o = 0
        for ch in chars {
            offsets.append(o)
            o += ch.utf16.count
        }
        offsets.append(o)
        let firstChar = Self.characterIndex(of: first.lowerBound, in: offsets)
        var lo = max(0, firstChar - before)
        // Start at a word boundary when one is close.
        if lo > 0 {
            var k = lo
            while k < firstChar, k - lo < 15, !chars[k - 1].isWhitespace { k += 1 }
            if k < firstChar, chars[k - 1].isWhitespace { lo = k }
        }
        while lo < firstChar, chars[lo].isWhitespace { lo += 1 }
        var hi = min(chars.count, lo + length)
        if hi < chars.count {
            var k = hi
            while k > firstChar + 1, hi - k < 15, !chars[k].isWhitespace { k -= 1 }
            if chars[k].isWhitespace { hi = k }
        }
        while hi > lo, chars[hi - 1].isWhitespace { hi -= 1 }

        var out = ""
        var outOffset = 0
        var map: [Int: Int] = [:]   // original UTF-16 offset of a character start -> snippet offset
        if lo > 0 {
            out = "\u{2026}"
            outOffset = 1
        }
        var inSpace = false
        for i in lo..<hi {
            let ch = chars[i]
            map[offsets[i]] = outOffset
            if ch.isWhitespace {
                if !inSpace {
                    out.append(" ")
                    outOffset += 1
                }
                inSpace = true
            } else {
                out.append(ch)
                outOffset += ch.utf16.count
                inSpace = false
            }
        }
        map[offsets[hi]] = outOffset
        if hi < chars.count { out.append("\u{2026}") }
        let windowLo = offsets[lo], windowHi = offsets[hi]
        let highlights = ranges.compactMap { r -> Range<Int>? in
            guard r.lowerBound >= windowLo, r.upperBound <= windowHi,
                  let a = map[r.lowerBound], let b = map[r.upperBound], a < b else { return nil }
            return a..<b
        }
        return Snippet(text: out, highlights: highlights)
    }

    private static func characterIndex(of utf16Offset: Int, in offsets: [Int]) -> Int {
        var lo = 0, hi = offsets.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offsets[mid] <= utf16Offset { lo = mid } else { hi = mid - 1 }
        }
        return min(lo, max(0, offsets.count - 2))
    }
}
