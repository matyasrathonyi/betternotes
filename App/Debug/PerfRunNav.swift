import UIKit

#if DEBUG
/// The navigation steps of `-NibPerfRun` (PerfRun.swift): main-thread CPU and busy wall time of each, until the app is
/// quiet again (`PerfRun.settle`).
///
/// - `tab <index>`: the window's tab at that index becomes the active one (as a click on the tab does).
/// - `home`: back to the library (Home), the editor slides down. `editor`: the active tab again, the editor slides up.
/// - `tap <accessibility id or label>`: sends a control's action (a toolbar button, a panel's button).
/// - `resize <width> <height>`: the Mac window's size, in points.
@MainActor
enum PerfRunNav {
    static func register() {
        PerfRun.extraSteps["tab"] = { args in
            guard let seam = seam() else { return ["error": "no window"] }
            let index = Int(args.first ?? "0") ?? 0
            guard index < seam.tabs.tabs.count else { return ["error": "no tab \(index)", "tabs": seam.tabs.tabs.count] }
            let id = seam.tabs.tabs[index].id
            return await measure { _ = seam.tabs.activate(id) }
        }
        PerfRun.extraSteps["home"] = { _ in
            guard let seam = seam() else { return ["error": "no window"] }
            return await measure { LibrarySlide.dismiss(seam) }
        }
        PerfRun.extraSteps["editor"] = { _ in
            guard let seam = seam() else { return ["error": "no window"] }
            return await measure { LibrarySlide.present(seam) { $0.showsEditor = true } }
        }
        PerfRun.extraSteps["tap"] = { args in
            let id = args.joined(separator: " ")
            guard let control = control(id) as? UIControl else { return ["error": "no control \(id)"] }
            return await measure {
                control.sendActions(for: control.allControlEvents.contains(.primaryActionTriggered)
                                    ? .primaryActionTriggered : .touchUpInside)
            }
        }
        PerfRun.extraSteps["resize"] = { args in
            guard let scene = windowScene() else { return ["error": "no window"] }
            let w = Double(args.first ?? "900") ?? 900, h = Double(args.count > 1 ? String(args[1]) : "700") ?? 700
            #if targetEnvironment(macCatalyst)
            let origin = scene.effectiveGeometry.systemFrame.origin
            return await measure {
                scene.requestGeometryUpdate(.Mac(systemFrame: CGRect(origin: origin, size: CGSize(width: w, height: h))))
            }
            #else
            return ["error": "Mac only"]
            #endif
        }
    }

    private static func measure(_ action: () -> Void) async -> [String: Any] {
        let t0 = CACurrentMediaTime()
        let cpu0 = PerfRun.mainCPU()
        action()
        let (wall, cpu) = await PerfRun.settle(from: t0, cpu0: cpu0)
        return ["busyWallMs": wall, "mainCPUMs": cpu, "footprintMB": PerfRun.footprintMB()]
    }

    private static func seam() -> EditorSeam? { StorageSession.current?.store?.liveSeams.first }

    private static func windowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    /// The view with `id` (accessibility identifier, or a control's label), the topmost window's first.
    private static func control(_ id: String) -> UIView? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        func find(_ v: UIView) -> UIView? {
            if v.accessibilityIdentifier == id || (v is UIControl && v.accessibilityLabel == id) { return v }
            for sub in v.subviews.reversed() { if let hit = find(sub) { return hit } }
            return nil
        }
        for w in windows.reversed() where !w.isHidden { if let hit = find(w) { return hit } }
        return nil
    }
}
#endif
