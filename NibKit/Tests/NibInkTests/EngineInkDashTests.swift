import AppKit
import CoreGraphics
import Foundation
import NibStroke
import NibInkFile
import Testing
@testable import NibInk

/// A dashed or dotted engine stroke keeps its dash through the PKStroke tag (save, undo, lasso,
/// copy), and the vector form (export, thumbnails, the lasso's drag image) draws its gaps.
@Suite(.serialized) @MainActor struct EngineInkDashTests {
    init() { _ = InkHost.ready }

    private func line(_ n: Int, r: Double) -> [StrokePoint] {
        (0...n).map { i in StrokePoint(x: 10 + Double(i) * 2, y: 20, t: Double(i) / 240, r: r, force: 1) }
    }

    @Test func dashRoundTripsThroughTheTag() throws {
        let pts = line(40, r: 1.2)
        for tool in [EngineTool.ballPen, .fountainPen, .brushPen] {
            for kind in StrokeDash.allCases {
                let dash = StrokeDash.Pattern(kind, width: 2.4)
                let e = EngineStroke(tool: tool, color: .inkBlack, width: 2.4, points: pts, dash: dash)
                let seed = EngineInk.seed(for: tool, dash: dash)
                #expect(EngineInk.tool(forSeed: seed) == tool)
                #expect(EngineInk.dash(forSeed: seed) == dash)
                // Through the page file too.
                let back = try NibDrawing(fileData: NibDrawing(strokes: [e]).fileData()).strokes.first
                #expect(back?.dash == dash)
                #expect(back?.segments.count == e.segments.count)
            }
        }
        // Solid strokes keep the original tag layout.
        #expect(EngineInk.dash(forSeed: EngineInk.seed(for: .ballPen)) == nil)
        // Dash-dot is kind 3, the last free value of the 2-bit field.
        let dashDot: UInt32 = 0x4E1B_0000 | (0x80 | 40) << 8 | 3 << 5 | 2
        #expect(EngineInk.seed(for: .fountainPen, dash: StrokeDash.Pattern(.dashDotted, step: 40)) == dashDot)
        #expect(EngineInk.tool(forSeed: dashDot) == .fountainPen)
        #expect(EngineInk.dash(forSeed: dashDot) == StrokeDash.Pattern(.dashDotted, step: 40))
        // With the mask and shape flags too.
        let flagged = EngineInk.seed(for: .brushPen, dash: StrokeDash.Pattern(.dashDotted, step: 127), masked: true, shape: true)
        #expect(flagged == 0x4E1B_0000 | 0xFF << 8 | 0x80 | 3 << 5 | 0x10 | 3)
        #expect(EngineInk.tool(forSeed: flagged) == .brushPen && EngineInk.masked(forSeed: flagged) && EngineInk.shape(forSeed: flagged))
        #expect(EngineInk.dash(forSeed: flagged) == StrokeDash.Pattern(.dashDotted, step: 127))
        // Not engine: the dashed layout with kind 0 (no kind).
        #expect(EngineInk.tool(forSeed: 0x4E1B_0000 | 0x80 << 8 | 0 << 5 | 1) == nil)
        // Not engine: the dashed layout with a tool that is not a pen (so fewer seeds read as tags).
        #expect(EngineInk.tool(forSeed: 0x4E1B_0000 | 0x80 << 8 | 1 << 5 | 4) == nil)
        #expect(EngineInk.tool(forSeed: 0x4E1B_0000 | 0x80 << 8 | 1 << 5 | 0) == nil)
        #expect(EngineInk.seed(for: .highlighter, dash: StrokeDash.Pattern(.dashed, width: 2)) == EngineInk.seed(for: .highlighter))
    }

