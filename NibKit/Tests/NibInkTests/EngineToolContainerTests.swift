import CoreGraphics
import Foundation
import Testing
import NibStroke
@testable import NibInk

// Every engine tool is stored in the tagged-stroke container (a `.monoline`
// PKStroke whose random seed carries the tag, FORMAT.md section 14). These tests pass the per-point data each
// tool needs through PencilKit's own binary (`PKDrawing.dataRepresentation()` and back), the path every save,
// lock, copy and undo takes:
// - every tool: the radius per point (the point size);
// - the fountain pen: the nib angle in `azimuth` and the axis ratio in `secondaryScale`;
// - the pencil: the raw force, azimuth and altitude.

@Suite(.serialized) @MainActor struct EngineToolContainerTests {
    init() { _ = InkHost.ready }

    /// Tool codes are part of the file format: never renumber.
    @Test func toolCodesAreFixed() {
        #expect(EngineTool.ballPen.rawValue == 1)
        #expect(EngineTool.fountainPen.rawValue == 2)
        #expect(EngineTool.brushPen.rawValue == 3)
        #expect(EngineTool.highlighter.rawValue == 4)
        #expect(EngineTool.pencil.rawValue == 5)
        for tool in EngineTool.allCases {
            #expect(EngineInk.tool(forSeed: EngineInk.seed(for: tool)) == tool)
            #expect(EngineTool(name: tool.name) == tool)
        }
        #expect(EngineInk.tool(forSeed: 0x4E1B_0106) == nil) // a code this build does not know
    }

}
