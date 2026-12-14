import UIKit
import NibEditing

/// One page of a tool popover: a dark surface (#1A1D1E)
/// with grey cards (#2A2D2E), the title in a navigation bar, and `Settings` rows that push
/// sub-pages inside the same popover. Built on a native `UINavigationController`, so back
/// buttons, titles and the push animation are the system's.
class PopoverPage: UIViewController {
    static let background = EditorPalette.popover
    static let cardColor = EditorPalette.card
    static let pillColor = EditorPalette.pill
    /// Tool popovers are 393 wide.
    var pageWidth: CGFloat { 393 }
    /// The popover's surface (its page, bar, arrow and the popover container). A page that is not
    /// the shared dark surface (the eraser's black Advanced Settings) overrides it, so the
    /// container is that colour from the first frame and no other colour shows at its corners.
    var surfaceColor: UIColor { Self.background }
    /// A page with one height whatever its content (Elements); nil fits the content.
    var fixedContentHeight: CGFloat? { nil }
    /// Row label size and row height (`PopoverMetrics`).
    static let rowFont: CGFloat = PopoverMetrics.rowFont
    static let rowHeight: CGFloat = PopoverMetrics.rowHeight
    /// Space between cards and the page's insets; a page with other measurements overrides them.
    /// Captions get `sectionToCard` under them and `cardToSection` above them (set in `rebuild`).
    var stackSpacing: CGFloat { PopoverMetrics.isDense ? 8 : 12 }
    var stackMargins: NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: PopoverMetrics.topInset, leading: PopoverMetrics.sideInset,
                                bottom: PopoverMetrics.bottomInset, trailing: PopoverMetrics.sideInset)
    }

    let scroll = UIScrollView()
    let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = surfaceColor
        // Pair 059: nothing of a page may draw outside it (the page under a pushed one showed at its edge).
        view.clipsToBounds = true
        stack.axis = .vertical
        stack.spacing = stackSpacing
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = stackMargins
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
        ])
        rebuild()
    }

    /// Subclasses fill `stack`; call `rebuild()` to redraw from their state.
    func build() {}

    func rebuild() {
        guard isViewLoaded else { return }
        // A page on screen that rebuilds from a new state (a pen type pick) swaps its rows in place: no
        // animation picks up the new rows (they grew from the top left in an empty panel),
        // and a page whose height did not change keeps the popover's size as it is
        // (resetting it stepped the height for 300 ms).
        let onScreen = view.window != nil
        let oldHeight = contentHeight
        var size = CGSize.zero
        #if DEBUG
        if onScreen { PopoverProbe.rebuilds += 1 }
        #endif
        cardRows = [:]
        UIView.performWithoutAnimation {
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            PerfLog.measure("popover.build") { build() }
            applySectionSpacing()
            size = PerfLog.measure("popover.fit") {
                stack.systemLayoutSizeFitting(CGSize(width: pageWidth, height: 0),
                                              withHorizontalFittingPriority: .required,
                                              verticalFittingPriority: .fittingSizeLevel)
            }
            if onScreen { view.layoutIfNeeded() }
        }
        contentHeight = fixedContentHeight ?? min(size.height, 600)
        if onScreen, oldHeight > 0, abs(contentHeight - oldHeight) < 0.5 { return }
        // Measured: a popover first opens 10.5 pt shorter than its bar plus content (UIKit counts a 54 pt
        // bar, the bar ends at 77 pt with the 13 pt arrow area); the root page asks for that much more.
        let presenting = navigationController.map { $0.viewControllers.first === self && $0.view.window == nil } ?? true
        preferredContentSize = CGSize(width: pageWidth, height: contentHeight + (presenting ? 10.5 : 0))
        fitPopover()
    }

    /// Captions over cards (088): 10 pt to their card, 20 pt from the card above.
    private func applySectionSpacing() {
        let views = stack.arrangedSubviews
        for (i, v) in views.enumerated() where v.accessibilityTraits.contains(.header) && v is UILabel {
            stack.setCustomSpacing(PopoverMetrics.sectionToCard, after: v)
            if i > 0, stack.customSpacing(after: views[i - 1]) == UIStackView.spacingUseDefault {
                stack.setCustomSpacing(PopoverMetrics.cardToSection, after: views[i - 1])
            }
        }
    }

    /// The popover ends under the last row of the page on top. A
    /// navigation popover grows for a taller pushed page but keeps its height for a shorter one
    /// (Pen Settings kept the pen page's height) and after a segment change, so the page sets the
    /// navigation controller's size itself once the popover is up.
    func fitPopover() {
        guard let nav = navigationController, nav.topViewController === self, !nav.isBeingPresented,
              nav.presentingViewController != nil, nav.view.window != nil,
              nav.transitionCoordinator == nil else { return }
        settleHeight(nav)
    }

    /// The page's own content height (the stack), without any correction for UIKit's popover sizing.
    private(set) var contentHeight: CGFloat = 0
    /// The navigation controller height this page set last (`settleHeight`).
    private var lastNavHeight: CGFloat?

    /// The navigation bar's bottom inside the popover (iPadOS 26 and 27: 77 pt, the bar 54 pt tall
    /// under 23 pt of popover top).
    func barHeight(_ nav: UINavigationController) -> CGFloat {
        nav.isNavigationBarHidden ? 0 : nav.navigationBar.frame.maxY
    }

    /// What UIKit makes of the preferred sizes is not stable (measured on the 11 inch, iOS 27.0:
    /// a popover opens 10.5 pt short of its bar plus content, the navigation controller's preferred height
    /// reads back 64 pt more than set on a root page, and a pushed page cannot go below the pages under
    /// it), which left popovers 10 pt short or up to 77 pt too tall (021, 044, 046, 057). So measure:
    /// compare the popover's real height with the bar plus this page's content and move the navigation
    /// controller's preferred height by the difference, step by step; two steps without effect (a popover
    /// the screen clamps) end it.
    func settleHeight(_ nav: UINavigationController, attempts: Int = 8, stalled: Bool = false) {
        guard attempts > 0, nav.topViewController === self, nav.view.window != nil, contentHeight > 0 else { return }
        let target = ceil(barHeight(nav) + contentHeight)
        let actual = nav.view.bounds.height
        let delta = target - actual
        guard abs(delta) > 0.5 else {
            lastNavHeight = nil
            return
        }
        // Measured: the popover moves one for one with the navigation controller's preferred height, but
        // what that property reads back is not what was set (a root page reads 64 pt more), so the next
        // step starts from the value this page set last.
        let base = lastNavHeight ?? (nav.preferredContentSize.height > 0 ? nav.preferredContentSize.height : actual - 13)
        lastNavHeight = max(1, base + delta)
        nav.preferredContentSize = CGSize(width: pageWidth, height: lastNavHeight ?? 1)
        // A pushed page does not go below the pages under it (the popover keeps the tallest page of the
        // stack) unless their preferred heights drop too; each one restores its own when it shows again.
        if nav.viewControllers.count > 1 {
            let own = max(1, (lastNavHeight ?? 1) - 64)
            preferredContentSize = CGSize(width: pageWidth, height: own)
            for case let page as PopoverPage in nav.viewControllers where page !== self && page.preferredContentSize.height > own {
                page.preferredContentSize = CGSize(width: page.pageWidth, height: own)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak nav] in
            guard let self, let nav else { return }
            // No change twice in a row: the screen clamps it (or UIKit will not), stop.
            let moved = abs(nav.view.bounds.height - actual) > 0.5
            if !moved && stalled { return }
            settleHeight(nav, attempts: attempts - 1, stalled: !moved)
        }
    }

    /// During a push the system slides the page underneath to
    /// the left, and the long tail of iOS 26's spring left a strip of it (row labels, its card edge) at
    /// the popover's left edge for a few frames after the new page had arrived. Sub-pages should
    /// replace the pen page cleanly, so the covered page fades out in the first part of the push, and
    /// a page that is popped fades with the finger or the animation. Both come back on a cancelled pop.
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard animated, let nav = navigationController, !nav.isBeingDismissed, nav.presentingViewController != nil,
              let coordinator = nav.transitionCoordinator else { return }
        if nav.viewControllers.contains(self) {
            // Covered by a pushed page.
            #if DEBUG
            OpenFrameProbe.run("push", framesFrom: 0)
            #endif
            NibMotion.animate(NibMotion.control, options: [.beginFromCurrentState]) {
                self.view.alpha = 0
            }
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                if context.isCancelled { self?.view.alpha = 1 }
            }
        } else {
            // Popped: fades as it slides out, so its last points do not linger at the right edge.
            coordinator.animate(alongsideTransition: { [weak self] _ in self?.view.alpha = 0 }) { [weak self] context in
                if context.isCancelled { self?.view.alpha = 1 }
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if view.alpha < 1 {
            // Uncovered by a pop: back in step with the transition (an edge swipe follows the finger).
            if let coordinator = transitionCoordinator, animated {
                coordinator.animate(alongsideTransition: { [weak self] _ in self?.view.alpha = 1 }) { [weak self] context in
                    self?.view.alpha = context.isCancelled ? 0 : 1
                }
            } else {
                view.alpha = 1
            }
        }
        if !countsForHints, navigationController?.viewControllers.first === self {
            countsForHints = true
            NibTipView.popoverShown()
        }
    }

    /// This root page told `NibTipView` its popover is up.
    private var countsForHints = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        PopoverTiming.appeared()
        // After a presentation or a push the popover's height is measured and
        // corrected once the transition has finished (`settleHeight`).
        // A page a pushed page had lowered (`settleHeight`) asks for its own height again.
        if contentHeight > 0, preferredContentSize.height < contentHeight {
            preferredContentSize = CGSize(width: pageWidth, height: contentHeight)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let nav = navigationController else { return }
            lastNavHeight = nil
            settleHeight(nav)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        PopoverTiming.laidOut()
    }

    /// Called once when the popover holding this root page goes away (the capsule drops the halo
    /// of the slot it was opened from).
    var onClose: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.presentingViewController == nil || isDismissing {
            onClose?()
            onClose = nil
            if countsForHints {
                countsForHints = false
                NibTipView.popoverHidden()
            }
        }
    }

    /// True while this page's popover is going away (the navigation controller is what was presented).
    var isDismissing: Bool { (navigationController ?? self).isBeingDismissed }

    /// On screen and not going away.
    var isShowing: Bool {
        let host = navigationController ?? self
        return host.presentingViewController != nil && !host.isBeingDismissed
    }

    /// Wraps a root page in the navigation popover, anchored at `anchor`.
    /// `style` is the editor chrome's appearance (light or dark, following the system; the editor
    /// itself is held dark for views that are not ready for light mode yet).
    /// `clearsSubBar` false: the card hangs from its button even over the sub-bar (Elements).
    static func popover(_ root: PopoverPage, from anchor: UIView, style: UIUserInterfaceStyle = .dark,
                        arrows: UIPopoverArrowDirection = [.up, .down], clearsSubBar: Bool = true) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        // Pushed pages slide on Nib's timing (`PanelSlide`).
        nav.delegate = PopoverPageNavigation.shared
        nav.modalPresentationStyle = .popover
        nav.overrideUserInterfaceStyle = style
        // The surface is set here, before the presentation. Set later (in
        // the page's viewWillAppear) the popover container kept the shared dark colour, and its
        // corners showed around the black page's own.
        let surface = root.surfaceColor
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = surface
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [.foregroundColor: UIColor.label,
                                          .font: UIFont.systemFont(ofSize: 17, weight: .semibold)]
        nav.navigationBar.standardAppearance = appearance
        nav.navigationBar.scrollEdgeAppearance = appearance
        nav.navigationBar.compactAppearance = appearance
        nav.view.backgroundColor = surface
        // The Mac (pointer first): an arrowless panel at the same place.
        if PointerPanel.adopt(nav, source: anchor, arrows: SubBarDock.arrows(for: anchor) ?? arrows,
                              delegate: PopoverAdaptivity.shared) { return nav }
        if let p = nav.popoverPresentationController {
            // No sourceRect: the popover follows the anchor's bounds once it is laid out.
            p.sourceView = anchor
            // From a side or bottom docked sub-bar, beside or above it.
            p.permittedArrowDirections = SubBarDock.arrows(for: anchor) ?? arrows
            p.backgroundColor = surface
            p.delegate = PopoverAdaptivity.shared
            // A toolbar popover that would cut through the sub-bar opens under it.
            if clearsSubBar { SubBarClearance.apply(to: p, anchor: anchor, popoverWidth: root.pageWidth) }
        }
        return nav
    }

    // MARK: Building blocks

    func section(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        // The "Settings" caption is grey, outside the card.
        // 15 pt semibold, the same width as 16 pt regular.
        l.font = PopoverMetrics.sectionFont
        l.textColor = .secondaryLabel
        // At 2x, the caption starts 16 pt inside its card's edge; it started at the edge
        // (154.5 -> 155.5, the glyph's side bearing).
        let indent = NSMutableParagraphStyle()
        indent.firstLineHeadIndent = 15
        indent.headIndent = 15
        l.attributedText = NSAttributedString(string: text, attributes: [
            .font: PopoverMetrics.sectionFont, .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: indent,
        ])
        l.accessibilityTraits = .header
        return l
    }

    /// The small caps header inside a card (`PEN THICKNESS`, `ERASER FILTER`).
    func capsHeader(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text.uppercased()
        // Caps headers are 12 pt, not 13.
        l.font = .systemFont(ofSize: PopoverMetrics.capsFont, weight: .regular)
        l.textColor = .label
        return l
    }

    func footnote(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        // Captions are 12 pt (the 13 pt ones ran 22% too wide).
        l.font = .systemFont(ofSize: PopoverMetrics.captionFont)
        l.textColor = .secondaryLabel
        l.numberOfLines = 0
        // Measured at the page's width when the popover is sized (pair 059: without it a caption
        // counted as several lines and the popover ended 60 pt below its content).
        l.preferredMaxLayoutWidth = pageWidth - stackMargins.leading - stackMargins.trailing
        return l
    }

    /// The cards' corners (Draw Shape, the pen's sliders, Tape) are `cardCorner` (they were 16). The
    /// eraser's Advanced Settings cards use `eraserCardCorner`.
    static let cardCorner: CGFloat = 26.5
    static let eraserCardCorner: CGFloat = 32

    /// Rows in a grey rounded card, with hairlines between them.
    func card(_ rows: [UIView], insets: NSDirectionalEdgeInsets = .init(top: 0, leading: 16, bottom: 0, trailing: 16),
              corner: CGFloat = PopoverPage.cardCorner) -> UIView {
        let v = UIStackView()
        v.axis = .vertical
        v.spacing = 0
        v.isLayoutMarginsRelativeArrangement = true
        v.directionalLayoutMargins = insets
        v.backgroundColor = Self.cardColor
        v.layer.cornerRadius = corner
        v.layer.cornerCurve = .continuous
        for (i, row) in rows.enumerated() {
            if i > 0 {
                let line = UIView()
                line.backgroundColor = UIColor(white: 1, alpha: 0.1)
                let thin = line.heightAnchor.constraint(equalToConstant: 1)
                DisplayPixel.hairline(thin, of: line)
                thin.isActive = true
                v.addArrangedSubview(line)
            }
            v.addArrangedSubview(row)
        }
        return v
    }

    /// Room after a switch row's switch inside its card (a page that needs another overrides it).
    var switchTrailingInset: CGFloat { 0 }

    func switchRow(title: String, id: String, isOn: Bool, enabled: Bool = true, icon: String? = nil,
                   action: @escaping (Bool) -> Void) -> UIView {
        let l = UILabel()
        l.text = title
        // Row labels are 15 pt, rows 50 pt.
        l.font = .systemFont(ofSize: Self.rowFont)
        l.textColor = enabled ? .label : .tertiaryLabel
        let s = UISwitch()
        s.isOn = isOn
        s.isEnabled = enabled
        s.accessibilityIdentifier = id
        s.accessibilityLabel = title
        s.addAction(UIAction { [weak s] _ in action(s?.isOn ?? false) }, for: .valueChanged)
        // The Mac's dense rows: the switch at the panels' smaller size (`PanelSwitchBox`), as in the More panel.
        var views: [UIView] = [l, PopoverMetrics.isDense ? PanelSwitchBox(s) : s]
        // Eraser filter rows: the tool's glyph before the title, 20 pt across
        // (at 15 pt it drew 13.5).
        if let icon, let image = NibIcon.glyph(icon, pointSize: 21) {
            let iv = UIImageView(image: image)
            iv.tintColor = enabled ? .label : .tertiaryLabel
            iv.contentMode = .center
            iv.widthAnchor.constraint(equalToConstant: 22).isActive = true
            iv.setContentHuggingPriority(.required, for: .horizontal)
            views.insert(iv, at: 0)
        }
        let v = UIStackView(arrangedSubviews: views)
        v.alignment = .center
        v.spacing = 12
        if switchTrailingInset > 0 {
            v.isLayoutMarginsRelativeArrangement = true
            v.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: switchTrailingInset)
        }
        v.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        return v
    }

    /// A row with a trailing chevron that pushes a page; disabled (dim, no chevron) when nil.
    func drillRow(title: String, id: String, value: String? = nil, push: (() -> Void)?) -> UIView {
        var config = UIButton.Configuration.plain()
        var t = AttributedString(title)
        t.font = .systemFont(ofSize: Self.rowFont)
        config.attributedTitle = t
        config.baseForegroundColor = push == nil ? .tertiaryLabel : .label
        config.contentInsets = .zero
        let b = UIButton(configuration: config, primaryAction: UIAction { _ in push?() })
        b.contentHorizontalAlignment = .leading
        b.isEnabled = push != nil
        b.accessibilityIdentifier = id
        if push == nil { b.accessibilityHint = "Not available yet" }
        let trailing = UIStackView()
        trailing.spacing = 8
        trailing.alignment = .center
        if let value {
            let v = UILabel()
            v.text = value
            v.font = .systemFont(ofSize: Self.rowFont)
            v.textColor = push == nil ? .tertiaryLabel : NibPalette.accentText
            trailing.addArrangedSubview(v)
        }
        let chevron = UIImageView(image: NibIcon.native("chevron.right",
                                                        configuration: UIImage.SymbolConfiguration(pointSize: 13)))
        chevron.tintColor = push == nil ? .quaternaryLabel : .secondaryLabel
        trailing.addArrangedSubview(chevron)
        trailing.isUserInteractionEnabled = false
        let row = UIStackView(arrangedSubviews: [b, trailing])
        row.alignment = .center
        row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        return row
    }

    /// One slider of a slider card: caps title, whole percent at the right, value 0...1.
    struct SliderRow {
        var title: String
        var id: String
        var value: Double
        /// Native tick marks the value snaps to (5 for sharpness and pressure, 4 for
        /// flatness); 0 is a continuous slider (stabilization).
        var ticks: Int
        var set: (Double) -> Void
        /// Each value while the finger is still down (the page's live preview); `set` stores the one it lifts on.
        var live: ((Double) -> Void)? = nil
    }

    /// DEBUG `-NibPopoverRebuilds`: the behaviour before in-place slider updates (`PopoverProbe`).
    static var oldRebuilds: Bool {
        #if DEBUG
        PopoverProbe.oldBehaviour
        #else
        false
        #endif
    }

    private let cardSliders = NSHashTable<UISlider>.weakObjects()
    /// A slider of a slider card is under the finger: pages skip rebuilds until it lifts.
    var isDraggingSlider: Bool { cardSliders.allObjects.contains { $0.isTracking } }
    /// The slider card rows of the page as built, by id (`setCardSlider`).
    private var cardRows: [String: (slider: UISlider, percent: UILabel)] = [:]

    /// Shows `value` on the slider card row `id` in place: its percentage and its knob. A slider under the
    /// finger keeps what the finger shows (the page does not rebuild for it).
    func setCardSlider(_ id: String, value: Double) {
        guard let row = cardRows[id], !row.slider.isTracking else { return }
        if abs(Double(row.slider.value) - value) > 1e-6 { row.slider.value = Float(value) }
        let text = ToolState.PenFeel.percent(value)
        row.percent.text = text
        row.slider.accessibilityValue = text
    }

    /// The slider card: rows of an uppercase title, the value as a
    /// percentage at the right and a native slider under them, hairlines between rows. The value
    /// is stored when the finger lifts (or on each VoiceOver step); `live` sees each value before that.
    func sliderCard(_ rows: [SliderRow]) -> UIView {
        card(rows.map { row in
            let title = capsHeader(row.title)
            // Titles and percentages are 10.5 pt, rows 62.5 pt.
            title.font = .systemFont(ofSize: PopoverMetrics.sliderTitleFont)
            let percent = UILabel()
            percent.font = .monospacedDigitSystemFont(ofSize: PopoverMetrics.sliderTitleFont, weight: .regular)
            percent.textColor = .label
            percent.text = ToolState.PenFeel.percent(row.value)
            percent.setContentHuggingPriority(.required, for: .horizontal)
            let header = UIStackView(arrangedSubviews: [title, percent])
            let slider = UISlider()
            slider.maximumTrackTintColor = EditorPalette.track
            slider.minimumValue = 0
            slider.maximumValue = 1
            if row.ticks > 1 {
                slider.trackConfiguration = UISlider.TrackConfiguration(allowsTickValuesOnly: true, numberOfTicks: row.ticks)
            }
            slider.value = Float(row.value)
            slider.accessibilityIdentifier = row.id
            slider.accessibilityLabel = row.title
            slider.accessibilityValue = percent.text
            let set = row.set
            let live = row.live
            slider.addAction(UIAction { [weak self, weak slider, weak percent] _ in
                guard let slider else { return }
                let text = ToolState.PenFeel.percent(Double(slider.value))
                percent?.text = text
                slider.accessibilityValue = text
                if slider.isTracking {
                    if !PopoverPage.oldRebuilds { live?(Double(slider.value)) }
                    #if DEBUG
                    if let self { PopoverProbe.dragMoved(self) }
                    #endif
                } else {
                    set(Double(slider.value))
                }
            }, for: .valueChanged)
            #if DEBUG
            slider.addAction(UIAction { [weak self] _ in
                if let self { PopoverProbe.dragBegan(self) }
            }, for: .touchDown)
            #endif
            slider.addAction(UIAction { [weak self, weak slider] _ in
                guard let slider else { return }
                set(Double(slider.value))
                #if DEBUG
                if let self { PopoverProbe.dragEnded(self) }
                #endif
            }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
            cardSliders.add(slider)
            cardRows[row.id] = (slider, percent)
            // The title's cap top 11 pt and the track 38.5 pt under the row's top.
            let v = UIView()
            header.translatesAutoresizingMaskIntoConstraints = false
            slider.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(header)
            v.addSubview(slider)
            let capTop = title.font.ascender - title.font.capHeight
            NSLayoutConstraint.activate([
                v.heightAnchor.constraint(equalToConstant: PopoverMetrics.sliderRowHeight),
                header.topAnchor.constraint(equalTo: v.topAnchor, constant: 11 - capTop),
                header.leadingAnchor.constraint(equalTo: v.leadingAnchor),
                header.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                slider.centerYAnchor.constraint(equalTo: v.topAnchor, constant: 38.5),
                slider.leadingAnchor.constraint(equalTo: v.leadingAnchor),
                slider.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            ])
            return v
        })
    }

    /// The type tile (pen types, eraser types): icon over a caption, the selected one on a
    /// lighter card with a blue, solid icon. `canvas` puts a Nib icon on the fixed box
    /// of the editor's old drawn glyphs (`NibIcon.glyph`); without it the icon is sized like an SF Symbol.
    func tile(symbol: String, title: String, id: String, selected: Bool, tint: UIColor? = nil, canvas: Bool = false,
              action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        // 20 pt icons over 11 pt captions.
        let icon = PopoverMetrics.tileIcon
        config.image = ChromeButton.icon(symbol, pointSize: icon, selected: selected, canvas: canvas)
        config.preferredSymbolConfigurationForImage = ChromeButton.symbolConfiguration(symbol, pointSize: icon)
        config.imagePlacement = .top
        config.imagePadding = 11.5
        var t = AttributedString(title)
        t.font = .systemFont(ofSize: PopoverMetrics.tileFont)
        config.attributedTitle = t
        config.baseForegroundColor = .label
        config.background.backgroundColor = selected ? EditorPalette.dynamic(Self.cardColor, light: .white) : .clear
        // The selected type tile's corner is 24 (112.5 x 96).
        config.background.cornerRadius = 24
        // Icon and caption centres 32 pt apart, 6 pt below the tile's centre.
        // 3.5 pt less above the 23.5 pt icon (it grew 3.5 tall), so the caption stays put.
        config.contentInsets = NSDirectionalEdgeInsets(top: 14.5, leading: 2, bottom: 8, trailing: 2)
        let b = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        b.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.imageColorTransformer = UIConfigurationColorTransformer { _ in tint ?? (selected ? NibPalette.accent : .label) }
            b.configuration = c
        }
        b.accessibilityIdentifier = id
        b.accessibilityValue = selected ? "1" : "0"
        if selected { b.accessibilityTraits.insert(.selected) }
        return b
    }

    /// The tiles sit on the popover itself, 20.5 pt in from its edges and about 9 pt
    /// apart; only the selected one has a card (white in light mode).
    func tileCard(_ tiles: [UIButton]) -> UIView {
        let row = UIStackView(arrangedSubviews: tiles)
        row.distribution = .fillEqually
        row.spacing = 9
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 4.5, bottom: 0, trailing: 4.5)
        return row
    }

    /// The round grey button left and right of a popover title (settings, Edit,
    /// dropper), as a bar button item.
    /// `canvas`: a Nib icon on the 17 pt box of the old drawn glyphs; otherwise sized like an SF Symbol.
    func roundBarItem(symbol: String?, title: String? = nil, id: String, label: String, canvas: Bool = false,
                      action: (() -> Void)?) -> UIBarButtonItem {
        var config = UIButton.Configuration.filled()
        if let symbol {
            config.image = canvas ? NibIcon.glyph(symbol, pointSize: 17) : NibIcon.image(symbol)
            if !NibIcon.isIcon(symbol) { config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(weight: .light) }
        }
        if let title {
            var t = AttributedString(title)
            t.font = .systemFont(ofSize: 17)
            config.attributedTitle = t
        }
        config.baseBackgroundColor = Self.pillColor
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: title == nil ? 8 : 14,
                                                       bottom: 8, trailing: title == nil ? 8 : 14)
        let b = UIButton(configuration: config, primaryAction: UIAction { _ in action?() })
        b.isEnabled = action != nil
        b.accessibilityIdentifier = id
        b.accessibilityLabel = label
        if action == nil { b.toolTip = "\(label): not available yet" }
        let item = UIBarButtonItem(customView: b)
        item.hidesSharedBackground = true
        return item
    }
}

