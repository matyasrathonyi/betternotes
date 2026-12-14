import Foundation
import Testing
@testable import NibMarkdown

@Suite struct MarkdownFileTests {
    /// Opening and saving without edits gives the same bytes; an edit changes only its own bytes.
    @Test func byteExactRoundTripAndLocalEdits() throws {
        var rng = SplitMix(seed: 21)
        for s in MarkdownCorpus.hostile + [MarkdownCorpus.note(lines: 500, seed: 9)] {
            let original = Data(s.utf8)
            let f = try #require(MarkdownFileText(data: original))
            #expect(f.data == original)
            // A BOM in the corpus string is real bytes here.
            for _ in 0..<50 {
                var ns = f.text as NSString
                let len = ns.length
                var loc = len == 0 ? 0 : Int(rng.next() % UInt64(len + 1))
                // Text views never split a surrogate pair.
                if loc > 0, loc < len, UTF16.isTrailSurrogate(ns.character(at: loc)) { loc -= 1 }
                let ins = ["x", "é", "😀", "\n", "שלום"][Int(rng.next() % 5)]
                ns = ns.replacingCharacters(in: NSRange(location: loc, length: 0), with: ins) as NSString
                let edited = MarkdownFileText(text: ns as String, hasBOM: f.hasBOM).data
                let prefixBytes = (f.hasBOM ? 3 : 0) + (f.text as NSString).substring(to: loc).utf8.count
                #expect(edited.prefix(prefixBytes) == original.prefix(prefixBytes))
                #expect(edited.suffix(original.count - prefixBytes) == original.suffix(original.count - prefixBytes))
                #expect(edited.count == original.count + ins.utf8.count)
            }
        }
    }

    /// NFC and NFD spell the same text with different bytes: a change between them is a change.
    @Test func mergeComparesBytesNotUnicodeText() {
        let nfc = "caf\u{E9}\na\nb\nx\n", nfd = "cafe\u{301}\na\nb\nx\n"
        let r = MarkdownMerge.merge(base: nfc, ours: "caf\u{E9}\na\nb\ny\n", theirs: nfd)
        #expect(Array(r.text.utf8) == Array("cafe\u{301}\na\nb\ny\n".utf8))
        #expect(!r.conflicted)
        // Adjacent lines changed on each side: a conflict (as diff3 and git), never a silent drop.
        let adjacent = MarkdownMerge.merge(base: "caf\u{E9}\nx\n", ours: "caf\u{E9}\ny\n", theirs: "cafe\u{301}\nx\n")
        #expect(adjacent.conflicted)
        let top = MarkdownMerge.merge(base: nfc, ours: nfc, theirs: nfd)
        #expect(Array(top.text.utf8) == Array(nfd.utf8))
        #expect(MarkdownFileText(text: nfc) != MarkdownFileText(text: nfd))
    }

    /// A large rewrite falls back to a conflict without a large trace.
    @Test func mergeOfAWholeRewriteIsAConflict() {
        let base = (0..<3001).map { "line \($0)\n" }.joined()
        let theirs = (0..<3000).map { "other \($0)\n" }.joined()
        let r = MarkdownMerge.merge(base: base, ours: base + "x\n", theirs: theirs)
        #expect(r.conflicted)
    }

    @Test func bomIsKeptAndInvalidUTF8Refused() throws {
        let withBOM = Data([0xEF, 0xBB, 0xBF] + Array("# A\n".utf8))
        let f = try #require(MarkdownFileText(data: withBOM))
        #expect(f.hasBOM && f.text == "# A\n" && f.data == withBOM)
        #expect(MarkdownFileText(data: Data([0x61, 0xFF, 0x62])) == nil)
        #expect(MarkdownFileText(data: Data([0xFF, 0xFE, 0x61, 0x00])) == nil) // UTF-16
        #expect(MarkdownFileText(data: Data([0x61, 0x00, 0x62, 0x00])) == nil) // UTF-16 without a BOM
    }