    @Test func resizedDashIsStoredAtItsNewSize() throws {
        var e = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line(40, r: 1),
                             dash: StrokeDash.Pattern(.dashed, width: 2))
        e.transform = CGAffineTransform(scaleX: 2, y: 2)
        let stored = try? NibDrawing(fileData: NibDrawing(strokes: [e]).fileData()).strokes.first
        let unit = stored?.dash?.unit ?? 0
        #expect(abs(unit / (2 * e.dash!.unit) - 1) < 0.03)
    }

    @Test func vectorExportDrawsGaps() throws {
        let e = EngineStroke(tool: .ballPen, color: .inkBlack, width: 3, points: line(50, r: 1.5),
                             dash: StrokeDash.Pattern(.dashed, width: 3))
        let solid = EngineStroke(tool: .ballPen, color: .inkBlack, width: 3, points: line(50, r: 1.5))
        func row(_ s: EngineStroke) throws -> [Bool] {
            // Through the page's ink file, then Nib's vector renderer (the export path).
            let stored = try throughFile([s])
            #expect(stored.first?.dash != nil || s.dash == nil, "the file kept the dash")
            let px = vectorRaster(stored, rect: CGRect(x: 0, y: 0, width: 120, height: 40), scale: 2)
            // The centre line, y 20 page points = 40 px from the top (240 px per row).
            return (24..<216).map { x in px[(40 * 240 + x) * 4 + 3] > 128 }
        }
        let dashed = try row(e), full = try row(solid)
        #expect(full.allSatisfy { $0 }, "the solid line has holes")
        let gaps = dashed.filter { !$0 }.count
        #expect(gaps > 40, "the export drew no gaps: \(gaps)")
        let changes = zip(dashed, dashed.dropFirst()).filter { $0 != $1 }.count
        // 96 pt of line at a 20.4 pt period (6.81 widths of 3 pt): four to five dashes, eight or more edges.
        #expect(changes >= 8, "\(changes) edges")
    }

    /// Dash-dot through the page's ink file and Nib's renderer: along a straight line, a long
    /// run, a short one, a long one, a short one; on curves for the three pens at three widths. Set
    /// `NIB_TEST_PNG_DIR` to also write the picture (`dash-dot.png`) to look at.
    @Test func dashDotRendersDashAndDot() throws {
        let width = 3.0
        let straight = EngineStroke(tool: .ballPen, color: .inkBlack, width: width, points: line(60, r: width / 2),
                                    dash: StrokeDash.Pattern(.dashDotted, width: width))
        let stored = try throughFile([straight])
        #expect(stored.first?.dash?.kind == .dashDotted)
        let px = vectorRaster(stored, rect: CGRect(x: 0, y: 0, width: 140, height: 40), scale: 2)
        let row = (0..<280).map { x in px[(40 * 280 + x) * 4 + 3] > 128 }
        var inked: [Int] = []   // lengths of the inked runs, px
        var run = 0
        for on in row { if on { run += 1 } else if run > 0 { inked.append(run); run = 0 } }
        if run > 0 { inked.append(run) }
        let unit = straight.dash!.unit * 2   // px
        // Dash: 2.89 units of centre line plus a cap each end; dot: one width. Drop the last (maybe cut short).
        let whole = inked.dropLast()
        #expect(whole.count >= 6, "\(inked)")
        for (i, n) in whole.enumerated() {
            let expected = i % 2 == 0 ? 3.89 * unit : 1.01 * unit
            #expect(abs(Double(n) - expected) < 3, "run \(i): \(n) px, expected \(expected) (\(inked))")
        }

        // The picture: three pens down, three widths across, each a wave.
        var strokes: [EngineStroke] = []
        for (row, tool) in [EngineTool.ballPen, .fountainPen, .brushPen].enumerated() {
            for (col, w) in [1.0, 2.2, 4.0].enumerated() {
                let pts = (0...160).map { i -> StrokePoint in
                    let a = Double(i) / 160 * 2 * .pi
                    return StrokePoint(x: 20 + Double(col) * 200 + Double(i), y: 60 + Double(row) * 110 + 30 * sin(a),
                                       t: Double(i) / 240, r: w / 2, force: 1, azimuth: 0.6)
                }
                // On the stored grid, as drawn strokes are.
                strokes.append(InkGrid.snapped(EngineStroke(tool: tool, color: .inkBlack, width: w, points: pts,
                                                            nibRatio: tool == .fountainPen ? 0.5 : 1,
                                                            dash: StrokeDash.Pattern(.dashDotted, width: w))))
            }
        }
        let back = try throughFile(strokes)
        #expect(back.map(\.dash) == strokes.map(\.dash))
        #expect(back.map(\.segments) == strokes.map(\.segments), "the stored strokes draw what was drawn")
        if let dir = ProcessInfo.processInfo.environment["NIB_TEST_PNG_DIR"] {
            let rect = CGRect(x: 0, y: 0, width: 620, height: 360), scale: CGFloat = 2
            var pixels = vectorRaster(back, rect: rect, scale: scale)
            // On white, so it reads in any viewer.
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let a = Int(pixels[i + 3])
                for k in 0..<3 { pixels[i + k] = UInt8(Int(pixels[i + k]) + 255 - a) }
                pixels[i + 3] = 255
            }
            let w = Int(rect.width * scale), h = Int(rect.height * scale)
            let image = pixels.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
            }
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dash-dot.png"))
        }
    }
}