/// In an iPad speed test, a tap outside closed Nib's popovers with
/// UIKit's fade (pen popover close 637 ms, with about 400 ms of test overhead); now they are gone at
/// once. UIKit still decides whether a popover goes (it asks
/// `presentationControllerShouldDismiss` several times per tap, and also without any tap, for example
/// for accessibility queries, so dismissing there would close popovers under a hover); once it really
/// dismisses (`presentationControllerWillDismiss`), view animations are off for that turn of the run
/// loop, so the popover is gone in the next frame instead of fading.
@MainActor
class PopoverInstantDismiss: NSObject, UIPopoverPresentationControllerDelegate {
    static let instant = PopoverInstantDismiss()

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        #if DEBUG
        OpenFrameProbe.run("dismiss", framesFrom: 0)
        #endif
        return true
    }

    func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        PopoverToggle.noteOutsideDismiss(presentationController)
        #if DEBUG
        // The old behaviour (UIKit's fade), for before and after numbers with the same probe.
        if ProcessInfo.processInfo.arguments.contains("-NibAnimatedDismiss") { return }
        #endif
        // Its picture fades out quickly over the page (`PopoverMotion.closeDuration`).
        PopoverMotion.closing(presentationController.presentedViewController)
        guard UIView.areAnimationsEnabled else { return }
        UIView.setAnimationsEnabled(false)
        DispatchQueue.main.async { UIView.setAnimationsEnabled(true) }
    }
}

