import Foundation
import Testing
@testable import NibMarkdown

/// `MDUndoGroup`: which edits join one undo step, and which earlier states an Undo may land on.
@Suite struct MarkdownUndoGroupTests {
    func u(_ s: String) -> [UInt16] { Array(s.utf16) }
    func caret(_ i: Int) -> NSRange { NSRange(location: i, length: 0) }

    @Test func keysAtTheCaretWithinTheDelayJoin() {
        var g = MDUndoGroup(base: u("abc"), selection: caret(3), at: 10)
        g.add(.init(range: caret(3), inserted: u(" "), selection: caret(4)), at: 10)
        #expect(g.joins(caret(4), at: 10.4))
        // A pause, another place, or a deletion away from the caret starts a new group.
        #expect(!g.joins(caret(4), at: 10.6))
        #expect(!g.joins(caret(1), at: 10.1))
        #expect(!g.joins(NSRange(location: 1, length: 1), at: 10.1))
        // Backspace (a deletion ending at the caret) and Delete (starting there) join.
        #expect(g.joins(NSRange(location: 3, length: 1), at: 10.1))
        #expect(g.joins(NSRange(location: 4, length: 1), at: 10.1))
    }

    @Test func typedStatesAreFoundFromTheTop() {
        var g = MDUndoGroup(base: u("one\n"), selection: caret(4), at: 0)
        for (i, c) in "two".enumerated() {
            g.add(.init(range: caret(4 + i), inserted: u(String(c)), selection: caret(5 + i)), at: 0.1 * Double(i))
        }
        #expect(g.state(3) == u("one\ntwo"))
        // UIKit took back the last letter only: two letters still show, and further Undos go on to the base.
        #expect(g.index(of: u("one\ntw"), below: g.count) == 2)
        #expect(g.index(of: u("one\n"), below: 2) == 0)
        #expect(g.index(of: u("one\nt!"), below: g.count) == nil)
        #expect(g.selection(after: 0) == caret(4))
    }

    @Test func aPairAndItsBackspaceAreOneStep() {
        // `(` makes `()`, Backspace in the empty pair takes both: the state after the pair lies between two equal texts.
        var g = MDUndoGroup(base: u("a "), selection: caret(2), at: 0)
        g.add(.init(range: caret(2), inserted: u("()"), selection: caret(3)), at: 0)
        #expect(g.joins(NSRange(location: 2, length: 2), at: 0.2))
        g.add(.init(range: NSRange(location: 2, length: 2), inserted: [], selection: caret(2)), at: 0.2)
        #expect(g.index(of: u("a ()"), below: g.count) == 1)
        #expect(g.index(of: u("a "), below: 1) == 0)
    }

    @Test func aBackspaceRunGoesBackToItsCaret() {
        var g = MDUndoGroup(base: u("abcdef"), selection: caret(6), at: 0)
        for i in 0..<3 { g.add(.init(range: NSRange(location: 5 - i, length: 1), inserted: [], selection: caret(5 - i)), at: 0.1) }
        #expect(g.state(3) == u("abc"))
        // The Mac's Undo of the run brings the text back with it selected; the group's start is the caret at the end.
        #expect(g.index(of: u("abcdef"), below: g.count) == 0)
        #expect(g.selection(after: 0) == caret(6))
    }

    @Test func keysTypedAndDeletedAgainUndoOneStepAtATime() {
        // Type "ab", then Backspace twice: states x, xa, xab, xa, x. UIKit's Undo of the last Backspace shows "xa", the
        // same text as after the first key; the latest match is the one that lets the next Undos walk back to the base.
        var g = MDUndoGroup(base: u("x"), selection: caret(1), at: 0)
        g.add(.init(range: caret(1), inserted: u("a"), selection: caret(2)), at: 0)
        g.add(.init(range: caret(2), inserted: u("b"), selection: caret(3)), at: 0.1)
        g.add(.init(range: NSRange(location: 2, length: 1), inserted: [], selection: caret(2)), at: 0.2)
        g.add(.init(range: NSRange(location: 1, length: 1), inserted: [], selection: caret(1)), at: 0.3)
        #expect(g.index(of: u("xa"), below: g.count) == 3)
        #expect(g.index(of: u("xab"), below: 3) == 2)
        #expect(g.index(of: u("xa"), below: 2) == 1)
        #expect(g.index(of: u("x"), below: 1) == 0)
        #expect(g.matches(u("x"), 4) && g.matches(u("x"), 0) && !g.matches(u("xa"), 0))
    }

