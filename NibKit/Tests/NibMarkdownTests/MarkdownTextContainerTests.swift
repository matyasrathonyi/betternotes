import AppKit
import Darwin
import Testing
@testable import NibMarkdown

/// The note's text container stays simple: TextKit 2 answers caret and selection queries of a container that is not
/// simple by laying the text out from its start, so every key in a long note cost time in proportion to the note (400 ms
/// of main thread per key at 2,000 lines on the Mac). Wide grid tables wrap
/// to fit the column (`MDTableWrap`) and need no line rects, so the editor's container is a plain `NSTextContainer`.
@MainActor @Suite struct MarkdownTextContainerTests {
    static func cpuNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    /// A container that is not simple, as the sideways-scrolling tables needed: the cost this guards against.
    final class LineRectContainer: NSTextContainer {
        override var isSimpleRectangularTextContainer: Bool { false }
    }

    /// A note of `lines` paragraphs laid out as the editor does (TextKit 2, 600 pt wide), with a table at its start.
    static func layout(lines: Int, simple: Bool = true) -> (NSTextLayoutManager, NSTextContentStorage, NSTextContainer) {
        let text = "| a | b |\n|---|---|\n| c | d |\n" + (0..<lines).map { SpeedNotes.paragraph($0) }.joined(separator: "\n") + "\n"
        let size = CGSize(width: 600, height: 0)
        let container = simple ? NSTextContainer(size: size) : LineRectContainer(size: size)
        let tlm = NSTextLayoutManager()
        tlm.textContainer = container
        let content = NSTextContentStorage()
        content.addTextLayoutManager(tlm)
        content.primaryTextLayoutManager = tlm
        content.attributedString = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 16)])
        return (tlm, content, container)
    }

    /// Thread CPU ms of `n` caret-rect queries at the end of the text, after its last screenful was laid out once
    /// (what UIKit asks for on every key: the caret, the selection, the keyboard's first rect).
    static func caretQueries(_ tlm: NSTextLayoutManager, n: Int = 20) -> Double {
        let end = tlm.documentRange.endLocation
        let near = tlm.location(end, offsetBy: -2000) ?? tlm.documentRange.location
        tlm.ensureLayout(for: NSTextRange(location: near, end: end)!)
        let a = cpuNs()
        for _ in 0..<n {
            tlm.enumerateTextSegments(in: NSTextRange(location: end), type: .standard, options: .rangeNotRequired) { _, _, _, _ in false }
        }
        return Double(cpuNs() - a) / 1e6 / Double(n)
    }

    @Test func theContainerIsSimple() {
        #expect(Self.layout(lines: 10).2.isSimpleRectangularTextContainer)
    }

    /// A caret query at the end of a 2,000-line note costs about what it costs at 200 lines. The bound is a ratio of
    /// thread CPU in one process, so it holds on a loaded Mac. Measured on a Mac (debug): 0.005 ms at 200 and at 2,000
    /// lines with the simple container, 5.4 ms at 2,000 lines when it is not simple.
    @Test func caretQueryCostDoesNotGrowWithTheNote() {
        let short = Self.caretQueries(Self.layout(lines: 200).0)
        let long = Self.caretQueries(Self.layout(lines: 2000).0)
        let lineRects = Self.caretQueries(Self.layout(lines: 2000, simple: false).0)
        print("MarkdownTextContainerTests caret query ms: 200 lines \(short), 2000 lines \(long), 2000 lines not simple \(lineRects)")
        #expect(long < max(3 * short, 0.5), "caret query \(long) ms at 2,000 lines against \(short) ms at 200")
    }
}
