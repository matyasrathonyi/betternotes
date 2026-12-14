import Foundation

/// The eraser filter (`The eraser ignores marks from any tool that's turned off.`).
///
/// PencilKit's eraser cannot be told to skip strokes, so the editor lets it erase and then puts the
/// ignored tools' strokes back before the change is recorded (one undo step, nothing ignored is ever
/// saved erased). Each stroke's tool comes from its ink (pen inks are Pen, `.pencil` Pencil,
/// `.marker` Highlighter); tape is a page object and the tape controller honours the filter itself.
public enum EraserFilter {
    /// Where a stroke of the merged drawing comes from.
    public enum Source: Equatable, Sendable {
        /// The stroke at this index of the drawing after the eraser.
        case erased(Int)
        /// The stroke at this index of the drawing before the eraser, put back.
        case kept(Int)
    }

    /// The strokes to keep after an erase: the erased drawing's strokes of tools the eraser may touch,
    /// with the strokes of ignored tools from before put back where they were (after as many erasable
    /// strokes as stood before them, so their stacking order holds when the eraser only removed
    /// strokes). Pieces the eraser cut from ignored strokes are dropped in favour of the originals.
    public static func merge(before: [ToolState.Tool], after: [ToolState.Tool],
                             ignores: Set<ToolState.Tool>) -> [Source] {
        guard !ignores.isEmpty else { return after.indices.map { .erased($0) } }
        return merge(kept: before.map(ignores.contains), after: after.map(ignores.contains))
    }

    /// `merge` by stroke: `kept` and `after` say, for each stroke before and after the erase, whether the eraser may
    /// not touch it (its tool is filtered out, or Erase Shapes and Highlighter keeps it).
    public static func merge(kept before: [Bool], after: [Bool]) -> [Source] {
        var pending: [(i: Int, k: Int)] = []
        var allowedBefore = 0
        for (i, keep) in before.enumerated() {
            if keep { pending.append((i, allowedBefore)) } else { allowedBefore += 1 }
        }
        var out: [Source] = []
        var c = 0
        for (j, keep) in after.enumerated() where !keep {
            while let next = pending.first, next.k <= c {
                out.append(.kept(next.i))
                pending.removeFirst()
            }
            out.append(.erased(j))
            c += 1
        }
        out += pending.map { .kept($0.i) }
        return out
    }

    /// Settings > Pen Gestures > Erase Shapes and Highlighter: off, the eraser (every mode) and
    /// Scribble to Erase leave snapped ink shapes (`shape`) and highlighter strokes alone; on, they erase them.
    public static func protects(tool: ToolState.Tool, shape: Bool, eraseShapesAndHighlighter: Bool) -> Bool {
        !eraseShapesAndHighlighter && (shape || tool == .highlighter)
    }
}
