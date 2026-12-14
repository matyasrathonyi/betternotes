import Foundation
import NibFormat
import Testing

/// Comments on text documents (FORMAT.md section 11, `comments`).
@Suite struct TextCommentsTests {
    private func marked(_ text: String, _ start: Int, _ length: Int, _ ids: [String], id: String = "B") -> TextBlock {
        var run = TextRun(start: start, length: length)
        run.commentIDs = ids
        return TextBlock(id: id, type: .paragraph, text: text, runs: [run])
    }

    @Test func aDocumentWithoutCommentsWritesNoCommentsField() throws {
        let doc = TextDocument(blocks: [TextBlock(type: .title, text: "T")])
        let json = try JSONSerialization.jsonObject(with: NibJSON.encode(doc)) as? [String: Any] ?? [:]
        #expect(json["comments"] == nil)
        #expect(try NibJSON.decode(TextDocument.self, from: NibJSON.encode(doc)).comments.isEmpty)
    }

    @Test func commentsRoundTripWithRepliesAndUnknownFields() throws {
        var c = TextComment(text: "Check this", quote: "bilayer")
        c.replies["R1"] = TextCommentReply(text: "Done")
        c.extra["future"] = .string("kept")
        let doc = TextDocument(blocks: [marked("Lipids form a bilayer.", 14, 7, ["C1"])], comments: ["C1": c])
        let back = try NibJSON.decode(TextDocument.self, from: NibJSON.encode(doc))
        #expect(back == doc)
        #expect(back.comments["C1"]?.replies["R1"]?.text == "Done")
        #expect(back.comments["C1"]?.extra["future"] == .string("kept"))
        #expect(back.blocks[0].runs[0].commentIDs == ["C1"])
    }

