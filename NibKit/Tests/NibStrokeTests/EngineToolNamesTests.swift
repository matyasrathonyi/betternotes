import Testing
import NibStroke

// The engine tools' short names (`-NibInkReplayTool`, logs). There is no saved engine tool set and no versioned
// defaults: every tool draws with Nib Ink.
@Suite struct EngineToolNamesTests {
    @Test func shortNamesRoundTrip() {
        for t in EngineTool.allCases { #expect(EngineTool(shortName: t.shortName) == t) }
        #expect(EngineTool(shortName: " Fountain ") == .fountainPen)
        #expect(EngineTool(shortName: "x") == nil)
    }
}