    @Test func lineEndings() {
        #expect(MarkdownFileText.dominantLineEnding(Array("a\r\nb\r\nc\n".utf16)) == .crlf)
        #expect(MarkdownFileText.dominantLineEnding(Array("a\nb".utf16)) == .lf)
        #expect(MarkdownFileText.dominantLineEnding(Array("abc".utf16)) == .lf)
    }

    // MARK: Merge

    @Test func mergeDisjointEdits() {
        let base = "# T\n\none\n\ntwo\n\nthree\n"
        let ours = "# T\n\nONE\n\ntwo\n\nthree\n"
        let theirs = "# T\n\none\n\ntwo\n\nthree\nfour\n"
        let r = MarkdownMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r == .init(text: "# T\n\nONE\n\ntwo\n\nthree\nfour\n", conflicted: false))
    }

    @Test func mergeSameLineIsAConflictKeepingOurs() {
        let r = MarkdownMerge.merge(base: "a\nb\nc\n", ours: "a\nB1\nc\n", theirs: "a\nB2\nc\n")
        #expect(r == .init(text: "a\nB1\nc\n", conflicted: true))
    }

    @Test func mergeKeepsLineEndingsAndMissingFinalNewline() {
        let base = "a\r\nb\r\nc"
        let r = MarkdownMerge.merge(base: base, ours: "a\r\nX\r\nc", theirs: "a\r\nb\r\nc\r\nd")
        #expect(r.text == "a\r\nX\r\nc\r\nd" || r.conflicted)
        let r2 = MarkdownMerge.merge(base: "a\nb\n", ours: "x\na\nb\n", theirs: "a\nb\ny\n")
        #expect(r2 == .init(text: "x\na\nb\ny\n", conflicted: false))
    }

    /// Random edits on both sides: the merge is deterministic, never loses a line one side added when the other
    /// side did not touch that area, and equals a side when the other side is unchanged.
    @Test func mergeProperties() {
        var rng = SplitMix(seed: 33)
        let base = MarkdownCorpus.note(lines: 200, seed: 4)
        for _ in 0..<200 {
            func edit(_ s: String, _ tag: String) -> String {
                var ls = MarkdownMerge.lines(s).map { String(decoding: $0, as: UTF8.self) }
                for _ in 0..<Int(rng.next() % 4) + 1 {
                    let i = Int(rng.next() % UInt64(max(1, ls.count)))
                    switch rng.next() % 3 {
                    case 0: ls.insert("\(tag) \(rng.next() % 1000)\n", at: min(i, ls.count))
                    case 1: if !ls.isEmpty { ls.remove(at: i) }
                    default: if !ls.isEmpty { ls[i] = "\(tag) changed\n" }
                    }
                }
                return ls.joined()
            }
            let o = edit(base, "ours"), t = edit(base, "theirs")
            let r = MarkdownMerge.merge(base: base, ours: o, theirs: t)
            #expect(r == MarkdownMerge.merge(base: base, ours: o, theirs: t))
            #expect(MarkdownMerge.merge(base: base, ours: o, theirs: base).text == o)
            #expect(MarkdownMerge.merge(base: base, ours: base, theirs: t).text == t)
            if !r.conflicted {
                // Every line ours added is in the result.
                for l in MarkdownMerge.lines(o).map({ String(decoding: $0, as: UTF8.self) })
                where l.hasPrefix("ours ") && !l.hasSuffix("changed\n") {
                    #expect(r.text.contains(l))
                }
            }
        }
    }

    @Test func matchesAreValid() {
        var rng = SplitMix(seed: 2)
        for _ in 0..<100 {
            let a = (0..<Int(rng.next() % 60)).map { _ in ArraySlice(Array("\(rng.next() % 6)\n".utf8)) }
            let b = (0..<Int(rng.next() % 60)).map { _ in ArraySlice(Array("\(rng.next() % 6)\n".utf8)) }
            guard let m = MarkdownMerge.matches(a, b) else { Issue.record("no diff"); return }
            var last = -1
            for (i, j) in m.enumerated() where j >= 0 {
                #expect(a[i] == b[j])
                #expect(j > last)
                last = j
            }
            // LCS length equals the DP answer.
            var dp = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
            #expect(m.filter { $0 >= 0 }.count == dp[0][0])
        }
    }
}
