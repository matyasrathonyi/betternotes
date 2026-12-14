import UIKit

#if DEBUG
extension WhiteboardViewController {
    /// Nib Ink's input takes the pen on the board.
    var boardTestEngineInput: Bool { boardView.inkInput.isEnabled }
    /// Strokes the board's Nib Ink surface holds.
    var boardTestSurfaceCount: Int { boardView.surface.strokeCount }

    /// `hover <x> <y> <z> [roll]` (x and y as fractions of the board on screen), `hover end`, `hover state`: Nib's hover
    /// shadow on the board, placed as a hover event would (XCUITest cannot hover). The answer's fields are the page's
    /// (`EditorViewController.hoverShadowCommand`): `hover`, `d`, `shape`, `tshadow`, `tsil`, `pkhover`, `pkdraw`.
    func boardHoverCommand(_ args: [String]) -> String {
        let canvas = boardView.canvas
        let h = boardView.hoverShadow
        if args.first == "end" {
            h.hide()
        } else if args.first != "state" {
            let v = args.compactMap { Double($0) }
            guard v.count >= 3 else { return "usage: hover <x> <y> <z> [roll] | hover end | hover state" }
            h.applySystemHover()
            let b = canvas.bounds
            h.hoverSample(at: CGPoint(x: b.minX + b.width * v[0], y: b.minY + b.height * v[1]), zOffset: v[2],
                          roll: v.count >= 4 ? v[3] : nil)
        }
        let n = h.drawn
        return String(format: "hover=%@;d=%.2f;shape=%@;major=%.2f;", h.isShowing ? "shown" : "hidden", h.dot.bounds.width,
                      n.shape, n.major)
            + "tshadow=\(h.toolShadow.isShowing ? "shown" : "hidden");tsil=\(h.silhouette?.rawValue ?? "none")"
            + ";pkhover=\(h.systemHoverOn ? "on" : "off");pkrec=\(HoverShadow.systemHoverRecognizers(in: canvas).filter(\.isEnabled).count)"
            + ";pkdraw=0"
    }
}
#endif
