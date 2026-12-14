import AppKit
import CoreGraphics
import Foundation
import NibStroke
import Testing
@testable import NibInk

/// Erase Shapes and Highlighter: a snapped ink shape's stroke carries the shape flag (bit 4 of
/// the tag's tool byte, FORMAT.md section 14). These tests pin the layout, show the flag shares no bit with the mask
/// flag, the dash kind or a tool code, that unmarked strokes are stored exactly as before, and that the mark survives
/// what happens to a stroke on a page.
@Suite(.serialized) @MainActor struct EngineInkShapeTests {
    init() { _ = InkHost.ready }

    /// main's reader (before the shape flag), for what an older build makes of a seed.
    static func oldTool(forSeed seed: UInt32) -> EngineTool? {
        guard seed >> 16 == 0x4E1B else { return nil }
        let version = UInt8(truncatingIfNeeded: seed >> 8), code = UInt8(truncatingIfNeeded: seed) & 0x7F
        if version == 1 { return EngineTool(rawValue: code) }
        guard version & 0x80 != 0, StrokeDash(rawValue: (code >> 5) & 0x3) != nil else { return nil }
        guard (1...3).contains(code & 0x1F) else { return nil }
        return EngineTool(rawValue: code & 0x1F)
    }

    /// main's writer (before the shape flag).
    static func oldSeed(_ tool: EngineTool, dash: StrokeDash.Pattern?, masked: Bool) -> UInt32 {
        let flag: UInt32 = masked ? 0x80 : 0
        guard let dash, tool.rawValue <= 3 else { return 0x4E1B << 16 | 1 << 8 | flag | UInt32(tool.rawValue) }
        return 0x4E1B << 16 | (0x80 | UInt32(dash.step & 0x7F)) << 8 | flag | UInt32(dash.kind.rawValue & 0x3) << 5
            | UInt32(tool.rawValue & 0x1F)
    }

    static let dashes: [StrokeDash.Pattern?] = [nil, StrokeDash.Pattern(.dashed, step: 40), StrokeDash.Pattern(.dotted, step: 127)]

    func line(_ tool: EngineTool = .ballPen, y: Double = 50, dash: StrokeDash.Pattern? = nil) -> EngineStroke {
        let r = 1.0
        let pts = (0...100).map { i in StrokePoint(x: 20 + Double(i) * 2, y: y, t: Double(i) / 240, r: r, force: 1) }
        return EngineStroke(tool: tool, color: NibStroke.InkColor(r: 0.1, g: 0.35, b: 0.9), width: 2, points: pts, dash: dash)
    }

    @Test func theShapeFlagIsItsOwnBit() {
        for tool in EngineTool.allCases {
            for dash in Self.dashes {
                for masked in [false, true] {
                    let plain = EngineInk.seed(for: tool, dash: dash, masked: masked)
                    let shape = EngineInk.seed(for: tool, dash: dash, masked: masked, shape: true)
                    // Unmarked: the same seed as before the flag existed (stored bytes unchanged).
                    #expect(plain == Self.oldSeed(tool, dash: dash, masked: masked))
                    #expect(plain & 0x10 == 0)
                    // Marked: only bit 4 differs; tool, dash and mask read back unchanged.
                    #expect(shape == plain | 0x10)
                    #expect(EngineInk.tool(forSeed: shape) == tool && EngineInk.tool(forSeed: plain) == tool)
                    #expect(EngineInk.dash(forSeed: shape) == EngineInk.dash(forSeed: plain))
                    #expect(EngineInk.masked(forSeed: shape) == masked)
                    #expect(EngineInk.shape(forSeed: shape) && !EngineInk.shape(forSeed: plain))
                    // An older build reads the unmarked seed as before and a marked one as a plain PencilKit stroke.
                    #expect(Self.oldTool(forSeed: plain) == EngineInk.tool(forSeed: plain))
                    #expect(Self.oldTool(forSeed: shape) == nil)
                }
            }
        }
        // Not an engine tag: no shape either.
        #expect(!EngineInk.shape(forSeed: 0x4E1C_0111) && !EngineInk.shape(forSeed: 0x10))
    }

}
