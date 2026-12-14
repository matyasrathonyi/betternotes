import UIKit
import NibEditing
import NibInk
import NibShapes
import NibStroke

extension EngineTool {
    /// The eraser filter's row for strokes of this engine tool: the three pens are "Pen".
    var filterTool: ToolState.Tool {
        switch self {
        case .ballPen, .fountainPen, .brushPen: .pen
        case .highlighter: .highlighter
        case .pencil: .pencil
        }
    }
}

/// What one eraser gesture may take: the eraser filter's tools and Settings > Pen Gestures > Erase Shapes and
/// Highlighter (off keeps snapped ink shapes, their fills and highlighter strokes from every eraser
/// mode; on erases them).
struct EraserRule {
    var tools: ToolState
    var erasesShapes: Bool

    init(_ tools: ToolState, settings: PenGestureSettings = .load()) {
        self.tools = tools
        erasesShapes = settings.eraseShapesAndHighlighter
    }

    /// Something keeps strokes from this eraser (a filtered tool, or the setting off).
    var filters: Bool { tools.eraserIsFiltered || !erasesShapes }

    func takes(_ e: EngineStroke) -> Bool {
        let tool = e.tool.filterTool
        return tools.eraserErases(tool)
            && !EraserFilter.protects(tool: tool, shape: e.shape, eraseShapesAndHighlighter: erasesShapes)
    }

    /// A fill the eraser passed over (not one whose outline it erased: that fill follows its outline). An ink fill is
    /// a shape; `outlineTool` is its outline's tool.
    func takesFill(outlineTool: ToolState.Tool) -> Bool { erasesShapes && tools.eraserErases(outlineTool) }
}
