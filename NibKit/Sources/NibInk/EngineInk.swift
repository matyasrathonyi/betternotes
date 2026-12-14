import CoreGraphics
import Foundation
import Synchronization
import NibStroke

#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Engine strokes stored inside a page's PKDrawing.
///
/// An engine stroke is a `.monoline` PKStroke without a mask whose `randomSeed` carries a tag: high 16
/// bits 0x4E1B, bits 8...15 the format version, bits 0...7 the tool code (`EngineTool.rawValue`). After
/// a save and load PencilKit reports the ink as `.pen` (see `isEngine`). Its
/// control points are the engine's shaped centre line, with `size` chosen so PencilKit's own monoline
/// render (old Nib builds, any PencilKit reader) has the engine's width. Everything that handles
/// PKStrokes and keeps `randomSeed` (undo, lasso, copy and paste, nib.ink, lock encryption) keeps the tag.
///
/// A dashed, dotted or dash-dotted stroke has bit 15 set and its pattern's size step (`StrokeDash.Pattern.step`,
/// 7 bits) in bits 8...14 instead of the format version, and its kind (`StrokeDash.rawValue`, 1 to 3) in bits 5...6 of
/// the tool byte; only the pens (tool codes 1...3) have this layout. Builds before it read such a stroke as a plain PencilKit monoline, drawn solid.
///
/// A masked stroke (eraser masks) sets bit 7 of the tool byte in either layout and carries
/// the visible region in the PKStroke's `mask` (PencilKit's meaning: stroke space, non-zero fill). Builds before it see
/// an unknown tool code and a masked stroke, so PencilKit draws it as a monoline with that mask.
public enum EngineInk {
    public static let formatVersion: UInt8 = 1
    static let mark: UInt32 = 0x4E1B

    /// PencilKit draws a `.monoline` stroke `monolineSlope * size - monolineOffset` points wide for a
    /// PKStrokePoint `size.width` (affine, not proportional: size 2 draws nothing, 4 draws 4, 8 draws 12).
    /// Measured by `EngineInkTests.monolineWidthRule` (PencilKit on macOS 27.2, the same at render
    /// scales 2 and 8, any force, altitude, azimuth or direction).
    public static let monolineSlope = 2.0
    public static let monolineOffset = 4.0

    /// The PKStrokePoint size that makes PencilKit's monoline render `2 r` wide: r + 2.
    public static func pencilKitSize(radius r: Double) -> CGFloat {
        CGFloat((2 * max(r, 0) + monolineOffset) / monolineSlope)
    }

    /// The engine radius of a PKStrokePoint size written by `pencilKitSize(radius:)` (never below 0).
    public static func radius(pencilKitSize w: CGFloat) -> Double {
        max((monolineSlope * Double(w) - monolineOffset) / 2, 0)
    }

    /// Bit 7 of the tool byte, in both layouts: the stroke carries a Nib Ink mask.
    static let maskFlag: UInt32 = 0x80
    /// Bit 4 of the tool byte, in both layouts: the stroke is a snapped ink shape (Draw Shape, Draw and Hold), which
    /// Settings > Pen Gestures > Erase Shapes and Highlighter can keep from the eraser (FORMAT.md section 14).
    /// The tool codes in use (1 to 5) leave it free; a reader without it sees an unknown tool code (a plain stroke).
    static let shapeFlag: UInt32 = 0x10

    public static func seed(for tool: EngineTool, dash: StrokeDash.Pattern? = nil, masked: Bool = false,
                            shape: Bool = false) -> UInt32 {
        let flag = (masked ? maskFlag : 0) | (shape ? shapeFlag : 0)
        // Only the pens draw dashed (a dashed tag with another tool code is not an engine tag, which keeps the
        // chance of a PencilKit stroke's random seed reading as one low: 4,608 of the 2^32 values with the mask and shape
        // flags).
        guard let dash, tool.rawValue <= 3 else {
            return mark << 16 | UInt32(formatVersion) << 8 | flag | UInt32(tool.rawValue)
        }
        return mark << 16 | (0x80 | UInt32(dash.step & 0x7F)) << 8 | flag | UInt32(dash.kind.rawValue & 0x3) << 5
            | UInt32(tool.rawValue & 0x1F)
    }

    /// The tool a random seed is tagged with: nil unless the mark and this format version (or the dashed
    /// layout) are there and the tool code is known (a newer format draws as plain PencilKit monoline in this
    /// build). The mask flag (bit 7 of the tool byte) and the shape flag (bit 4) are not part of the code.
    public static func tool(forSeed seed: UInt32) -> EngineTool? {
        guard seed >> 16 == mark else { return nil }
        let version = UInt8(truncatingIfNeeded: seed >> 8), code = UInt8(truncatingIfNeeded: seed) & 0x6F
        if version == formatVersion { return EngineTool(rawValue: code) }
        guard version & 0x80 != 0, StrokeDash(rawValue: (code >> 5) & 0x3) != nil else { return nil }
        guard (1...3).contains(code & 0x0F) else { return nil }
        return EngineTool(rawValue: code & 0x0F)
    }

    /// Whether an engine tag carries the shape flag (false for a seed that is not an engine tag).
    public static func shape(forSeed seed: UInt32) -> Bool {
        tool(forSeed: seed) != nil && seed & shapeFlag != 0
    }

    /// Whether an engine tag carries the mask flag (false for a seed that is not an engine tag).
    public static func masked(forSeed seed: UInt32) -> Bool {
        tool(forSeed: seed) != nil && seed & maskFlag != 0
    }

