#if DEBUG
import UIKit

/// `-NibSimulatedKeyboard <height>`: the simulator has a hardware
/// keyboard connected, a Simulator-wide setting other test runs rely on, so the on-screen keyboard may
/// not come up. Text views that opt in hide the system keyboard, a keyboard-sized panel is drawn at
/// the bottom of the window, and layout reads its top edge as the keyboard's.
@MainActor enum DebugKeyboard {
    static let height: CGFloat? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-NibSimulatedKeyboard"), i + 1 < a.count,
              let h = Double(a[i + 1]), h > 0 else { return nil }
        return CGFloat(h)
    }()

    private static let panelTag = 0x4B42_4431

    /// Hides the system keyboard for `textView` and shows the panel in its window.
    static func attach(_ textView: UITextView) {
        guard height != nil else { return }
        textView.inputView = UIView(frame: .zero)
        textView.reloadInputViews()
        if let window = textView.window { showPanel(in: window) }
    }

    static func showPanel(in window: UIWindow) {
        guard let h = height, window.viewWithTag(panelTag) == nil else { return }
        let panel = UIView()
        panel.tag = panelTag
        panel.accessibilityIdentifier = "debug.simulatedKeyboard"
        panel.isUserInteractionEnabled = false
        panel.backgroundColor = UIColor(white: 0.17, alpha: 1)
        panel.layer.cornerRadius = 26
        panel.layer.cornerCurve = .continuous
        let caption = UILabel()
        caption.text = "Simulated keyboard (DEBUG)"
        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.textColor = UIColor(white: 0.6, alpha: 1)
        caption.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(caption)
        panel.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: window.leadingAnchor, constant: 6),
            panel.trailingAnchor.constraint(equalTo: window.trailingAnchor, constant: -6),
            panel.bottomAnchor.constraint(equalTo: window.bottomAnchor, constant: -6),
            panel.heightAnchor.constraint(equalToConstant: h - 6),
            caption.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            caption.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
        ])
    }

    /// The simulated keyboard's top edge in `view`'s coordinates, or nil without the argument.
    static func top(in view: UIView) -> CGFloat? {
        guard let h = height, let window = view.window else { return nil }
        return view.convert(CGPoint(x: 0, y: window.bounds.maxY - h), from: window).y
    }
}
#endif
