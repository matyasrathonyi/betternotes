import UIKit

/// Pointer first (`InputStyleMode`, the Mac): a panel under (or over) its button, in place of a touch popover. macOS
/// toolbar panels have no arrow; the Mac's popovers always draw one (even with no permitted arrow directions), so this
/// is a custom presentation in the same window: the panel at the controller's preferred size, lined up with its
/// button, a rounded hairline border and a soft shadow. A click outside closes it (and does nothing else, as a popover's
/// outside tap); Escape closes it; the arrow keys, Tab, Return and Space work its controls (`PanelKeyboard`).
/// Dismissing works as for any presented controller.
///
/// `PointerPanel.configure(_:from:)` sets this up before presenting; `adopt(_:source:rect:arrows:delegate:)` does it
/// where a factory would set up a popover (Nib's editor popovers). It keeps itself alive until the panel is dismissed.
@MainActor final class PointerPanel: NSObject, UIViewControllerTransitioningDelegate {
    /// Where the panel goes from its button: under it (the default, over it when there is no room), over it, or beside.
    enum Side { case below, above, right, left }

    private weak var source: UIView?
    private let rect: CGRect?
    private let edge: PointerChrome.Edge
    private let side: Side
    private let gap: CGFloat
    private weak var delegate: UIAdaptivePresentationControllerDelegate?

    private init(source: UIView, rect: CGRect?, edge: PointerChrome.Edge, side: Side, gap: CGFloat,
                 delegate: UIAdaptivePresentationControllerDelegate?) {
        self.source = source
        self.rect = rect
        self.edge = edge
        self.side = side
        self.gap = gap
        self.delegate = delegate
    }

    /// Makes `controller` a panel from `source` (its `rect`, else its bounds): call before presenting it.
    static func configure(_ controller: UIViewController, from source: UIView, rect: CGRect? = nil,
                          edge: PointerChrome.Edge = .leading, above: Bool = false, side: Side? = nil, gap: CGFloat = 6,
                          delegate: UIAdaptivePresentationControllerDelegate? = nil) {
        let panel = PointerPanel(source: source, rect: rect, edge: edge, side: side ?? (above ? .above : .below), gap: gap,
                                 delegate: delegate)
        controller.modalPresentationStyle = .custom
        controller.transitioningDelegate = panel
        // The transitioning delegate is weak: the controller keeps its panel.
        objc_setAssociatedObject(controller, &PointerPanel.key, panel, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// On pointer-first devices, makes `controller` a panel where it would open as a popover from `source` (`rect`,
    /// else its bounds) with `arrows`: under its button for an up arrow (or any), over it for a down arrow, beside it for
    /// a side arrow; an arrowless popover (whose rect is a centring trick) hangs under its button's trailing edge. The
    /// popover's `delegate` still hears about outside clicks. Returns false on touch devices, where the caller sets up
    /// its popover as before. Call before touching `popoverPresentationController` (UIKit keeps the presentation
    /// controller it made for the popover style once that is read).
    static func adopt(_ controller: UIViewController, source: UIView, rect: CGRect? = nil, arrows: UIPopoverArrowDirection,
                      delegate: UIAdaptivePresentationControllerDelegate?) -> Bool {
        guard InputStyleMode.isPointerFirst else { return false }
        let side: Side = arrows == .down ? .above : arrows == .left ? .right : arrows == .right ? .left : .below
        let arrowless = arrows.isEmpty
        configure(controller, from: source, rect: arrowless ? nil : rect, edge: arrowless ? .trailing : .center, side: side,
                  delegate: delegate)
        return true
    }

    private nonisolated(unsafe) static var key: UInt8 = 0

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        let p = Presentation(presentedViewController: presented, presenting: presenting, anchor: self.source, rect: rect,
                             edge: edge, side: side, gap: gap)
        p.delegate = delegate
        return p
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? { Fade(appearing: true) }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        Fade(appearing: false)
    }

    /// A quick fade, as macOS panels and menus appear.
    private final class Fade: NSObject, UIViewControllerAnimatedTransitioning {
        let appearing: Bool
        init(appearing: Bool) { self.appearing = appearing }

        func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { appearing ? 0.12 : 0.1 }

        func animateTransition(using context: UIViewControllerContextTransitioning) {
            let key: UITransitionContextViewKey = appearing ? .to : .from
            guard let view = context.view(forKey: key) else { return context.completeTransition(true) }
            if appearing {
                context.containerView.addSubview(view)
                if let to = context.viewController(forKey: .to) { view.frame = context.finalFrame(for: to) }
                view.alpha = 0
            }
            UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: [.curveEaseOut]) {
                view.alpha = self.appearing ? 1 : 0
            } completion: { _ in
                context.completeTransition(!context.transitionWasCancelled)
            }
        }
    }

