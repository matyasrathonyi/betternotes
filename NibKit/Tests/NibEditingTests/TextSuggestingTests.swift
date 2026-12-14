import Foundation
import NibEditing
import Testing

/// Suggesting mode's plan for one change (TextSuggesting), checked by applying it to a string with per-character marks.
@Suite struct TextSuggestingTests {
    /// A string whose characters each carry an optional insert and delete mark.
    struct Marked: Equatable {
        var chars: [(Character, String?, String?)]
        static func == (a: Marked, b: Marked) -> Bool { a.description == b.description }
        init(_ s: String) { chars = s.map { ($0, nil, nil) } }
        var text: NSString { String(chars.map(\.0)) as NSString }
        /// `[+x]` inserted, `[-x]` deleted.
        var description: String {
            chars.map { c in c.1 != nil ? "[+\(c.0)]" : c.2 != nil ? "[-\(c.0)]" : String(c.0) }.joined()
        }

        mutating func apply(_ plan: TextSuggesting.Plan) {
            func start(_ op: TextSuggesting.Op) -> Int {
                switch op {
                case .remove(let r), .markDeleted(let r, _): r.location
                case .insert(let at, _, _): at
                }
            }
            // As the editor applies them: from the end backwards, in the text before the change.
            for op in plan.ops.sorted(by: { start($0) > start($1) }) {
                switch op {
                case .remove(let r): chars.removeSubrange(r.location ..< NSMaxRange(r))
                case .markDeleted(let r, let id): for i in r.location ..< NSMaxRange(r) { chars[i].2 = id }
                case .insert(let at, let text, let id): chars.insert(contentsOf: text.map { ($0, id, nil) }, at: at)
                }
            }
        }

        mutating func edit(_ range: NSRange, _ text: String, ids: inout Int) -> Int {
            var n = ids
            let snapshot = chars
            let plan = TextSuggesting.plan(replacing: range, with: text, in: self.text,
                                           insertID: { snapshot[$0].1 }, deleteID: { snapshot[$0].2 },
                                           newID: { n += 1; return "S\(n)" })
            ids = n
            apply(plan)
            return plan.caret
        }
    }

    @Test func typingIsInsertedAndContinuesOneSuggestion() {
        var m = Marked("The cat.")
        var ids = 0
        var caret = m.edit(NSRange(location: 4, length: 0), "b", ids: &ids)
        caret = m.edit(NSRange(location: caret, length: 0), "i", ids: &ids)
        caret = m.edit(NSRange(location: caret, length: 0), "g ", ids: &ids)
        #expect(m.description == "The [+b][+i][+g][+ ]cat.")
        #expect(caret == 8)
        #expect(ids == 1)
        #expect(Set(m.chars.compactMap(\.1)) == ["S1"])
    }

    @Test func backspaceStrikesAndMovesLeft() {
        var m = Marked("The cat.")
        var ids = 0
        var caret = m.edit(NSRange(location: 6, length: 1), "", ids: &ids)   // the "t"
        #expect(caret == 6)
        caret = m.edit(NSRange(location: caret - 1, length: 1), "", ids: &ids) // the "a"
        #expect(caret == 5)
        #expect(m.description == "The c[-a][-t].")
        #expect(ids == 1)   // one deletion
        #expect(m.text == "The cat.")   // nothing removed
    }

    @Test func deletingYourOwnInsertionRemovesIt() {
        var m = Marked("ab")
        var ids = 0
        let caret = m.edit(NSRange(location: 1, length: 0), "XY", ids: &ids)
        let back = m.edit(NSRange(location: caret - 1, length: 1), "", ids: &ids)
        #expect(m.description == "a[+X]b")
        #expect(back == 2)
    }

    @Test func replacingASelectionStrikesItAndInsertsAfter() {
        var m = Marked("The red cat.")
        var ids = 0
        let caret = m.edit(NSRange(location: 4, length: 3), "blue", ids: &ids)
        #expect(m.description == "The [-r][-e][-d][+b][+l][+u][+e] cat.")
        #expect(caret == 11)
        #expect(ids == 2)
    }

    @Test func paragraphBreaksAndAttachmentsAreLeftAlone() {
        var m = Marked("ab\ncd\u{FFFC}e")
        var ids = 0
        _ = m.edit(NSRange(location: 1, length: 6), "", ids: &ids)
        #expect(m.description == "a[-b]\n[-c][-d]\u{FFFC}[-e]")
        #expect(ids == 1)
    }

    @Test func alreadyStruckTextKeepsItsMark() {
        var m = Marked("abc")
        var ids = 0
        _ = m.edit(NSRange(location: 1, length: 1), "", ids: &ids)
        _ = m.edit(NSRange(location: 0, length: 3), "", ids: &ids)
        #expect(m.chars.map(\.2) == ["S1", "S1", "S1"])   // the new deletion joins the one it touches
    }

    @Test func typingOverASelectedParagraphStaysInIt() {
        var m = Marked("ab\ncd")
        var ids = 0
        let caret = m.edit(NSRange(location: 0, length: 3), "x", ids: &ids)
        #expect(m.description == "[-a][-b][+x]\ncd")
        #expect(caret == 3)
    }

    // MARK: Autocorrection in Suggesting (the Mac): the system replaces the word, as one change, like typing over it.

    /// Accept or Reject of every suggestion, as `resolveSuggestions` does.
    private func resolved(_ m: Marked, accept: Bool) -> String {
        String(m.chars.compactMap { c -> Character? in
            if c.1 != nil { return accept ? c.0 : nil }
            if c.2 != nil { return accept ? nil : c.0 }
            return c.0
        })
    }