/// A button that opens a popover closes it when tapped again. UIKit treats that
/// second tap as an outside tap: it dismisses the popover, and the tap can still reach the button,
/// which then opened the popover again. Each opener asks `closesInstead(from:)` first: when the
/// popover from that button is up, it closes it; when the same tap has just closed it, nothing opens.
@MainActor
enum PopoverToggle {
    private static weak var lastSource: UIView?
    private static var lastDismiss: CFTimeInterval = 0
    /// A tap is down and up well inside this; a new tap on the button after it opens the popover again.
    static let sameTap: CFTimeInterval = 0.5

    static func noteOutsideDismiss(_ controller: UIPresentationController) {
        guard let source = (controller as? UIPopoverPresentationController)?.sourceView else { return }
        lastSource = source
        lastDismiss = CACurrentMediaTime()
    }

    /// True when the caller must not open its popover from `source`: one from `source` (or from a
    /// view inside it) was up and is now closing, or this tap already closed it.
    static func closesInstead(from source: UIView) -> Bool {
        guard var vc = source.window?.rootViewController else { return false }
        while let next = vc.presentedViewController {
            if next.modalPresentationStyle == .popover,
               let anchor = next.popoverPresentationController?.sourceView, anchor.isDescendant(of: source) {
                if !next.isBeingDismissed {
                    PopoverMotion.closing(next)
                    vc.dismiss(animated: false)
                }
                lastSource = nil
                return true
            }
            vc = next
        }
        if let last = lastSource, last.isDescendant(of: source), CACurrentMediaTime() - lastDismiss < sameTap {
            lastSource = nil
            return true
        }
        return false
    }
}

