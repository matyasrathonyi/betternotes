import Foundation
import Testing
@testable import NibMarkdown

/// Edges of `MarkdownMotion` the recorded fixtures do not reach (`MarkdownParityTests` replays the recorded moves).
@Suite struct MarkdownMotionTests {
    @Test func groupMovesCrossALineBreakAsOneSpace() {
        let doc = MarkdownDocument("one\r\ntwo")
        // From the end of `one`: the CRLF, then `two`.
        #expect(MarkdownMotion.group(doc, from: 3, forward: true) == 8)
        #expect(MarkdownMotion.group(doc, from: 5, forward: false) == 0)
    }

    @Test func groupMovesKeepSurrogatePairsWhole() {
        let doc = MarkdownDocument("a 😀😀 b")
        // `😀` is punctuation-like (other): both emoji are one group, never half of one.
        #expect(MarkdownMotion.group(doc, from: 1, forward: true) == 6)
        #expect(MarkdownMotion.group(doc, from: 6, forward: false) == 2)
    }

    @Test func hiddenSyntaxEndsAMove() {
        let doc = MarkdownDocument("a `code` b")
        let hidden = [NSRange(location: 2, length: 1), NSRange(location: 7, length: 1)]
        #expect(MarkdownMotion.group(doc, from: 9, forward: false, hidden: hidden) == 8)
        // Starting at hidden syntax crosses all of it.
        #expect(MarkdownMotion.group(doc, from: 8, forward: false, hidden: hidden) == 7)
    }

    @Test func lineStartInCodeIsTheLineStart() {
        let doc = MarkdownDocument("```\n- not a list\n```")
        #expect(MarkdownMotion.lineStart(doc, from: 10) == 4)
    }
}
