import SwiftUI
import UIKit

/// The New panel in a UIKit popover hanging from `+ New`, arrow up toward the button, on
/// `NewPanelBackground` (blur plus the tokens' menu tint, card and arrow one shape). Presented from UIKit rather than with SwiftUI's
/// `.popover` so the panel stays a popover in a narrow window and the button itself never changes.
///
/// Sits behind `+ New` as its anchor; `isPresented` opens and closes the panel. A choice closes the
/// panel first, then runs `choose` (a sheet or a picker cannot come up while the popover closes).
struct NewPanelPresenter: UIViewRepresentable {
    @Binding var isPresented: Bool
    /// Runs at the row's tap, before the panel closes (Quick Note starts making its notebook).
    var prepare: (NewPanelItem) -> Void = { _ in }
    let choose: (NewPanelItem) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ anchor: UIView, context: Context) {
        let c = context.coordinator
        c.anchor = anchor
        c.choose = choose
        c.prepare = prepare
        let binding = $isPresented
        c.setPresented = { binding.wrappedValue = $0 }
        if isPresented != c.isShowing {
            // Not during the SwiftUI update: present or dismiss on the next turn of the run loop.
            let show = isPresented
            Task { @MainActor in c.sync(show) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// One of Nib's popovers for `PopoverMotion` (a `PopoverInstantDismiss` delegate): a choice and an outside tap
    /// close it at once with its picture fading, as every other popover does.
    @MainActor
    final class Coordinator: PopoverInstantDismiss {
        weak var anchor: UIView?
        var choose: (NewPanelItem) -> Void = { _ in }
        var prepare: (NewPanelItem) -> Void = { _ in }
        var setPresented: (Bool) -> Void = { _ in }
        private weak var panel: UIViewController?
        var isShowing: Bool { panel != nil }

        func sync(_ show: Bool) {
            if show, panel == nil { present() } else if !show, let panel { panel.dismiss(animated: true) }
        }

        private func present() {
            guard let anchor, let window = anchor.window, var top = window.rootViewController else {
                return setPresented(false)
            }
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            // Field log: `menu` / `newPanel` from the `+ New` touch-down to the frame that shows the panel.
            MenuPerf.tap("newPanel", touch: TapClock.take())
            let phone = PhoneLayout.isOn
            let host = UIHostingController(rootView: NewPanel(compact: phone) { [weak self] item in self?.picked(item) })
            if phone {
                // iPhone: the 500 pt panel does not fit; one column in a sheet from the bottom, as the
                // system's own pickers come up on iPhone, tall enough for every row where the screen allows.
                host.modalPresentationStyle = .pageSheet
                if let sheet = host.sheetPresentationController {
                    sheet.detents = [.custom(identifier: .init("nib.newPanel")) { context in
                        min(NewPanel.compactHeight, context.maximumDetentValue)
                    }]
                    sheet.prefersGrabberVisible = true
                }
                host.presentationController?.delegate = self
                panel = host
                MenuPerf.presenting(host)
                top.present(host, animated: true)
                MenuPerf.presented()
                MenuPerf.laidOut()
                return
            }
            host.sizingOptions = .preferredContentSize
            host.modalPresentationStyle = .popover
            // The rows sit straight on the panel's surface (`NewPanelBackground`), clipped to its corner.
            host.view.backgroundColor = .clear
            host.view.layer.cornerRadius = NewPanel.corner
            host.view.layer.cornerCurve = .continuous
            host.view.layer.masksToBounds = true
            if let pop = host.popoverPresentationController {
                pop.sourceView = anchor
                pop.sourceRect = anchor.bounds
                pop.permittedArrowDirections = .up
                pop.popoverBackgroundViewClass = NewPanelBackground.self
                pop.delegate = self
            }
            panel = host
            MenuPerf.presenting(host)
            top.present(host, animated: true)
            MenuPerf.presented()
            MenuPerf.laidOut()
        }

        /// A choice closes the panel as a Nib popover row does (`PopoverMotion.dismiss`: gone at once, its picture
        /// fading over the library for 90 ms) and runs from that non-animated dismissal's completion, so a sheet,
        /// picker or new document comes up straight away and never over a panel that is still closing.
        /// Before, it ran from UIKit's animated close. DEBUG `-NibActAfterDismiss` brings that
        /// back for paired numbers.
        private func picked(_ item: NewPanelItem) {
            guard let panel else { return }
            let choose = self.choose
            self.panel = nil
            let place = "newPanel.\(item.rawValue)"
            ActTiming.tap(place)
            // Field log: Quick Note's `create` starts at the row's touch-down (`acted`: the choice ran).
            let touch = TapClock.take()
            if item == .quickNote { FieldPerf.beginCreate("quickNote", opens: true, touch: touch) }
            prepare(item)
            if ActTiming.oldLogic {
                panel.dismiss(animated: true) { [weak self] in
                    self?.setPresented(false)
                    ActTiming.acted(place)
                    choose(item)
                }
                return
            }
            // The binding follows at once, so a SwiftUI update in between does not open the panel again.
            setPresented(false)
            let container = PopoverMotion.systemMotion || PhoneLayout.isOn ? nil : panel.presentationController?.containerView
            ActTiming.dismissAtOnce(panel, place: place, using: { PopoverMotion.dismiss(panel, completion: $0) }) {
                FieldPerf.markCreate("acted")
                choose(item)
            }
            // As the Add Page cards (`AddPagePanel.closeThen`): UIKit may keep a closed popover on screen for some
            // frames while the next thing animates in; its picture fades alone.
            container?.isHidden = true
        }

        // A popover on iPad even in a narrow window (Slide Over), as the SwiftUI version was; the iPhone's sheet stays a sheet.
        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

        /// The iPhone sheet closes with the system's swipe, not the popover's instant close.
        override func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
            if PhoneLayout.isOn { return }
            super.presentationControllerWillDismiss(presentationController)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            panel = nil
            setPresented(false)
        }
    }
}

/// The New panel's surface: card and arrow as one shape, a system blur under the tokens' menu material tint
/// (light #F6F6F8, dark #252528 at 92%), corner 26, a hairline edge and a soft shadow (light 10%, dark 45% black,
/// 11 pt blur, 6 pt drop).
/// The bare system glass let covers behind it pull dark-mode labels under 4.5:1 (Photo
/// Library 3.68 over a teal cover), and a tint on the content alone left the arrow a different glass.
final class NewPanelBackground: UIPopoverBackgroundView {
    private static let arrowSize = CGSize(width: 32, height: 12)

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    /// A UIVisualEffectView takes its shape from a mask view (a layer mask is ignored by the blur).
    private let surfaceMask = ShapeView()
    private let tint = CAShapeLayer()
    /// The surface's hairline edge (mockup `glassEdge`: light black 6%, dark white 16%, 1 pt).
    private let edge = CAShapeLayer()
    private var offset: CGFloat = 0
    private var direction: UIPopoverArrowDirection = .up

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.shadowColor = UIColor.black.cgColor
        blur.mask = surfaceMask
        addSubview(blur)
        blur.contentView.layer.addSublayer(tint)
        edge.fillColor = nil
        edge.lineWidth = 1
        layer.addSublayer(edge)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override class func arrowHeight() -> CGFloat { arrowSize.height }
    override class func arrowBase() -> CGFloat { arrowSize.width }
    override class func contentViewInsets() -> UIEdgeInsets { .zero }
    override class var wantsDefaultContentAppearance: Bool { false }

    override var arrowOffset: CGFloat {
        get { offset }
        set { offset = newValue; setNeedsLayout() }
    }

    override var arrowDirection: UIPopoverArrowDirection {
        get { direction }
        set { direction = newValue; setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = Self.arrowSize.height, half = Self.arrowSize.width / 2, corner = NewPanel.corner
        // Only `.up` is permitted; any other direction draws the card alone.
        let up = direction == .up
        let card = up ? CGRect(x: 0, y: h, width: bounds.width, height: bounds.height - h) : bounds
        let path = UIBezierPath(roundedRect: card, cornerRadius: corner)
        if up {
            let tipX = min(max(bounds.midX + offset, corner + half), bounds.width - corner - half)
            let arrow = UIBezierPath()
            arrow.move(to: CGPoint(x: tipX - half, y: h + 0.5))
            arrow.addCurve(to: CGPoint(x: tipX - 3, y: 1.2),
                           controlPoint1: CGPoint(x: tipX - half + 8, y: h), controlPoint2: CGPoint(x: tipX - 7, y: 4))
            arrow.addQuadCurve(to: CGPoint(x: tipX + 3, y: 1.2), controlPoint: CGPoint(x: tipX, y: -0.6))
            arrow.addCurve(to: CGPoint(x: tipX + half, y: h + 0.5),
                           controlPoint1: CGPoint(x: tipX + 7, y: 4), controlPoint2: CGPoint(x: tipX + half - 8, y: h))
            arrow.close()
            path.append(arrow)
        }
        let dark = traitCollection.userInterfaceStyle == .dark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blur.frame = bounds
        surfaceMask.frame = bounds
        surfaceMask.shape.path = path.cgPath
        tint.frame = bounds
        tint.path = path.cgPath
        tint.fillColor = NewPanel.materialTint.resolvedColor(with: traitCollection).cgColor
        edge.frame = bounds
        // One outline for card and arrow: stroking the two shapes drew the card's top edge across the arrow's base.
        edge.path = path.cgPath.normalized()
        edge.strokeColor = UIColor(white: dark ? 1 : 0, alpha: dark ? 0.16 : 0.06).cgColor
        layer.shadowPath = path.cgPath
        layer.shadowOpacity = dark ? 0.45 : 0.1
        // Set on every layout: the popover sets this view's shadow radius to 23 after init (logged), which spread
        // the shadow about twice as far as the mockup (2x px profile 74 px against 40). 7.5 pt matches the mockup's
        // 11 pt Gaussian blur and 6 pt drop best (5.5 measured slightly tighter).
        layer.shadowRadius = 7.5
        layer.shadowOffset = CGSize(width: 0, height: 6)
        CATransaction.commit()
    }

}

/// A view drawn by its shape layer (the New panel surface's mask).
private final class ShapeView: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    var shape: CAShapeLayer { layer as! CAShapeLayer }
}
