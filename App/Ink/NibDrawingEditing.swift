import UIKit
import NibFormat
import NibEditing
import NibStroke
import NibInk
import NibInkFile

/// The editor's ink rules on Nib's own page model (`NibDrawing`): the eraser filter, the ink
/// fill rules and colours, for a page's strokes as the model holds them. Each gives what its `PKDrawing` counterpart gave
/// for the same strokes in the tagged PencilKit form.

extension RGBA {
    /// The colour of an engine stroke (sRGB, alpha included).
    nonisolated init(_ c: InkColor) {
        self.init(red: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}

extension ObjectsController {
    /// What the ink-fill rules see of a page's strokes: creation date, drawn box and half width (the tagged form's
    /// largest point size, scaled by the stroke's transform). With `fills`, only strokes with one of their outline
    /// dates get a box (the rest can never match).
    static func fillRuleStrokes(_ d: NibDrawing, fills: [ShapeObject]? = nil) -> [InkFills.Stroke] {
        let dates = fills?.compactMap(InkFills.outlineDate)
        return d.strokes.indices.map { i in
            let date = d.dates[i].timeIntervalSinceReferenceDate
            if let dates, !dates.contains(where: { abs($0 - date) < 0.001 }) {
                return InkFills.Stroke(date: date, bounds: .null)
            }
            let s = d.strokes[i]
            return InkFills.Stroke(date: date, bounds: s.bounds, halfWidth: StrokeSampling.pointSize(of: s) / 2)
        }
    }
}

extension EditorViewController {
    /// `after` (what the eraser left) with the strokes the eraser may not take (tools the filter turns off,
    /// shapes and highlighter with Erase Shapes and Highlighter off) put back from `before`; nil when nothing needs
    /// putting back.
    func eraserFiltered(before: NibDrawing, after: NibDrawing) -> NibDrawing? {
        guard tools.tool == .eraser else { return nil }
        let rule = EraserRule(tools)
        guard rule.filters else { return nil }
        let merged = EraserFilter.merge(kept: before.strokes.map { !rule.takes($0) },
                                        after: after.strokes.map { !rule.takes($0) })
        let identical = merged.count == after.count
            && merged.enumerated().allSatisfy { i, s in s == .erased(i) }
        guard !identical else { return nil }
        var out = NibDrawing()
        for s in merged {
            switch s {
            case .erased(let j): out.append(after.strokes[j], createdAt: after.dates[j])
            case .kept(let i): out.append(before.strokes[i], createdAt: before.dates[i])
            }
        }
        return out
    }
}
