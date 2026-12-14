import UIKit
import NibFormat
import NibEditing
import NibRender

extension ToolState.PenType {
    /// The pen type's icon (Design/Icons/manifest.tsv).
    var symbol: String {
        switch self {
        case .fountain: "fountainPen"
        case .ball: "ballPen"
        case .brush: "brushPen"
        }
    }
}

extension RGBA {
    nonisolated var uiColor: UIColor { UIColor(cgColor: PaperRenderer.cgColor(self)) }

    nonisolated init(_ color: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func clamp(_ v: CGFloat) -> Double { Double(min(max(v, 0), 1)) }
        self.init(red: clamp(r), green: clamp(g), blue: clamp(b), alpha: clamp(a))
    }
}
