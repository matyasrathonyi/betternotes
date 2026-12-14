#if DEBUG
import UIKit

/// DEBUG: opens a panel in a running copy at a moment a script picks, for Mac screenshots where several copies share
/// one screen and launch hooks fire before the window is placed. The script writes the panel's name (as the editor's
/// launch argument takes it, `-NibTextPanel wordCount`), or `tap:<accessibility id or label>` for any button, to
/// `/tmp/nib-debug-<pid>` and posts the Darwin notification `nib.debug.<pid>` (`notifyutil -p`). The open text editor registers its handler for panel names.
/// `energy` writes the energy counters (`EnergyCounts.line`) to `/tmp/nib-energy-<pid>` (run with `-NibEnergyProbe` to
/// count main run loop wake-ups from launch).
@MainActor enum DebugTrigger {
    private static var handler: ((String) -> Void)?
    private static var started = false

    static func listen(_ handle: @escaping (String) -> Void) {
        handler = handle
        start()
    }

    static func start() {
        guard !started else { return }
        started = true
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { DebugTrigger.fire() } }
        }, "nib.debug.\(getpid())" as CFString, nil, .deliverImmediately)
    }

    private static func fire() {
        guard let text = try? String(contentsOfFile: "/tmp/nib-debug-\(getpid())", encoding: .utf8) else { return }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "energy" {
            // The energy counters now (`EnergyRegistry`): `/tmp/nib-energy-<pid>`, for Mac checks.
            try? EnergyRegistry.counts(layers: true).line.write(toFile: "/tmp/nib-energy-\(getpid())", atomically: true, encoding: .utf8)
            return
        }
        if name.hasPrefix("tap:") {
            let id = String(name.dropFirst(4))
            let hit = control(id)
            NSLog("[DebugTrigger] tap %@: %@", id, hit.map { "\(type(of: $0))" } ?? "not found")
            if let c = hit as? UIControl {
                c.sendActions(for: c.allControlEvents.contains(.primaryActionTriggered) ? .primaryActionTriggered : .touchUpInside)
            }
        } else {
            handler?(name)
        }
    }

    /// The view with `id` in the key window, the topmost presented controller's first.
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
