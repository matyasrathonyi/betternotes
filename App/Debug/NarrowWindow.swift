#if DEBUG
import UIKit

/// `-NibNarrowWindow <points>`: a stand-in for the narrowest Split View on a headless
/// simulator, where no real Split View can be made. The app's windows are pinned to that width at the leading edge,
/// full height, with a compact horizontal size class, as in a Split View column; the rest of the screen stays black.
/// Kept on through rotations and new windows by a light timer (DEBUG and this argument only).
@MainActor enum NarrowWindow {
    static let width: CGFloat? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-NibNarrowWindow"), i + 1 < a.count,
              let w = Double(a[i + 1]), w > 0 else { return nil }
        return CGFloat(w)
    }()

    static func installIfRequested() {
        guard width != nil else { return }
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { apply() }
        }
    }

    private static func apply() {
        guard let w = width else { return }
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            let full = scene.screen.bounds
            for window in scene.windows where window.rootViewController != nil {
                // The system's keyboard and text effect windows keep their own frames.
                let name = NSStringFromClass(type(of: window))
                if name.contains("Keyboard") || name.contains("TextEffects") { continue }
                let frame = CGRect(x: 0, y: 0, width: min(w, full.width), height: full.height)
                if window.frame != frame { window.frame = frame }
                // Reading an override that was never set raises, so ask first.
                if !window.traitOverrides.contains(UITraitHorizontalSizeClass.self) {
                    window.traitOverrides.horizontalSizeClass = .compact
                }
            }
        }
    }
}
#endif