    /// The panel's placement and frame, the outside-click catcher and Escape.
    private final class Presentation: UIPresentationController {
        private weak var anchor: UIView?
        private let rect: CGRect?
        private let edge: PointerChrome.Edge
        private let side: Side
        private let gap: CGFloat
        private let catcher = Catcher()
        private let frameView = FrameView()
        private var keyboard: PanelKeyboard?
        /// The responder that had the keyboard (the text view, say): it gets it back when the panel closes.
        private weak var previousResponder: UIResponder?

        static let corner: CGFloat = 12

        init(presentedViewController: UIViewController, presenting: UIViewController?, anchor: UIView?, rect: CGRect?,
             edge: PointerChrome.Edge, side: Side, gap: CGFloat) {
            self.anchor = anchor
            self.rect = rect
            self.edge = edge
            self.side = side
            self.gap = gap
            super.init(presentedViewController: presentedViewController, presenting: presenting)
        }

        override var shouldRemovePresentersView: Bool { false }

        /// The rounded frame with its border and shadow, around the controller's view.
        override var presentedView: UIView? { frameView }

        override var frameOfPresentedViewInContainerView: CGRect {
            guard let container = containerView else { return .zero }
            var size = presentedViewController.preferredContentSize
            if size.width <= 0 || size.height <= 0 { size = CGSize(width: 320, height: 240) }
            let bounds = container.bounds
            let b = anchor.map { container.convert(rect ?? $0.bounds, from: $0) }
                ?? CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
            var x: CGFloat, y: CGFloat
            switch side {
            case .below, .above:
                x = switch edge {
                case .leading: b.minX
                case .center: b.midX - size.width / 2
                case .trailing: b.maxX - size.width
                }
                // Under the button (over it for `.above`); the other side when there is no room and more there.
                let below = b.maxY + gap, over = b.minY - gap - size.height
                let roomBelow = bounds.maxY - below - size.height, roomOver = over - bounds.minY
                y = side == .above ? (roomOver >= 0 || roomOver > roomBelow ? over : below)
                                   : (roomBelow >= 0 || roomBelow > roomOver ? below : over)
            case .right, .left:
                let right = b.maxX + gap, left = b.minX - gap - size.width
                let roomRight = bounds.maxX - right - size.width, roomLeft = left - bounds.minX
                x = side == .left ? (roomLeft >= 0 || roomLeft > roomRight ? left : right)
                                  : (roomRight >= 0 || roomRight > roomLeft ? right : left)
                y = b.minY
            }
            let margin: CGFloat = 8
            x = max(bounds.minX + margin, min(x, bounds.maxX - margin - size.width))
            y = max(bounds.minY + margin, min(y, bounds.maxY - margin - size.height))
            size.height = min(size.height, bounds.height - 2 * margin)
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }

        override func presentationTransitionWillBegin() {
            guard let container = containerView else { return }
            previousResponder = Self.firstResponder(in: presentingViewController.view.window)
            catcher.frame = container.bounds
            catcher.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            catcher.close = { [weak self] in self?.closeFromOutside() }
            let keys = PanelKeyboard(root: presentedViewController.view)
            keyboard = keys
            catcher.keyboard = keys
            frameView.keyboard = keys
            frameView.close = { [weak self] in self?.closeFromOutside() }
            // Menus inside an editor panel are the app's own on the Mac (`PointerMenu`).
            if PointerMenu.isOn { frameView.adoptsSystemMenus = true }
            container.insertSubview(catcher, at: 0)
            frameView.layer.cornerRadius = Self.corner
            frameView.layer.cornerCurve = .continuous
            frameView.layer.shadowColor = UIColor.black.cgColor
            frameView.layer.shadowOpacity = 0.3
            frameView.layer.shadowRadius = 14
            frameView.layer.shadowOffset = CGSize(width: 0, height: 6)
            let content = presentedViewController.view!
            content.frame = frameView.bounds
            content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            content.layer.cornerRadius = Self.corner
            content.layer.cornerCurve = .continuous
            content.layer.masksToBounds = true
            content.layer.borderWidth = 1 / max(1, content.traitCollection.displayScale)
            content.layer.borderColor = UIColor.separator.resolvedColor(with: content.traitCollection).cgColor
            frameView.addSubview(content)
        }

