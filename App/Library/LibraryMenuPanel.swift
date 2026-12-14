import NibImportWording
import SwiftUI
import UIKit

/// The library's app menu (the top-right "..." in the Search capsule) as Nib's own panel with icons,
/// not the system menu. The editor More panel's component (`PanelController`, `PanelLook.nib`),
/// 270 pt wide (340 at the accessibility text sizes), hanging from `library.menu` without covering it:
/// - Settings (opens Settings at its root, as before), the import row (the importer's sheet, the page Settings
///   pushes) only while the library is empty, Trash Bin;
/// - About Nib.
/// Each row runs as the panel closes. A second tap on the button closes it. The ids are the old menu's (`menu.*`).
@MainActor
enum LibraryMenuPanel {
    static let width: CGFloat = 270

    #if DEBUG
    /// DEBUG `-NibSystemLibraryMenu`: the system menu as it was before the panel, for before and after
    /// runs from one build (`LibraryMenuPanelUITests` with `TEST_RUNNER_NIB_LIBRARY_MENU_OLD=1`).
    static let systemMenu = ProcessInfo.processInfo.arguments.contains("-NibSystemLibraryMenu")
    #else
    static let systemMenu = false
    #endif

    /// The import row is there only for an empty library: no notebook or other document
    /// anywhere in the library, once it has loaded. Folders alone and the Trash do not count. Settings keeps the
    /// importer either way. Decided when the panel opens; the rows never change while it is up.
    static func offersImport(_ store: LibraryStore) -> Bool {
        store.hasLoaded && !store.items.contains { !$0.isFolder }
    }

    /// At the accessibility text sizes the panel takes the editor panel's width, so long titles break less.
    static func page(_ menu: AppMenuActions, offersImport: Bool, largeText: Bool = false) -> PanelPage {
        var rows = [
            PanelRow(id: "settings", title: "Settings", image: NibIcon.image("sliders"),
                     accessory: .glyph(NibIcon.image("macwindow")), action: menu.settings,
                     accessibilityID: "menu.settings", accessibilityHint: "Opens a window"),
        ]
        if offersImport {
            rows.append(PanelRow(id: "import", title: ImportWording.importTitle, image: NibIcon.image("square.and.arrow.down"),
                                 action: menu.importLibrary, accessibilityID: "menu.import"))
        }
        rows.append(PanelRow(id: "trash", title: "Trash Bin", image: NibIcon.image("trash"), action: menu.trashBin,
                             accessibilityID: "menu.trash"))
        let about = PanelRow(id: "about", title: "About Betternotes", image: NibIcon.image("info.circle"), action: menu.about,
                             accessibilityID: "menu.about")
        // File conversion is in + New > Bring In (Convert a File...) and File > Convert, not here.
        var page = PanelPage.nib(title: "Menu", sections: [PanelSection(rows: rows), PanelSection(rows: [about])],
                                 width: largeText ? NibPanelMetrics.width : width)
        page.accessibilityLabel = "Menu"
        page.accessibilityID = "library.menu.panel"
        return page
    }

    /// The Mac (`PointerMenu`): the panel's rows, groups and icons as the app's menu at pointer size.
    static func pointerItems(_ menu: AppMenuActions, offersImport: Bool) -> [PointerMenuItem] {
        var first: [PointerMenuItem] = [.action("Settings", icon: "sliders", id: "menu.settings", menu.settings)]
        if offersImport {
            first.append(.action(ImportWording.importTitle, icon: "square.and.arrow.down", id: "menu.import", menu.importLibrary))
        }
        first.append(.action("Trash Bin", icon: "trash", id: "menu.trash", menu.trashBin))
        return PointerMenuItem.sections([(nil, first),
                                         (nil, [.action("About Betternotes", icon: "info.circle", id: "menu.about", menu.about)])])
    }

    /// The button's tap: opens the panel under `library.menu`, or closes it when it is up.
    static func toggle(_ menu: AppMenuActions, offersImport: Bool, near probe: UIView?) {
        guard let probe = probe as? LibraryMenuAnchor.ProbeView, let window = probe.window, let host = window.rootViewController,
              let button = button(near: probe) else { return }
        let anchor = LibraryMenuAnchorView.place(in: window, at: probe.restFrame ?? button.convert(button.bounds, to: window))
        if PopoverToggle.closesInstead(from: anchor) || PopoverToggle.closesInstead(from: button) { return }
        MenuPerf.tap("libraryMenu")
        let largeText = probe.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        var source: UIView = anchor
        #if DEBUG
        // `-NibLibraryMenuButtonAnchor`: hung from the button itself, as before the still anchor (before and after runs).
        if ProcessInfo.processInfo.arguments.contains("-NibLibraryMenuButtonAnchor") { source = button }
        #endif
        let style = probe.traitCollection.userInterfaceStyle
        let nav = PanelController.present(page(menu, offersImport: offersImport, largeText: largeText), from: source, in: host,
                                          style: style, arrowless: true)
        LibraryMenuBackdrop.show(under: nav, in: window, style: style)
        #if DEBUG
        LibraryMenuDrift.watch(nav)
        #else
        _ = nav
        #endif
    }