extension UIViewController {
    /// A popover is presented over this controller (or is closing): its page canvas takes no touches.
    var hasPopoverUp: Bool {
        var vc = presentedViewController
        while let next = vc {
            if next.modalPresentationStyle == .popover { return true }
            vc = next.presentedViewController
        }
        return false
    }
}

#if DEBUG
/// What a slider drag did to its popover, read with the `popovers` debug verb.
/// `rebuilds`: pages rebuilt while on screen. `inPlace`: state changes a page showed without rebuilding.
/// `live`: preview images shown while a slider was under the finger. `moves`: slider changes (and lifts, checked
/// again 0.4 s later) where the popover was not where it was at touch down.
/// `-NibPopoverRebuilds` (DEBUG) brings back the old behaviour (rebuild on every change, no live preview, the
/// options bar rebuilt for a width or colour change), for the failing run of the same UI test.
@MainActor
enum PopoverProbe {
    static var rebuilds = 0
    static var inPlace = 0
    static var live = 0
    static var moves = 0
    /// The preview's key (tool, pen type, width, colour, engine style) as shown now.
    static var preview = ""
    static let oldBehaviour = ProcessInfo.processInfo.arguments.contains("-NibPopoverRebuilds")
    private static var start: CGRect?

    static func frame(_ page: UIViewController) -> CGRect? {
        guard let v = (page.navigationController ?? page).view, v.window != nil else { return nil }
        return v.convert(v.bounds, to: nil)
    }