        /// A click outside or Escape: as a popover's outside tap, the delegate may keep it and hears it close.
        private func closeFromOutside() {
            guard !presentedViewController.isBeingDismissed else { return }
            if delegate?.presentationControllerShouldDismiss?(self) == false { return }
            delegate?.presentationControllerWillDismiss?(self)
            presentedViewController.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                self.delegate?.presentationControllerDidDismiss?(self)
            }
        }

        override func presentationTransitionDidEnd(_ completed: Bool) {
            guard completed else { return catcher.removeFromSuperview() }
            // Escape reaches the panel, not the document under it.
            catcher.becomeFirstResponder()
            PointerChrome.nameIconButtons(in: presentedViewController.view)
        }

        override func dismissalTransitionDidEnd(_ completed: Bool) {
            guard completed else { return }
            catcher.removeFromSuperview()
            previousResponder?.becomeFirstResponder()
        }

        override func containerViewWillLayoutSubviews() {
            super.containerViewWillLayoutSubviews()
            frameView.frame = frameOfPresentedViewInContainerView
            frameView.layer.shadowPath = UIBezierPath(roundedRect: frameView.bounds, cornerRadius: Self.corner).cgPath
        }

        override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) {
            super.preferredContentSizeDidChange(forChildContentContainer: container)
            containerView?.setNeedsLayout()
            // A page pushed inside the panel: its icon buttons get their tooltips too.
            DispatchQueue.main.async { [weak self] in
                guard let self, presentedViewController.isViewLoaded else { return }
                PointerChrome.nameIconButtons(in: presentedViewController.view)
            }
        }

        private static func firstResponder(in view: UIView?) -> UIResponder? {
            guard let view else { return nil }
            if view.isFirstResponder { return view }
            for sub in view.subviews { if let r = firstResponder(in: sub) { return r } }
            return nil
        }
    }

    /// The panel's frame: the keyboard's arrows, Tab, Return and Space for a responder inside the panel (a panel
    /// that takes the keyboard itself, for Escape), except in a text field, which keeps its keys; Escape closes the
    /// panel from a text field too (a panel's own Escape, going back a page, comes first).
    private final class FrameView: UIView {
        var keyboard: PanelKeyboard?
        var close: (() -> Void)?

        override var keyCommands: [UIKeyCommand]? {
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))
            return [escape] + PanelKeyboard.commands(#selector(key(_:)))
        }

        @objc private func escape() { close?() }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(key(_:)) { return keyboard != nil && !Self.editingText(in: self) }
            return super.canPerformAction(action, withSender: sender)
        }

        @objc private func key(_ c: UIKeyCommand) { keyboard?.handle(c) }

        static func editingText(in view: UIView) -> Bool {
            if view.isFirstResponder, view is UITextInput { return true }
            return view.subviews.contains { editingText(in: $0) }
        }
    }

    /// Covers the window behind the panel: a click closes the panel, Escape too.
    private final class Catcher: UIView {
        var close: (() -> Void)?
        var keyboard: PanelKeyboard?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isAccessibilityElement = false
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        @objc private func tapped() { close?() }

        override var canBecomeFirstResponder: Bool { true }

        override var keyCommands: [UIKeyCommand]? {
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))
            escape.wantsPriorityOverSystemBehavior = true
            return [escape] + PanelKeyboard.commands(#selector(key(_:)))
        }

        @objc private func escape() { close?() }

        @objc private func key(_ c: UIKeyCommand) { keyboard?.handle(c) }
    }
}