    /// The bar's `library.menu` button over the page `probe` sits in (each pushed folder has its own bar items). SwiftUI
    /// hosts the toolbar button as the custom view of a bar button item that carries the button's identifier.
    static func button(near probe: UIView) -> UIView? {
        var responder: UIResponder? = probe
        while let r = responder {
            if let vc = r as? UIViewController {
                let item = vc.navigationItem
                let items = item.trailingItemGroups.flatMap(\.barButtonItems) + (item.rightBarButtonItems ?? [])
                if let found = items.first(where: { $0.accessibilityIdentifier == "library.menu" }) {
                    let view = found.customView
                    if let view, view.window != nil { return view }
                }
            }
            responder = r.next
        }
        return probe.window?.nibTipDescendant("library.menu")
    }
}

/// What the panel hangs from: an invisible view in the window over the button's frame at rest. The SwiftUI glass button
/// grows and settles back for about 0.8 s after a tap, and a panel hung from the button itself followed it, moving up
/// and down by about 9 pt while it opened (seen in a recording). One per window, moved to the button on each open.
@MainActor
final class LibraryMenuAnchorView: UIView {
    static func place(in window: UIWindow, at frame: CGRect) -> LibraryMenuAnchorView {
        let view = window.subviews.compactMap { $0 as? LibraryMenuAnchorView }.first ?? {
            let v = LibraryMenuAnchorView()
            v.isUserInteractionEnabled = false
            v.isAccessibilityElement = false
            window.addSubview(v)
            return v
        }()
        view.frame = frame
        return view
    }
}

/// The veil over the library while the menu is up, so the panel does not look as if it sits on the
/// buttons below. The panel hangs from the bar's button, and the header row under
/// the bar (filter, + New, view options) sits inside its height on every width, so it cannot clear that row without
/// floating away from its button. It covers the row like a proper popover instead: the page behind it dims, so the
/// controls read as behind the panel, not under it by accident.
/// A window subview under the popover's container (UIKit adds the container above it), taking no touches: an outside
/// tap still reaches the popover's own dismiss view. It fades in with the panel and out with its closing picture
/// (`PopoverMotion`), when the container leaves the window. DEBUG `-NibLibraryMenuNoBackdrop`: the panel without it,
/// for before and after runs from one build (`LibraryMenuPanelUITests` with `TEST_RUNNER_NIB_LIBRARY_MENU_NO_BACKDROP=1`).
@MainActor
final class LibraryMenuBackdrop: UIView {
    /// Black at 18 % on the light page, 45 % on the dark one (the dark page is near black already).
    static let light: CGFloat = 0.18
    static let dark: CGFloat = 0.45

    static func show(under nav: UIViewController, in window: UIWindow, style: UIUserInterfaceStyle) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NibLibraryMenuNoBackdrop") { return }
        #endif
        window.subviews.compactMap { $0 as? LibraryMenuBackdrop }.forEach { $0.removeFromSuperview() }
        let view = LibraryMenuBackdrop(frame: window.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.isUserInteractionEnabled = false
        view.backgroundColor = UIColor.black.withAlphaComponent(style == .dark ? dark : light)
        #if DEBUG
        // Found by the UI tests (`testHeaderControlsClearOrUnderBackdrop`); never a VoiceOver stop in Release.
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "library.menu.backdrop"
        #else
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        #endif
        view.alpha = 0
        window.addSubview(view)
        NibMotion.animate(UIAccessibility.isReduceMotionEnabled ? PopoverMotion.closeDuration : PopoverMotion.openDuration) { view.alpha = 1 }
        view.follow(nav, turns: 0)
    }

    /// Waits a few turns of the run loop for the popover's container (UIKit adds it after `present` returns), keeps the
    /// veil under it and leaves a watcher in it that fades the veil out when the container goes.
    private func follow(_ nav: UIViewController, turns: Int) {
        guard let window else { return }
        if let container = nav.presentationController?.containerView, container.window === window {
            var top: UIView = container
            while let parent = top.superview, parent !== window { top = parent }
            if top.superview === window { window.insertSubview(self, belowSubview: top) }
            let watch = Watch(frame: .zero)
            watch.isUserInteractionEnabled = false
            watch.isAccessibilityElement = false
            watch.backdrop = self
            container.addSubview(watch)
            return
        }
        guard turns < 10, !nav.isBeingDismissed else { fadeOut(); return }
        DispatchQueue.main.async { [weak self, weak nav] in
            guard let self else { return }
            guard let nav else { self.fadeOut(); return }
            self.follow(nav, turns: turns + 1)
        }
    }