    @Test func badRecordsReadAsAbsentAndTheRestStays() throws {
        let json = #"""
        {"format":"nib.text","blocks":[],"comments":{"A":{"text":"ok","resolved":"yes","replies":{"x":3,"y":{"text":"r"}}},"B":7}}
        """#
        let doc = try NibJSON.decode(TextDocument.self, from: Data(json.utf8))
        #expect(doc.comments.keys.sorted() == ["A"])
        #expect(doc.comments["A"]?.resolved == false)
        #expect(doc.comments["A"]?.replies.keys.sorted() == ["y"])
        let notObject = try NibJSON.decode(TextDocument.self, from: Data(#"{"format":"nib.text","blocks":[],"comments":[1]}"#.utf8))
        #expect(notObject.comments.isEmpty)
    }

    @Test func anchorsSpanBlocksAndJoinTouchingRuns() {
        var a = TextRun(start: 6, length: 3, bold: true)
        a.commentIDs = ["C"]
        var b = TextRun(start: 9, length: 2)
        b.commentIDs = ["C", "D"]
        let doc = TextDocument(blocks: [TextBlock(id: "P1", type: .paragraph, text: "Hello world", runs: [a, b]),
                                        marked("Second", 0, 3, ["C"], id: "P2")],
                               comments: ["C": TextComment(text: "c"), "D": TextComment(text: "d")])
        let anchors = doc.commentAnchors
        #expect(anchors["C"] == [TextAnchorSpan(block: 0, blockID: "P1", range: 6 ..< 11),
                                 TextAnchorSpan(block: 1, blockID: "P2", range: 0 ..< 3)])
        #expect(doc.anchoredText("C") == "world\nSec")
        #expect(doc.anchoredText("D") == "ld")
        #expect(doc.commentOrder == ["C", "D"])
    }

    @Test func commentsWhoseTextIsGoneComeLastOldestFirst() {
        let old = TextComment(text: "old", created: Date(timeIntervalSince1970: 10))
        let new = TextComment(text: "new", created: Date(timeIntervalSince1970: 20))
        let doc = TextDocument(blocks: [marked("abc", 1, 1, ["Z"])],
                               comments: ["N": new, "O": old, "Z": TextComment(text: "z", created: Date(timeIntervalSince1970: 30))])
        #expect(doc.commentOrder == ["Z", "O", "N"])
        #expect(doc.anchoredText("O") == nil)
    }

    @Test func orphanMarksAreDroppedAndOtherFormattingStays() {
        var bold = TextRun(start: 0, length: 2, bold: true)
        bold.commentIDs = ["gone"]
        var plain = TextRun(start: 2, length: 2)
        plain.commentIDs = ["gone", "kept"]
        var only = TextRun(start: 4, length: 1)
        only.commentIDs = ["gone"]
        let doc = TextDocument(blocks: [TextBlock(type: .paragraph, text: "abcde", runs: [bold, plain, only])],
                               comments: ["kept": TextComment(text: "k")])
        let runs = doc.droppingOrphanCommentMarks().blocks[0].runs
        #expect(runs.count == 2)
        #expect(runs[0].bold == true && runs[0].commentIDs.isEmpty)
        #expect(runs[1].commentIDs == ["kept"])
    }

    @Test func typingGrowsACommentOnlyInside() {
        #expect(TextCommentTyping.ids(before: ["A"], after: ["A"]) == ["A"])
        #expect(TextCommentTyping.ids(before: ["A"], after: []) == [])
        #expect(TextCommentTyping.ids(before: [], after: ["A"]) == [])
        #expect(TextCommentTyping.ids(before: ["A", "B"], after: ["B", "C"]) == ["B"])
    }

    /// The editor keeps anchors as an attribute of the text storage; this is what an attributed string does with them
    /// under edits around and inside the range, with the typing rule above.
    @Test func anchorsInAnAttributedStringSurviveEditsAroundAndInside() {
        let key = NSAttributedString.Key("nib.comments")
        let s = NSMutableAttributedString(string: "The membrane is a bilayer.")
        s.addAttribute(key, value: ["C"], range: NSRange(location: 4, length: 8))   // "membrane"
        func anchor() -> String? {
            var found: NSRange?
            s.enumerateAttribute(key, in: NSRange(location: 0, length: s.length)) { v, r, _ in
                if (v as? [String])?.contains("C") == true { found = found.map { NSUnionRange($0, r) } ?? r }
            }
            return found.map { (s.string as NSString).substring(with: $0) }
        }
        func type(_ text: String, at loc: Int) {
            let before = loc > 0 ? (s.attribute(key, at: loc - 1, effectiveRange: nil) as? [String] ?? []) : []
            let after = loc < s.length ? (s.attribute(key, at: loc, effectiveRange: nil) as? [String] ?? []) : []
            let ids = TextCommentTyping.ids(before: before, after: after)
            s.insert(NSAttributedString(string: text, attributes: ids.isEmpty ? [:] : [key: ids]), at: loc)
        }
        type("cell ", at: 4)                       // before the range
        #expect(anchor() == "membrane")
        type("!", at: 17)                          // right after it
        #expect(anchor() == "membrane")
        type("-", at: 14)                          // inside
        #expect(anchor() == "membr-ane")
        s.replaceCharacters(in: NSRange(location: 0, length: 4), with: "")   // text before goes
        #expect(anchor() == "membr-ane")
        s.replaceCharacters(in: NSRange(location: 10, length: 1), with: "")  // part of it goes
        #expect(anchor() == "membrane")
        s.replaceCharacters(in: NSRange(location: 5, length: 8), with: "")   // all of it goes
        #expect(anchor() == nil)
    }

    /// Keep Both on a conflict copy: the copy's comment and suggestion marks it shares with its original get ids of
    /// their own, records copied (replies included), so resolving one paragraph's leaves the other's. An id only the copy has stays; two devices make the same ids.
    @Test func aKeptCopyGetsCommentAndSuggestionIdsOfItsOwn() throws {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        func block(_ id: String, _ text: String) -> TextBlock {
            var c = TextRun(start: 0, length: 3)
            c.commentIDs = ["c1"]
            var s = TextRun(start: 4, length: 3)
            s.suggestInsert = "s1"
            return TextBlock(id: id, type: .paragraph, text: text, runs: [c, s])
        }
        var base = TextDocument(blocks: [TextBlock(id: "T", type: .title, text: "Doc"), block("A", "one two")])
        base.comments = ["c1": TextComment(text: "check", created: when, replies: ["r1": TextCommentReply(text: "ok", created: when)])]
        base.suggestions = ["s1": TextSuggestion(created: when)]
        var ours = base, theirs = base
        ours.blocks[1].text = "one two!"
        theirs.blocks[1].text = "one two?"
        var own = TextRun(start: 7, length: 1)
        own.commentIDs = ["c9"]
        theirs.blocks[1].runs.append(own)
        theirs.comments["c9"] = TextComment(text: "only theirs", created: when)
        let merged = TextMerge.merge(base: base, ours: ours, theirs: theirs).document
        let copy = try #require(merged.blocks.first { $0.conflict != nil })
        var kept = merged
        let ci = kept.blocks.firstIndex { $0.id == copy.id }!
        kept.blocks[ci].conflict = nil
        let out = kept.detachingSharedMarks(ofBlock: copy.id)
        #expect(out == kept.detachingSharedMarks(ofBlock: copy.id))
        let original = out.blocks.first { $0.id == "A" }!, detached = out.blocks.first { $0.id == copy.id }!
        #expect(original.runs.flatMap(\.commentIDs) == ["c1"] && original.runs.compactMap(\.suggestInsert) == ["s1"])
        let cid = try #require(detached.runs.flatMap(\.commentIDs).first { $0 != "c9" })
        let sid = try #require(detached.runs.compactMap(\.suggestInsert).first)
        #expect(cid != "c1" && sid != "s1")
        #expect(detached.runs.flatMap(\.commentIDs).contains("c9"))
        #expect(out.comments[cid] == base.comments["c1"] && out.comments["c1"] == base.comments["c1"])
        #expect(out.suggestions[sid] != nil && out.suggestions["s1"] != nil)
        // Accepting the original's suggestion leaves the kept copy's.
        let accepted = out.resolvingSuggestions(["s1"], accept: true)
        #expect(accepted.blocks.first { $0.id == copy.id }?.runs.compactMap(\.suggestInsert) == [sid])
        #expect(accepted.suggestions[sid] != nil)
        // Nothing shared: nothing changes.
        #expect(base.detachingSharedMarks(ofBlock: "A") == base)
    }
}
