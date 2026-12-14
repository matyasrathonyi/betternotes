import Foundation
import NibEditing
import Testing

/// The Mac's own replacements in a text document (autocorrection and the like), told from typing.
@Suite struct SystemReplacementTests {
    private func r(_ l: Int, _ n: Int) -> NSRange { NSRange(location: l, length: n) }

    @Test func toldFromTyping() {
        // An autocorrection: "teh" replaced behind the caret.
        #expect(SystemReplacement.isSystem(range: r(0, 3), replacement: "the", selection: r(4, 0), composing: false))
        // Typing over a selection, typing at the caret, Backspace, composing text.
        #expect(!SystemReplacement.isSystem(range: r(0, 3), replacement: "x", selection: r(0, 3), composing: false))
        #expect(!SystemReplacement.isSystem(range: r(4, 0), replacement: "x", selection: r(4, 0), composing: false))
        #expect(!SystemReplacement.isSystem(range: r(3, 1), replacement: "", selection: r(4, 0), composing: false))
        #expect(!SystemReplacement.isSystem(range: r(0, 2), replacement: "ka", selection: r(2, 0), composing: true))
    }

    @Test func notInCodeNorOverStruckText() {
        let code: Set<Int> = [5, 6]
        let struck: Set<Int> = [1]
        func allowed(_ range: NSRange) -> Bool {
            SystemReplacement.allowed(range: range, inCode: { code.contains($0) }, struck: { struck.contains($0) })
        }
        #expect(allowed(r(2, 3)))
        #expect(!allowed(r(4, 2)))
        #expect(!allowed(r(0, 3)))
    }

    @Test func caretMovesWithTheTextBehindIt() {
        // "teh |": corrected and tracked ([-teh][+the]) makes the text 3 longer; the caret after the space follows.
        #expect(SystemReplacement.selection(after: r(0, 3), delta: 3, selection: r(4, 0)) == r(7, 0))
        // At the end of the word: the same rule.
        #expect(SystemReplacement.selection(after: r(0, 3), delta: 3, selection: r(3, 0)) == r(6, 0))
        // A word after the caret: the caret stays.
        #expect(SystemReplacement.selection(after: r(10, 3), delta: 3, selection: r(2, 0)) == r(2, 0))
        // Overlapping: the caller's own rule.
        #expect(SystemReplacement.selection(after: r(0, 3), delta: 3, selection: r(1, 0)) == nil)
    }
}
