import UIKit
import NibEditing

/// The sidebar's third tab: titled `Audio`, an empty list and a violet `Record` capsule
/// with a microphone, centred near the bottom. Recording itself belongs to the audio feature:
/// it plugs in through `AudioSidebarView.recorder`; until then Record explains that it is not
/// available yet. Recordings of the notebook appear in `list` once audio exists.
final class AudioSidebarView: UIView {
    /// Audio hook: starts a recording for the open notebook (the button is the popover anchor).
    @MainActor static var recorder: ((_ anchor: UIView) -> Void)?

    let recordButton = UIButton(type: .system)
    /// Shown when there is no recorder (this build cannot record yet).
    var onUnavailable: (() -> Void)?
    /// S4w4: this view's own Record action (boards and text documents), used before `recorder`.
    var onRecord: ((_ anchor: UIView) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "sidebar.audio"
        // The same violet capsule as the Pages tab's Add Page, on the same anchor (was a blue
        // rounded rectangle).
        let c = PagesSidebar.barCapsule(title: "Record", symbol: "mic.badge.plus")
        recordButton.configuration = c
        recordButton.accessibilityIdentifier = "sidebar.audio.record"
        PointerChrome.install(on: recordButton, shape: .capsule(), deepen: true)
        recordButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if let onRecord { onRecord(recordButton) } else if let recorder = Self.recorder { recorder(recordButton) } else { onUnavailable?() }
        }, for: .primaryActionTriggered)
        recordButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(recordButton)
        // At 2x the button spans x 257..492 and y 1486..1585 px, so 117.5 by 49.5 pt,
        // centred in the 375 pt sidebar, its bottom 41.5 pt above the screen edge.
        NSLayoutConstraint.activate([
            recordButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            recordButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -41.5),
            recordButton.heightAnchor.constraint(equalToConstant: 49.5),
            recordButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 116),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
