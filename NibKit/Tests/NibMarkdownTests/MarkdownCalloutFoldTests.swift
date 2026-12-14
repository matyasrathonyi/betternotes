import Foundation
import Testing
@testable import NibMarkdown

/// Foldable callouts: `-` after `[!type]` starts folded, `+` open, none is not foldable.
@Suite struct MarkdownCalloutFoldTests {
    func block(_ text: String) -> (MDBlock, [UInt16]) {
        let d = MarkdownDocument(text)
        return (d.blocks.first { $0.kind == .callout }!, d.units)
    }

    @Test func markers() {
        let (a, ua) = block("> [!note]- Title\n> body")
        #expect(MarkdownStyler.calloutFold(a, units: ua) == .folded)
        let (b, ub) = block("> [!tip]+ Title\n> body")
        #expect(MarkdownStyler.calloutFold(b, units: ub) == .open)
        let (c, uc) = block("> [!note] Title\n> body")
        #expect(MarkdownStyler.calloutFold(c, units: uc) == nil)
        let (d, ud) = block("> [!warning]-\n> body")
        #expect(MarkdownStyler.calloutFold(d, units: ud) == .folded)
    }

    @Test func bodyRange() {
        let text = "para\n\n> [!note]- Title\n> one\n> two\n\nafter"
        let d = MarkdownDocument(text)
        let blk = d.blocks.first { $0.kind == .callout }!
        let body = MarkdownStyler.calloutBody(blk, units: d.units)!
        let ns = text as NSString
        #expect(ns.substring(with: body).hasPrefix("> one\n> two"))
        let (single, us) = block("> [!note]- Only a header")
        #expect(MarkdownStyler.calloutBody(single, units: us) == nil)
        let crlf = MarkdownDocument("> [!note]- T\r\n> b")
        let cb = crlf.blocks.first { $0.kind == .callout }!
        #expect(MarkdownStyler.calloutBody(cb, units: crlf.units) == NSRange(location: 14, length: 3))
    }
}
