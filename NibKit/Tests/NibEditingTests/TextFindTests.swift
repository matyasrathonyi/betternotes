import Foundation
import Testing
import NibFormat
@testable import NibEditing

/// Find and replace in text documents (`TextFind`): the editor's find bar searches block text, table cells and column
/// lines through these, and Replace All goes through the same ranges.
@Suite struct TextFindTests {
    private let doc = TextDocument(blocks: [
        TextBlock(type: .title, text: "Cell notes"),
        TextBlock(type: .paragraph, text: "A cell is small. Cells divide; a cellar is not a cell.",
                  runs: [TextRun(start: 2, length: 4, bold: true)]),
        TextBlock(type: .bullet, text: "Cell wall", indent: 1),
        TextBlock(type: .quote, text: "Omnis cellula e cellula."),
        TextBlock(type: .code, text: "let cell = Cell()"),
        TextBlock(type: .table, rows: [["Organelle", "Cell part"], ["Nucleus", "in every cell"]]),
        TextBlock(type: .divider),
        TextBlock(type: .image, alt: "a cell"),
        TextBlock(type: .columns, columns: [[TextBlock(type: .paragraph, text: "Plant cell")],
                                            [TextBlock(type: .paragraph, text: "x"), TextBlock(type: .paragraph, text: "cell")]]),
    ])

    @Test func findsInEveryKindOfTextInReadingOrder() {
        let found = TextFind.matches(of: "cell", in: doc, options: TextFindOptions())
        let places = found.map(\.place)
        #expect(places.first == .text(block: 0))
        #expect(places.contains(.text(block: 2)))   // list item
        #expect(places.contains(.text(block: 3)))   // quote
        #expect(places.contains(.text(block: 4)))   // code
        #expect(places.contains(.cell(block: 5, row: 0, column: 1)))
        #expect(places.contains(.cell(block: 5, row: 1, column: 1)))
        #expect(places.contains(.column(block: 8, column: 0, item: 0)))
        #expect(places.contains(.column(block: 8, column: 1, item: 1)))
        #expect(!places.contains { $0.block == 7 }, "image alt text is not document text")
        #expect(found == found.sorted())
        // Paragraph: cell, Cells, cell(ar), cell.
        #expect(found.filter { $0.place == .text(block: 1) }.map(\.range) == [2..<6, 17..<21, 33..<37, 49..<53])
    }

    @Test func matchCase() {
        let opts = TextFindOptions(matchCase: true)
        let found = TextFind.matches(of: "Cell", in: doc, options: opts)
        #expect(found.filter { $0.place == .text(block: 1) }.map(\.range) == [17..<21])
        #expect(found.contains(TextFindMatch(place: .cell(block: 5, row: 0, column: 1), range: 0..<4)))
        #expect(!found.contains { $0.place == .cell(block: 5, row: 1, column: 1) })
    }

    @Test func wholeWordAndStartsWith() {
        let text = "A cell is small. Cells divide; a cellar is not a cell. subcell"
        #expect(TextFind.ranges(of: "cell", in: text, options: TextFindOptions(wordMatch: .wholeWord)) == [2..<6, 49..<53])
        #expect(TextFind.ranges(of: "cell", in: text, options: TextFindOptions(wordMatch: .startsWith)) == [2..<6, 17..<21, 33..<37, 49..<53])
        // A phrase across a space is still a whole-word match.
        #expect(TextFind.ranges(of: "a cell", in: text, options: TextFindOptions(wordMatch: .wholeWord)) == [0..<6, 47..<53])
        // After a rejected match the search goes on inside it.
        #expect(TextFind.ranges(of: "aa", in: "aaa aa", options: TextFindOptions(wordMatch: .wholeWord)) == [4..<6])
    }

    @Test func hungarianAccentsAndCase() {
        let text = "Árvíztűrő tükörfúrógép. ÁRVÍZTŰRŐ árvíz"
        // Case-insensitive matching folds accented capitals; accents are never ignored.
        #expect(TextFind.ranges(of: "árvíztűrő", in: text, options: TextFindOptions()) == [0..<9, 24..<33])
        #expect(TextFind.ranges(of: "arviz", in: text, options: TextFindOptions()).isEmpty)
        // "árvíz" is inside "Árvíztűrő": contains finds it, whole word only the last one.
        #expect(TextFind.ranges(of: "árvíz", in: text, options: TextFindOptions()).count == 3)
        #expect(TextFind.ranges(of: "árvíz", in: text, options: TextFindOptions(wordMatch: .wholeWord)) == [34..<39])
    }

