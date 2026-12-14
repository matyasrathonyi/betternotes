import UIKit
import NibEditing

/// The left group and the tool row on boards: Search, Page Text and the Laser Pointer all
/// live on a board.
/// Search is `BoardSearchController`; Laser Pointer is `LaserOverlayView` over the board;

/// The laser over a board: one touch shows the red dot or trail, nothing is written or saved, two
/// fingers still scroll and zoom (as `LaserController` does over notebook pages).
@MainActor
final class BoardLaser: NSObject {
    private let overlay = LaserOverlayView()
    private lazy var press: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        g.minimumPressDuration = 0
        g.allowableMovement = .greatestFiniteMagnitude
        g.isEnabled = false
        return g
    }()
    private(set) var isActive = false
    var mode: ToolState.LaserMode = .dot
    var fingerPoints = true { didSet { applyTouchTypes() } }

    init(board: UIView, host: UIView) {
        super.init()
        overlay.isUserInteractionEnabled = false
        overlay.accessibilityIdentifier = "board.laser"
        overlay.translatesAutoresizingMaskIntoConstraints = false
        host.insertSubview(overlay, aboveSubview: board)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: board.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: board.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: board.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: board.bottomAnchor),
        ])
        board.addGestureRecognizer(press)
        applyTouchTypes()
    }

    func setActive(_ on: Bool) {
        guard on != isActive else { return }
        isActive = on
        press.isEnabled = on
        if !on { overlay.clear() }
        overlay.accessibilityValue = on ? mode.rawValue : nil
    }

    private func applyTouchTypes() {
        let types: [UITouch.TouchType] = fingerPoints ? [.direct, .pencil, .indirectPointer] : [.pencil, .indirectPointer]
        press.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
    }

    @objc private func pressed(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: overlay)
        switch g.state {
        case .began: overlay.begin(at: p, mode: mode)
        case .changed: overlay.move(to: p)
        case .ended, .cancelled, .failed: overlay.end()
        default: break
        }
    }
}

extension WhiteboardViewController {
    /// Hook (WhiteboardViewController.viewDidLoad, after the object tools): Search, Page Text,
    /// Laser Pointer and the Show Recordings accessory.
    func installBoardTools() {
        search.install()
        search.setChromeStyle(traitCollection.userInterfaceStyle)
        topBar.searchButton.isEnabled = true
        topBar.searchButton.toolTip = "Search"
        topBar.searchButton.addAction(UIAction { [weak self] _ in self?.search.toggle() }, for: .primaryActionTriggered)
        topBar.setAction({ [weak self] in self?.laserTapped() }, for: .laser)
        // Text hands over from the laser straight away, as in notebooks.
        topBar.setAction({ [weak self] in
            if self?.topBar.activeItem == .laser { self?.topBar.activeItem = nil }
            self?.objects.toggleTextMode()
        }, for: .text)
        let objectTools = topBar.onActiveItemChange
        topBar.onActiveItemChange = { [weak self] item in
            objectTools?(item)
            self?.laserItemChanged(item)
        }
        topBar.setAccessoryAction({ [weak self] in
            guard let self else { return }
            if !isSidebarShown { setSidebar(shown: true) }
            sidebar.showRecordings()
        }, for: .showRecordings)
    }

    // MARK: Laser Pointer

    /// First tap turns the laser on; a tap on the selected button opens `Laser Pointer` (Dot, Line).
    func laserTapped() {
        if laser.isActive, let anchor = topBar.button(for: .laser) {
            showToolPopover(.laser, from: anchor)
            return
        }
        objects.leaveTextMode()
        if let popover = toolPopover, popover.isShowing { popover.dismiss(animated: false) }
        topBar.activeItem = .laser
    }

    private func laserItemChanged(_ item: EditorToolbar.Item?) {
        let on = item == .laser
        guard on != laser.isActive else { return }
        laser.mode = tools.laserMode
        laser.fingerPoints = tools.fingerDraws
        laser.setActive(on)
        topBar.button(for: .laser)?.accessibilityValue = on ? "1" : "0"
        applyBoardInkTool() // the inert tool while the laser points
        if on {
            objects.endEditing()
            objects.clearSelection()
        }
        setInputEnabled(current != nil)
    }

    // MARK: Search hooks

    /// The find bar floats beside the zoom capsule, which no longer moves (it jumped 40 pt).
    /// iPhone: the find bar takes the bottom tool row's place until it is closed (as the notebook viewer's).
    func findBarShown(_ on: Bool) {
        if PhoneLayout.isOn { topBar.toolRow.isHidden = on }
    }
}
