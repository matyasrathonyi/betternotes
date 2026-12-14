import UIKit
import NibFormat
import NibEditing

/// The Precision and Standard eraser's circle while it touches the page: the slot's size on
/// screen at any zoom
/// (25, 50, 100 pt), a faint grey fill (247 over white) with a 1 pt grey rim (156), under the finger or
/// Pencil from touch down to lift, never before or after. What it covers is exactly what Nib Ink's cut
/// takes (`ToolState.eraserRadius`).
///
/// One layer in the page canvas (content coordinates: page points times the canvas's zoom), above the ink
/// and PencilKit's views, never in the Metal surface.
final class EraserCircle {
    /// Grey 216 at 20 % (247 over a white page) and a grey 155 rim.
    static let fill = UIColor(red: 216 / 255, green: 216 / 255, blue: 216 / 255, alpha: 0.2)
    static let rim = UIColor(red: 155 / 255, green: 155 / 255, blue: 155 / 255, alpha: 1)
    static let rimWidth: CGFloat = 1

    private let layer = CAShapeLayer()
    private weak var canvas: (any InkCanvasGeometry)?
    private var diameter: CGFloat = 0

    /// DEBUG and tests: the last circle shown (diameter in screen points, centre in page points), and
    /// whether it shows now.
    private(set) var lastShown: (diameter: CGFloat, center: CGPoint)?
    private(set) var showCount = 0
    var isShowing: Bool { !layer.isHidden && layer.superlayer != nil }

    init() {
        layer.fillColor = Self.fill.cgColor
        layer.strokeColor = Self.rim.cgColor
        layer.lineWidth = Self.rimWidth
        layer.zPosition = 1001
        layer.isHidden = true
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "hidden": NSNull()]
    }

    /// Shows the circle at `page` (page points) on `canvas`, `screenDiameter` screen points across when the
    /// canvas shows `screenScale` screen points per page point.
    func show(at page: CGPoint, on canvas: any InkCanvasGeometry, screenDiameter: CGFloat, screenScale: CGFloat) {
        if self.canvas !== canvas || layer.superlayer !== canvas.layer {
            layer.removeFromSuperlayer()
            canvas.layer.addSublayer(layer)
            self.canvas = canvas
        }
        // Content coordinates are page points times the canvas's zoom; the circle keeps its screen size.
        let z = max(canvas.zoomScale, 0.0001)
        let d = screenDiameter * z / max(screenScale, 0.0001)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if abs(d - diameter) > 0.01 {
            diameter = d
            // The rim lies inside the outer edge (outer diameter = the size).
            let inset = Self.rimWidth * z / max(screenScale, 0.0001) / 2
            layer.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            layer.path = UIBezierPath(ovalIn: layer.bounds.insetBy(dx: inset, dy: inset)).cgPath
            layer.lineWidth = Self.rimWidth * z / max(screenScale, 0.0001)
        }
        layer.position = CGPoint(x: page.x * z, y: page.y * z)
        layer.isHidden = false
        CATransaction.commit()
        lastShown = (screenDiameter, page)
        showCount += 1
    }

    func hide() {
        guard !layer.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = true
        CATransaction.commit()
    }
}

extension EraserCircle {
    /// One circle for the app: one eraser touches the page at a time; the layer moves to the page touched.
    @MainActor static let shared = EraserCircle()
}

extension EditorViewController {
    /// Every eraser touch on a page (`engineEraserTouches`, before its own checks): the circle follows the
    /// touch for Precision and Standard and goes at the lift; the stroke eraser shows none.
    func eraserCircleTouches(_ id: PageID, _ phase: UITouch.Phase, _ points: [CGPoint]) {
        let circle = EraserCircle.shared
        guard tools.tool == .eraser, tools.eraserMode.hasSizes, phase != .ended, phase != .cancelled,
              let p = points.last, let s = session, let i = s.index(of: id), s.pages[i].isWritable,
              !stack.isInkBlocked, let slot = stack.slot(for: id) else {
            circle.hide()
            return
        }
        let screen = stack.bakedScale * stack.scroll.zoomScale
        let diameter = CGFloat(2 * tools.eraserRadius(screenScale: Double(screen))) * screen
        circle.show(at: p, on: slot.canvas, screenDiameter: diameter, screenScale: screen)
    }
}