    @Test func cjkAndEmojiOffsetsAreUTF16() {
        let text = "細胞は生命の単位です。👩‍🔬細胞"
        let found = TextFind.ranges(of: "細胞", in: text, options: TextFindOptions())
        #expect(found.count == 2)
        let ns = text as NSString
        for r in found { #expect(ns.substring(with: NSRange(location: r.lowerBound, length: r.count)) == "細胞") }
    }

    /// The find bar compares a caret with matches: the order must be total (one of <, ==, > for every pair).
    @Test func orderIsTotal() {
        let all = [TextFindMatch(place: .text(block: 5), range: 0..<0), TextFindMatch(place: .text(block: 5), range: 0..<1),
                   TextFindMatch(place: .cell(block: 5, row: 0, column: 0), range: 0..<0),
                   TextFindMatch(place: .column(block: 5, column: 0, item: 0), range: 0..<0),
                   TextFindMatch(place: .text(block: 4), range: 3..<4)]
        for a in all {
            for b in all {
                let relations = [a < b, a == b, b < a].filter { $0 }.count
                #expect(relations == 1, "\(a) vs \(b)")
            }
        }
        #expect(TextFindMatch(place: .text(block: 5), range: 0..<1) < TextFindMatch(place: .cell(block: 5, row: 0, column: 0), range: 0..<0))
    }

    @Test func emptyQueryFindsNothing() {
        #expect(TextFind.matches(of: "", in: doc, options: TextFindOptions()).isEmpty)
    }

    /// The runs move exactly as an attributed string moves its attributes when the same range is replaced (the
    /// editor replaces in its text storage; the document read back from it must agree with this).
    @Test func runsMoveLikeAnAttributedString() {
        let text = "abcdefghij"
        let runs = [TextRun(start: 0, length: 2, bold: true), TextRun(start: 3, length: 2, italic: true),
                    TextRun(start: 5, length: 3, underline: true), TextRun(start: 8, length: 2, strike: true)]
        for lower in 0..<text.count {
            for upper in (lower + 1)...text.count {
                for replacement in ["", "X", "XYZW", "🙂"] {
                    let model = TextFind.replacing(lower..<upper, in: text, runs: runs, with: replacement)
                    let reference = Self.attributed(text, runs)
                    reference.replaceCharacters(in: NSRange(location: lower, length: upper - lower), with: replacement)
                    #expect(model.text == reference.string)
                    #expect(model.runs == Self.runs(reference, from: runs), "replace \(lower)..<\(upper) with \(replacement)")
                }
            }
        }
    }

    @Test func replaceAllReplacesEverywhereAndKeepsTheRest() {
        let (out, count) = TextFind.replacingAll("cell", with: "unit", in: doc, options: TextFindOptions(wordMatch: .wholeWord))
        #expect(count == TextFind.matches(of: "cell", in: doc, options: TextFindOptions(wordMatch: .wholeWord)).count)
        #expect(TextFind.matches(of: "cell", in: out, options: TextFindOptions(wordMatch: .wholeWord)).isEmpty)
        #expect(out.blocks[1].text == "A unit is small. Cells divide; a cellar is not a unit.")
        #expect(out.blocks[1].runs == [TextRun(start: 2, length: 4, bold: true)])
        #expect(out.blocks[5].rows == [["Organelle", "unit part"], ["Nucleus", "in every unit"]])
        #expect(out.blocks[8].columns?[0][0].text == "Plant unit")
        #expect(out.blocks[7].alt == "a cell")
        #expect(out.blocks.map(\.id) == doc.blocks.map(\.id))
    }

    @Test func replacementContainingTheQueryDoesNotLoop() {
        let (out, count) = TextFind.replacingAll("a", with: "aa", in: TextDocument(blocks: [TextBlock(type: .paragraph, text: "a a")]),
                                                 options: TextFindOptions())
        #expect(count == 2)
        #expect(out.blocks[0].text == "aa aa")
    }

    // MARK: Reference

    private static let key = NSAttributedString.Key("run")

    private static func attributed(_ text: String, _ runs: [TextRun]) -> NSMutableAttributedString {
        let s = NSMutableAttributedString(string: text)
        for (i, r) in runs.enumerated() { s.addAttribute(key, value: i, range: NSRange(location: r.start, length: r.length)) }
        return s
    }

    private static func runs(_ s: NSAttributedString, from original: [TextRun]) -> [TextRun] {
        var out: [TextRun] = []
        s.enumerateAttribute(key, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            guard let i = v as? Int else { return }
            var run = original[i]
            run.start = r.location
            run.length = r.length
            out.append(run)
        }
        return out
    }
}

@Suite struct TextCountTests {
    @Test func englishWordsAndCharacters() {
        let c = TextCount.count("Cells are the basic unit of life.")
        #expect(c.words == 7)
        #expect(c.characters == 33)
        #expect(c.charactersWithoutSpaces == 27)
    }

