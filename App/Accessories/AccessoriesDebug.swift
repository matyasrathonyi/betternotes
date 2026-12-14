import UIKit
import NibEditing

/// DEBUG launch arguments for screenshots and UI tests (with `-NibOpenNotebook <title>`):
/// - `-NibAccessory zoom|ruler|timer|ruler30|rulerMenu|zoomOptions|timerPanel` opens that accessory
///   once the notebook is open (`ruler30` sets the angle to 30 degrees first, `rulerMenu` shows the
///   ruler's menu). On a whiteboard (`-NibNewWhiteboard`) the same values work through
///   `BoardAccessories`.
/// - `-NibPresentationPreview presenterPage|fullPage` shows the audience view in a small frame at
///   the bottom right, as an external display would show it (the simulators here have no display
///   that can be attached from a script).
enum AccessoriesDebug {
    static func apply(to accessories: AccessoriesController) {
        #if DEBUG
        let d = UserDefaults.standard
        let accessory = d.string(forKey: "NibAccessory")
        let preview = d.string(forKey: "NibPresentationPreview")
        guard accessory != nil || preview != nil else { return }
        Task { @MainActor [weak accessories] in
            // Wait for the notebook to open and lay out (at most 10 s).
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let accessories else { return }
                if accessories.isReady { break }
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard let accessories else { return }
            switch accessory {
            case "zoom": accessories.toggleZoomWindow()
            case "zoomOptions":
                accessories.toggleZoomWindow()
                try? await Task.sleep(for: .milliseconds(400))
                accessories.debugTap("zoomtool_dots")
            case "ruler": accessories.toggleRuler()
            case "rulerMenu":
                // The menu a tap on the ruler shows (scenes press Options or Set angle in it).
                UserDefaults.standard.set(0.0, forKey: "ruler.angle")
                accessories.toggleRuler()
                try? await Task.sleep(for: .milliseconds(400))
                accessories.ruler.showMenuForScene()
            case "ruler30":
                UserDefaults.standard.set(30.0, forKey: "ruler.angle")
                accessories.toggleRuler()
            case "timer": accessories.toggleTimeKeeper()
            case "timerPanel":
                accessories.toggleTimeKeeper()
                try? await Task.sleep(for: .milliseconds(300))
                accessories.debugTap("timeKeeper.tile")
            default: break
            }
            if let preview { accessories.showPresentationPreview(preview == "fullPage" ? .mirrorFullPage : .mirrorPresenterPage) }
        }
        #endif
    }
}

#if DEBUG
extension AccessoriesController {
    var isReady: Bool {
        guard let editor = editorForDebug, let session = editor.session else { return false }
        return !session.pages.isEmpty && editor.stack.bakedScale > 0 && session.pages.first?.ink != nil
    }

    func debugTap(_ id: String) {
        guard let root = editorForDebug?.view, let control = Self.find(id, in: root) as? UIControl else { return }
        control.sendActions(for: control is UIButton ? .primaryActionTriggered : .touchUpInside)
    }

    private static func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for v in view.subviews { if let hit = find(id, in: v) { return hit } }
        return nil
    }

    /// A 16:9 audience frame at the bottom right of the editor.
    func showPresentationPreview(_ mode: PresentationMode) {
        guard let editor = editorForDebug else { return }
        PresentationCenter.shared.setMode(mode)
        let audience = AudienceViewController()
        editor.addChild(audience)
        let frame = UIView()
        frame.backgroundColor = .black
        // Rounded, a hairline instead of the 2 pt yellow border, and small enough to stay
        // in the surround right of the page, 16 pt from the screen's edges.
        frame.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
        frame.layer.borderWidth = 1
        frame.layer.cornerRadius = 14
        frame.layer.cornerCurve = .continuous
        frame.clipsToBounds = true
        frame.accessibilityIdentifier = "presentation.preview"
        frame.translatesAutoresizingMaskIntoConstraints = false
        editor.view.addSubview(frame)
        audience.view.translatesAutoresizingMaskIntoConstraints = false
        frame.addSubview(audience.view)
        NSLayoutConstraint.activate([
            frame.trailingAnchor.constraint(equalTo: editor.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            frame.bottomAnchor.constraint(equalTo: editor.view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            frame.widthAnchor.constraint(equalToConstant: 288),
            frame.heightAnchor.constraint(equalToConstant: 162),
            audience.view.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
            audience.view.trailingAnchor.constraint(equalTo: frame.trailingAnchor),
            audience.view.topAnchor.constraint(equalTo: frame.topAnchor),
            audience.view.bottomAnchor.constraint(equalTo: frame.bottomAnchor),
        ])
        audience.didMove(toParent: editor)
        PresentationCenter.shared.attach(audience)
    }
}
#endif