    func fadeOut() {
        guard superview != nil, !isFading else { return }
        isFading = true
        isUserInteractionEnabled = false
        NibMotion.animate(PopoverMotion.closeDuration) {
            self.alpha = 0
        } completion: { _ in
            self.removeFromSuperview()
        }
    }

    private var isFading = false

    /// Sits in the popover's container; the container leaving the window (the panel closed) fades the veil out.
    private final class Watch: UIView {
        weak var backdrop: LibraryMenuBackdrop?
        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil { backdrop?.fadeOut() }
        }
    }
}

/// Holds the probe view of one library page (the anchor search starts from it).
@MainActor
final class LibraryMenuProbe {
    weak var view: UIView?
}

/// An invisible view behind the library page: where `LibraryMenuPanel` starts its search for the bar button (the
/// SwiftUI toolbar button has no view of its own to hand over). With `-NibOpenProbe` (DEBUG) a touch down on the
/// button starts `OpenFrameProbe` labelled `libraryMenu`, for the system menu and the panel alike, and the probe view
/// reports the times as `debug.libraryMenuProbe`'s value.
struct LibraryMenuAnchor: UIViewRepresentable {
    let probe: LibraryMenuProbe

    func makeUIView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        probe.view = view
    }

    final class ProbeView: UIView {
        /// The menu button's frame in the window, taken when the page lays out (the bar at rest, never mid-tap).
        private(set) var restFrame: CGRect?

        override func layoutSubviews() {
            super.layoutSubviews()
            // After this pass, when the bar has its items.
            DispatchQueue.main.async { [weak self] in self?.noteRestFrame() }
        }

        private func noteRestFrame() {
            guard let window, let button = LibraryMenuPanel.button(near: self) else { return }
            let frame = button.convert(button.bounds, to: window)
            restFrame = frame
            // A panel that is up follows a rotation or a resize.
            window.subviews.compactMap { $0 as? LibraryMenuAnchorView }.first?.frame = frame
        }

        #if DEBUG
        private var touchWatch: LibraryMenuTouchWatch?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard OpenFrameProbe.isOn, let window, touchWatch == nil else { return }
            let watch = LibraryMenuTouchWatch(probe: self)
            window.addGestureRecognizer(watch)
            touchWatch = watch
            isAccessibilityElement = true
            accessibilityIdentifier = "debug.libraryMenuProbe"
        }

        override var accessibilityValue: String? {
            get { (OpenFrameProbe.results["libraryMenu"] ?? []).joined(separator: ",") }
            set {}
        }
        #endif
    }
}

#if DEBUG
/// `-NibOpenProbe`: a touch down on `library.menu` starts the frame probe (never takes part in the touch).
final class LibraryMenuTouchWatch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var probe: UIView?

    init(probe: UIView) {
        self.probe = probe
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        defer { state = .failed }
        guard let probe, probe.window != nil, let window = view, let touch = touches.first,
              let button = LibraryMenuPanel.button(near: probe) else { return }
        if button.convert(button.bounds, to: window).contains(touch.location(in: window)) {
            // The system menu fades in over many frames, each under the probe's 0.3 percent: time it from the first frame.
            OpenFrameProbe.run("libraryMenu", framesFrom: 100_000, fromStart: LibraryMenuPanel.systemMenu)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif

#if DEBUG
/// DEBUG `-NibPanelDrift`: how far the panel's top edge moves while it opens. From 0.2 s after the present (the open
/// spring is 0.15 s) to 1.2 s, the top edge in the window is read every frame; the spread (max minus min, pt) becomes
/// the panel's accessibility value as `drift=<pt>` (`LibraryMenuPanelUITests.testPanelTopStaysStillWhileOpening`).
@MainActor
final class LibraryMenuDrift: NSObject {
    private static var current: LibraryMenuDrift?
    private weak var nav: UIViewController?
    private var link: CADisplayLink?
    private let start = CACurrentMediaTime()
    private var tops: [CGFloat] = []

    static func watch(_ nav: UIViewController) {
        guard ProcessInfo.processInfo.arguments.contains("-NibPanelDrift") else { return }
        current?.link?.invalidate()
        let d = LibraryMenuDrift()
        d.nav = nav
        let link = CADisplayLink(target: d, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        d.link = link
        current = d
    }

    @objc private func tick() {
        let t = CACurrentMediaTime() - start
        guard let view = nav?.viewIfLoaded, view.window != nil else { return }
        if t >= 0.2 { tops.append(view.convert(view.bounds, to: nil).minY) }
        guard t >= 1.2 else { return }
        link?.invalidate()
        let spread = (tops.max() ?? 0) - (tops.min() ?? 0)
        view.accessibilityValue = String(format: "drift=%.1f", spread)
        Self.current = nil
    }
}
#endif