    static func dragBegan(_ page: UIViewController) { start = frame(page) }

    static func dragMoved(_ page: UIViewController) {
        guard let a = start else { return }
        guard let b = frame(page) else { moves += 1; return }
        if abs(a.minX - b.minX) > 0.5 || abs(a.minY - b.minY) > 0.5 || abs(a.width - b.width) > 0.5
            || abs(a.height - b.height) > 0.5 { moves += 1 }
    }

    static func dragEnded(_ page: UIViewController) {
        dragMoved(page)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak page] in
            if let page { dragMoved(page) } else { moves += 1 }
            start = nil
        }
    }

    /// The width pill: width sliders whose knob grew into the pill (touch downs), the pill now on screen, and its last
    /// grown size with how far its bottom sits under the track's centre line, in points (`52x88+22`).
    static var pills = 0
    private static weak var pill: UIView?
    static var pillGeometry = ""

    static func pillShown(_ view: UIView, knob: CGPoint, count: Bool = true) {
        if count { pills += 1 }
        pill = view
        let f = view.frame
        pillGeometry = String(format: "%gx%g+%g", f.width, f.height, f.maxY - knob.y)
    }

    static var summary: String {
        "rebuilds=\(rebuilds);inPlace=\(inPlace);live=\(live);moves=\(moves);preview=\(preview)"
            + ";pills=\(pills);pillUp=\(pill?.window != nil ? 1 : 0);pill=\(pillGeometry)"
    }
}
#endif

/// Tool popovers stay popovers in compact widths too (Slide Over, iPhone), and close at once.
@MainActor
final class PopoverAdaptivity: PopoverInstantDismiss {
    static let shared = PopoverAdaptivity()
    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
}