    @Test func statesKeepTheNoteAroundTheEdits() {
        // A long note edited in the middle: each state is the base with only the edited middle replaced.
        let base = u(String(repeating: "a", count: 50) + "|" + String(repeating: "z", count: 50))
        var g = MDUndoGroup(base: base, selection: caret(50), at: 0)
        g.add(.init(range: caret(50), inserted: u("12"), selection: caret(52)), at: 0)
        g.add(.init(range: NSRange(location: 51, length: 2), inserted: u("X"), selection: caret(52)), at: 0.1)
        g.add(.init(range: NSRange(location: 40, length: 1), inserted: [], selection: caret(40)), at: 0.2)
        var expected = base
        expected.insert(contentsOf: u("12"), at: 50)
        #expect(g.state(1) == expected)
        expected.replaceSubrange(51..<53, with: u("X"))
        #expect(g.state(2) == expected)
        expected.remove(at: 40)
        #expect(g.state(3) == expected)
        #expect(g.state(0) == base)
        #expect(g.index(of: expected, below: g.count + 1) == 3)
        // Each state keeps only the stretch around its edits, not the rest of the note.
        #expect(g.kept(1) == 2)
        #expect(g.kept(2) == 2)
        #expect(g.kept(3) == 11)
        // An edit that does not fit the last state is refused and changes nothing.
        let added = g.add(.init(range: NSRange(location: 200, length: 1), inserted: [], selection: caret(0)), at: 0.3)
        #expect(!added)
        #expect(g.count == 3)
    }

    @Test func redoFindsTheNextStates() {
        var g = MDUndoGroup(base: u("- a"), selection: caret(3), at: 0)
        g.add(.init(range: caret(3), inserted: u("\n- "), selection: caret(6)), at: 0)
        g.add(.init(range: caret(6), inserted: u("b"), selection: caret(7)), at: 0.1)
        #expect(g.index(of: u("- a\n- "), above: 0) == 1)
        #expect(g.index(of: u("- a\n- b"), above: 1) == 2)
        #expect(g.index(of: u("x"), above: 0) == nil)
    }
}

/// A group an Undo passed without taking back, put back under a key queued behind the Cmd-Z.
@Suite struct MarkdownUndoGroupRestoreTests {
    func u(_ s: String) -> [UInt16] { Array(s.utf16) }
    func caret(_ i: Int) -> NSRange { NSRange(location: i, length: 0) }

    func typed(_ base: String, _ s: String) -> MDUndoGroup {
        var g = MDUndoGroup(base: u(base), selection: caret(base.utf16.count), at: 0)
        for (i, c) in s.enumerated() {
            let at = base.utf16.count + i
            g.add(.init(range: caret(at), inserted: u(String(c)), selection: caret(at + 1)), at: 0.1 * Double(i))
        }
        return g
    }

    @Test func goesBackUnderTheKeyTypedSince() {
        let earlier = typed("", "ab")
        let undone = typed("ab", "cd")
        let key = typed("abcd", "x")
        let out = MDUndoGroup.restore(undone, under: [earlier, key], since: 1)
        #expect(out?.map(\.base) == [u(""), u("ab"), u("abcd")])
    }

    @Test func notWhenTheKeyStartedFromAnotherText() {
        let undone = typed("ab", "cd")
        let key = typed("ab", "x")
        #expect(MDUndoGroup.restore(undone, under: [key], since: 0) == nil)
    }

    @Test func onTopWhenNothingWasTypedSince() {
        let undone = typed("", "ab")
        #expect(MDUndoGroup.restore(undone, under: [], since: 0)?.count == 1)
        #expect(MDUndoGroup.restore(undone, under: [], since: 1) == nil)
    }
}
