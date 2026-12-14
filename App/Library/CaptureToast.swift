import UIKit

/// A short confirmation after a file from another app (Files, Safari, Mail: "Open in", the share sheet) became a new
/// item in the library and opened (iPhone capture). A capsule low in the window, over whatever
/// opened, for about two and a half seconds. It sits in its own window above the app's, takes no touches and never
/// becomes key, so it shows over the editor's full-screen presentation and leaves focus and the keyboard alone.
@MainActor
enum CaptureToast {
    private static var window: UIWindow?
    private static var hideTask: Task<Void, Never>?

    static func show(_ text: String) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        hideTask?.cancel()
        window?.isHidden = true
        let window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.isUserInteractionEnabled = false
        let root = UIViewController()
        root.view.backgroundColor = .clear
        root.view.isUserInteractionEnabled = false
        window.rootViewController = root

        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 2
        label.textAlignment = .center
        let capsule = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        capsule.layer.cornerRadius = 20
        capsule.layer.cornerCurve = .continuous
        capsule.clipsToBounds = true
        capsule.isAccessibilityElement = true
        capsule.accessibilityLabel = text
        capsule.accessibilityIdentifier = "capture.toast"
        capsule.accessibilityTraits = .staticText
        label.translatesAutoresizingMaskIntoConstraints = false
        capsule.translatesAutoresizingMaskIntoConstraints = false
        capsule.contentView.addSubview(label)
        root.view.addSubview(capsule)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: capsule.contentView.leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: capsule.contentView.trailingAnchor, constant: -18),
            label.topAnchor.constraint(equalTo: capsule.contentView.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: capsule.contentView.bottomAnchor, constant: -10),
            capsule.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
            capsule.widthAnchor.constraint(lessThanOrEqualTo: root.view.widthAnchor, constant: -32),
            capsule.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            // Low in the window, just over the phone's bottom tool row (about 45 pt above the safe area's bottom):
            // the top holds the tab row and, in a text document, its tool row.
            capsule.bottomAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.bottomAnchor, constant: -64),
        ])
        capsule.alpha = 0
        window.isHidden = false
        Self.window = window
        UIView.animate(withDuration: 0.25) { capsule.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: text)
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.3, animations: { capsule.alpha = 0 }) { _ in
                guard Self.window === window else { return }
                window.isHidden = true
                Self.window = nil
            }
        }
    }

    /// Touches go to the app's window under it.
    private final class PassthroughWindow: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
        override var canBecomeKey: Bool { false }
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: 0)
    }
}