    @Test func correctionOfAWordAlreadyThereIsTracked() {
        // "teh" was there before Suggesting; the space typed after it makes the Mac replace it with "the".
        var m = Marked("teh cat")
        var ids = 0
        _ = m.edit(NSRange(location: 0, length: 3), "the", ids: &ids)
        #expect(m.chars.filter { $0.2 != nil }.map { String($0.0) }.joined() == "teh")
        #expect(m.chars.filter { $0.1 != nil }.map { String($0.0) }.joined() == "the")
        #expect(resolved(m, accept: false) == "teh cat")
        #expect(resolved(m, accept: true) == "the cat")
    }

    @Test func correctionOfTheWritersOwnTypingStaysOneInsertion() {
        // Typed in Suggesting, then corrected: the pending insertion is replaced, as typing over it does.
        var m = Marked("A .")
        var ids = 0
        var caret = 2
        for ch in ["t", "e", "h"] { caret = m.edit(NSRange(location: caret, length: 0), ch, ids: &ids) }
        _ = m.edit(NSRange(location: 2, length: 3), "the", ids: &ids)
        #expect(m.description == "A [+t][+h][+e].")
        #expect(resolved(m, accept: false) == "A .")
        #expect(resolved(m, accept: true) == "A the.")
    }

    @Test func correctionOverOldAndTypedText() {
        // "te" was there, "h" typed in Suggesting: the old part is struck, the typed part replaced.
        var m = Marked("te x")
        var ids = 0
        _ = m.edit(NSRange(location: 2, length: 0), "h", ids: &ids)
        _ = m.edit(NSRange(location: 0, length: 3), "the", ids: &ids)
        #expect(m.chars.filter { $0.2 != nil }.map { String($0.0) }.joined() == "te")
        #expect(!m.chars.contains { $0.1 != nil && $0.2 != nil })
        #expect(resolved(m, accept: false) == "te x")
        #expect(resolved(m, accept: true) == "the x")
    }

    // MARK: A replacement the Mac made in the storage itself (`trackedReplacement`)

    private let ins = NSAttributedString.Key("nib.suggestInsert")
    private let del = NSAttributedString.Key("nib.suggestDelete")

    private func marks(_ a: NSAttributedString) -> String {
        var out = ""
        let ns = a.string as NSString
        for i in 0 ..< ns.length {
            let c = ns.substring(with: NSRange(location: i, length: 1))
            if a.attribute(ins, at: i, effectiveRange: nil) != nil { out += "[+\(c)]" }
            else if a.attribute(del, at: i, effectiveRange: nil) != nil { out += "[-\(c)]" } else { out += c }
        }
        return out
    }

    @Test func storageCorrectionOfOldTextIsStruckAndInserted() {
        // "i recieved it": the Mac made it "i received it" in the storage.
        let doc = NSAttributedString(string: "i received it", attributes: [NSAttributedString.Key("nib.blockID"): "B"])
        let old = NSAttributedString(string: "recieved", attributes: [NSAttributedString.Key("nib.blockID"): "B"])
        var n = 0
        let t = TextSuggesting.trackedReplacement(of: NSRange(location: 2, length: 8), in: doc, old: old, insertKey: ins,
                                                  deleteKey: del, newID: { n += 1; return "S\(n)" })
        #expect(marks(t.text) == "[-r][-e][-c][-i][-e][-v][-e][-d][+r][+e][+c][+e][+i][+v][+e][+d]")
        #expect(t.newIDs.count == 2)
        // The rest of the old and new attributes stay.
        #expect(t.text.attribute(NSAttributedString.Key("nib.blockID"), at: 0, effectiveRange: nil) as? String == "B")
        #expect(t.text.attribute(NSAttributedString.Key("nib.blockID"), at: 15, effectiveRange: nil) as? String == "B")
    }

    @Test func storageCorrectionOfOwnTypingReplacesTheInsertion() {
        // "teh" typed in Suggesting (insertion S1), corrected to "the" in the storage.
        let doc = NSMutableAttributedString(string: "A the.")
        let old = NSAttributedString(string: "teh", attributes: [ins: "S1"])
        var n = 1
        let t = TextSuggesting.trackedReplacement(of: NSRange(location: 2, length: 3), in: doc, old: old, insertKey: ins,
                                                  deleteKey: del, newID: { n += 1; return "S\(n)" })
        #expect(marks(t.text) == "[+t][+h][+e]")
        // "A " before it is no insertion: a new id, no deletion.
        #expect(t.newIDs.count == 1)
    }

    @Test func storageCorrectionContinuesTheInsertionBeforeIt() {
        // "ab" typed (S1) and then "teh" (S1 too); the correction stays in S1.
        let doc = NSMutableAttributedString(string: "ab", attributes: [ins: "S1"])
        doc.append(NSAttributedString(string: "the"))
        let old = NSAttributedString(string: "teh", attributes: [ins: "S1"])
        let t = TextSuggesting.trackedReplacement(of: NSRange(location: 2, length: 3), in: doc, old: old, insertKey: ins,
                                                  deleteKey: del, newID: { "new" })
        #expect(marks(t.text) == "[+t][+h][+e]")
        #expect(t.newIDs.isEmpty)
        #expect(t.text.attribute(ins, at: 0, effectiveRange: nil) as? String == "S1")
    }
}