    @Test func hungarianAccentsStayInsideWords() {
        let c = TextCount.count("Árvíztűrő tükörfúrógép, és a sejt.")
        #expect(c.words == 5)
        #expect(c.characters == 34)
        #expect(c.charactersWithoutSpaces == 30)
    }

    @Test func chineseAndJapaneseAreSegmentedWithoutSpaces() {
        let zh = TextCount.count("细胞是生命的基本单位")
        #expect(zh.characters == 10)
        #expect(zh.charactersWithoutSpaces == 10)
        #expect(zh.words > 1 && zh.words < 10, "ICU splits Chinese into dictionary words: \(zh.words)")
        let ja = TextCount.count("細胞は生命の単位です")
        #expect(ja.words > 1 && ja.words < ja.characters, "\(ja.words)")
    }

    @Test func emojiAndCombiningMarksAreOneCharacterEach() {
        let c = TextCount.count("👩‍🔬 e\u{301}")
        #expect(c.characters == 3)
        #expect(c.charactersWithoutSpaces == 2)
    }

    @Test func paragraphBreaksAreNotCharacters() {
        #expect(TextCount.count("one\ntwo") == TextCounts(words: 2, characters: 6, charactersWithoutSpaces: 6))
        #expect(TextCount.count("") == .zero)
        #expect(TextCount.count("   ").words == 0)
    }

    @Test func documentCountsBlocksCellsAndColumnsButNotImages() {
        let doc = TextDocument(blocks: [
            TextBlock(type: .title, text: "Notes"),
            TextBlock(type: .paragraph, text: "Two words"),
            TextBlock(type: .table, rows: [["a b", "c"], ["", "d"]]),
            TextBlock(type: .columns, columns: [[TextBlock(type: .paragraph, text: "left side")], [TextBlock(type: .paragraph, text: "right")]]),
            TextBlock(type: .image, alt: "not counted"),
            TextBlock(type: .divider),
            TextBlock(type: .paragraph, text: ""),
        ])
        let c = TextCount.count(doc)
        #expect(c.words == 1 + 2 + 4 + 3)
        #expect(c.characters == 5 + 9 + 3 + 1 + 1 + 9 + 5)
        #expect(c.charactersWithoutSpaces == 5 + 8 + 2 + 1 + 1 + 8 + 5)
    }

    /// Applies insertions and replacements in `TextFind.applyOrder` to a string, as `applyFind` does.
    private func apply(_ edits: [(NSRange, String)], to text: String) -> String {
        let s = NSMutableString(string: text)
        for i in TextFind.applyOrder(edits.map(\.0)) { s.replaceCharacters(in: edits[i].0, with: edits[i].1) }
        return s as String
    }

    @Test func insertionsAtOnePlaceKeepTheirOrder() {
        // Reject All removed two neighbours ("received" and " x"); its undo puts both back at 8, in that order.
        #expect(apply([(NSRange(location: 2, length: 0), "received"), (NSRange(location: 2, length: 0), " x")],
                      to: "i \n") == "i received x\n")
        #expect(apply([(NSRange(location: 2, length: 0), "a"), (NSRange(location: 2, length: 0), "b"),
                       (NSRange(location: 2, length: 0), "c")], to: "xxyy") == "xxabcyy")
    }

    @Test func aReplacementAtThePlaceGoesFirst() {
        // Replace "yy" and insert at the same place: the insertion lands where the replaced text began.
        #expect(apply([(NSRange(location: 2, length: 0), "a"), (NSRange(location: 2, length: 2), "Z")], to: "xxyy") == "xxaZ")
        #expect(apply([(NSRange(location: 4, length: 0), "!"), (NSRange(location: 0, length: 1), "X")], to: "abcd") == "Xbcd!")
    }
}
