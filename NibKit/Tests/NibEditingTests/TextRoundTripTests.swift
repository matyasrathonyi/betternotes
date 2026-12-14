import Foundation
import NibFormat
import Testing
@testable import NibEditing

/// Editing a text box keeps highlight, link and unknown
/// run keys, moves paragraph runs with the text, and an untouched box counts as unchanged.
@Suite struct TextRoundTripTests {
    let style = TextRuns.defaultStyle

    func box(_ text: String, runs: [TextRun] = [], paragraphs: [ParagraphRun] = []) -> TextObject {
        TextObject(header: ObjectHeader(z: "Zz", frame: Rect(x: 0, y: 0, w: 200, h: 40)), text: text,
                   style: style, runs: runs, paragraphs: paragraphs)
    }

    @Test func runsRoundTripKeepsHighlightAndLink() throws {
        let t = box("Exam on Friday", runs: [
            TextRun(start: 0, length: 4, highlight: RGBA(hex: "#FFE066FF")!),
            TextRun(start: 8, length: 6, link: TextLink(kind: .url, url: "https://example.com")),
        ])
        let back = TextRuns.runs(from: TextRuns.spans(of: t), style: style)
        #expect(back == t.runs)
    }

    @Test func unknownRunKeysSurviveAndStaySeparate() throws {
        let t = box("abcdef", runs: [
            TextRun(start: 0, length: 2, bold: true, extra: ["wobble": .number(2)]),
            TextRun(start: 2, length: 2, bold: true),
            TextRun(start: 4, length: 2, extra: ["wobble": .number(3)]),
        ])
        let back = TextRuns.runs(from: TextRuns.spans(of: t), style: style)
        #expect(back == t.runs)
    }

    @Test func paragraphRunsFollowTypedText() {
        let text = "Exam\nBuy milk\nDone"
        let check = ParagraphRun(start: 5, length: 9, list: .check, checked: false)
        let t = box(text, paragraphs: [check])
        #expect(TextParagraphs.looks(t.paragraphs, text: text).map { $0.look?.list } == [nil, .check, nil])

        // The editor keeps each paragraph's look on its characters; typing copies the look of the
        // character before the caret (as UIKit typing attributes do).
        var perUnit: [ParagraphRun?] = []
        for (range, look) in TextParagraphs.looks(t.paragraphs, text: text) {
            perUnit += Array(repeating: look, count: range.count)
        }
        // Type "Big " at the start of the text and a new line inside "Buy milk".
        var edited = Array(text.utf16)
        edited.insert(contentsOf: Array("Big ".utf16), at: 0)
        perUnit.insert(contentsOf: Array(repeating: perUnit[0], count: 4), at: 0)
        let at = 4 + 5 + 3 // after "Big Exam\nBuy"
        edited.insert(0x0A, at: at)
        perUnit.insert(perUnit[at - 1], at: at)
        let newText = String(decoding: edited, as: UTF16.self)
        #expect(newText == "Big Exam\nBuy\n milk\nDone")
        let runs = TextParagraphs.runs(text: newText) { perUnit[$0] }
        #expect(runs == [ParagraphRun(start: 9, length: 10, list: .check, checked: false)])
        // A look with nothing left in it (alignment cleared) is not stored.
        #expect(TextParagraphs.runs(text: newText) { _ in ParagraphRun(start: 0, length: 0) }.isEmpty)
    }

    @Test func untouchedBoxIsNotChangedEvenWhenStoredRunsAreNotCanonical() {
        // Another writer stored a redundant key and two adjacent equal runs.
        let stored = box("Hello world", runs: [
            TextRun(start: 0, length: 3, bold: true, size: style.size),
            TextRun(start: 3, length: 2, bold: true),
            TextRun(start: 6, length: 5, highlight: RGBA(hex: "#FFE066FF")!),
        ], paragraphs: [ParagraphRun(start: 0, length: 11, align: .center)])
        var edited = stored
        edited.runs = TextRuns.runs(from: TextRuns.spans(of: stored), style: style)
        edited.paragraphs = TextParagraphs.runs(text: stored.text) { _ in ParagraphRun(start: 0, length: 0, align: .center) }
        edited.header.frame.h = 99
        #expect(edited.runs != stored.runs)
        #expect(TextParagraphs.sameContent(edited, stored))

        var typed = edited
        typed.text += "!"
        #expect(!TextParagraphs.sameContent(typed, stored))
        var unhighlighted = edited
        unhighlighted.runs.removeLast()
        #expect(!TextParagraphs.sameContent(unhighlighted, stored))
    }
}