    /// The dash a random seed is tagged with (nil: solid, or not an engine tag).
    public static func dash(forSeed seed: UInt32) -> StrokeDash.Pattern? {
        guard seed >> 16 == mark, tool(forSeed: seed) != nil else { return nil }
        let version = UInt8(truncatingIfNeeded: seed >> 8), code = UInt8(truncatingIfNeeded: seed)
        guard version & 0x80 != 0, let kind = StrokeDash(rawValue: (code >> 5) & 0x3) else { return nil }
        return StrokeDash.Pattern(kind, step: version & 0x7F)
    }

    /// Strokes converted to or from the tagged PencilKit form (`encode`, `decode`) in this process (tests check that
    /// the notebook page's pen, eraser, undo, save and load paths make none).
    public static let conversions = Atomic<Int>(0)

    /// A mask as PencilKit hands it back, as the file holds it: on the 0.01 pt grid, without the move PencilKit appends
    /// after a final close (it draws nothing, but it would change the saved bytes; measured in tests).
    static func maskRead(_ path: CGPath) -> CGPath {
        let snapped = InkGrid.snapped(path)
        var count = 0, lastDrawn = 0
        snapped.applyWithBlock { e in
            count += 1
            if e.pointee.type != .moveToPoint { lastDrawn = count }
        }
        guard lastDrawn < count else { return snapped }
        let out = CGMutablePath()
        var i = 0
        snapped.applyWithBlock { e in
            i += 1
            guard i <= lastDrawn else { return }
            let el = e.pointee
            switch el.type {
            case .moveToPoint: out.move(to: el.points[0])
            case .addLineToPoint: out.addLine(to: el.points[0])
            case .addQuadCurveToPoint: out.addQuadCurve(to: el.points[1], control: el.points[0])
            case .addCurveToPoint: out.addCurve(to: el.points[2], control1: el.points[0], control2: el.points[1])
            case .closeSubpath: out.closeSubpath()
            @unknown default: break
            }
        }
        return out
    }

    /// `e`'s mask in page space (its transform applied), nil without one.
    public static func pageMaskPath(_ e: EngineStroke) -> CGPath? {
        // On the 0.01 pt grid when transformed (`EngineStroke.pageMaskPath`), so PencilKit's truncation (`storable`)
        // keeps the grid point and the mask read back is the one the stroke draws with now.
        e.pageMaskPath
    }

    /// The dash as stored: the points are stored in page space, so a lasso resize's scale goes into the pattern's
    /// size (rounded to its step).
    static func storedDash(_ e: EngineStroke) -> StrokeDash.Pattern? {
        guard let d = e.dash else { return nil }
        let k = e.transform == .identity ? 1 : e.transform.meanScale
        if d.scale == 1, k == 1 { return d }
        return StrokeDash.Pattern(d.kind, width: d.unit * k)
    }

    /// Draws engine strokes as vector paths into a page-space context (y down, page points): each
    /// stroke's centre line (`QuadFitter.centreLine`) stroked at 2r with round caps and joins, which is
    /// exactly the swept circle of a constant-width ball pen. The fountain and brush fill their swept nib's
    /// outline instead (`nibOutline`).
    /// A semi-transparent stroke is blended once per pixel, as one CoreGraphics path is.
    /// Pencil runs are rastered on `graphiteGrid` when given (a thumbnail's own pixels), else on the grid
    /// `graphiteCanvas(for:)` reads from `ctx`.
    public static func drawVector(_ strokes: [EngineStroke], in ctx: CGContext, graphiteGrid: GraphiteCanvas? = nil) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        var i = 0
        var graphite: GraphiteCanvas? = graphiteGrid
        while i < strokes.count {
            let s = strokes[i]
            i += 1
            // Graphite only: each run of consecutive pencil strokes is one image on one grid for
            // the page, which carries the graphite share across pen strokes (EngineInkMarks.swift).
            if s.tool == .pencil {
                var run = [s]
                while i < strokes.count, strokes[i].tool == .pencil { run.append(strokes[i]); i += 1 }
                drawGraphite(run, in: ctx, canvas: &graphite)
                continue
            }
            let pts = s.pagePoints
            guard !pts.isEmpty else { continue }
            let r = medianRadius(pts)
            let c = s.tool == .highlighter ? HighlighterInk.ink(s.color) : s.color
            let comps: [CGFloat] = [c.r, c.g, c.b, c.a].map { CGFloat(min(max($0, 0), 1)) }
            guard r > 0, let color = CGColor(colorSpace: space, components: comps) else { continue }
            // A masked stroke draws only inside its mask (page space, non-zero), an exact vector clip.
            let masked = clipToMask(s, in: ctx)
            defer { if masked { ctx.restoreGState() } }
            // The fountain and brush as their swept nib (EngineInkPens.swift).
            if s.tool == .fountainPen || s.tool == .brushPen { drawPressurePen(s, color: color, in: ctx); continue }
            ctx.saveGState()
            if s.tool == .highlighter { ctx.setBlendMode(.multiply) }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(CGFloat(2 * r))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(QuadFitter.centreLine(s.segments))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// Saves the graphics state and clips to `s`'s mask in page space when it has one (true); else changes nothing.
    static func clipToMask(_ s: EngineStroke, in ctx: CGContext) -> Bool {
        guard let path = pageMaskPath(s) else { return false }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip(using: .winding)
        return true
    }

    /// The median radius: the constant one of a ball pen stroke without sorting, else by sorting.
    static func medianRadius(_ pts: [StrokePoint]) -> Double {
        var lo = Double.infinity, hi = -Double.infinity
        for p in pts { lo = min(lo, p.r); hi = max(hi, p.r) }
        return lo == hi ? lo : pts.map(\.r).sorted()[pts.count / 2]
    }
}
