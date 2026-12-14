import UIKit
import NibEditing

/// Where the sidebar sits (Settings > Document Editing > Sidebar, More > Sidebar: Left or Right)
/// and its form (`...` > Show As > Sidebar or Window).
///
/// The core layout pins the sidebar's leading edge to the view (`sidebarLeading`) and the pages'
/// leading edge to the sidebar's trailing edge. This file keeps that set for the docked left
/// sidebar and swaps in its own constraints for the right side and the window form, so the core file
/// needs no change.
extension EditorViewController {
    private static let windowKey = "NibSidebarWindow"

    /// iPhone: the list always comes in from the leading edge, as a full-width cover (never a window, never right).
    var sidebarOnRight: Bool { !PhoneLayout.isOn && EditorPreferences.current.sidebarPosition == .right }
    var sidebarWindowed: Bool { !PhoneLayout.isOn && UserDefaults.standard.bool(forKey: Self.windowKey) }

    /// Called once from `installPageFeatures`.
    func installSidebarLayout() {
        let core = view.constraints.filter { c in
            (c.firstItem === stack && c.firstAttribute == .leading && c.secondItem === sidebar && c.secondAttribute == .trailing)
                || (c.firstItem === stack && c.firstAttribute == .trailing && c.secondItem === view && c.secondAttribute == .trailing)
        }
        let layout = SidebarLayoutState(
            core: core + [sidebarLeading],
            right: [sidebar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    stack.leadingAnchor.constraint(equalTo: view.leadingAnchor)],
            dockedRight: stack.trailingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            windowLeft: stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            windowRight: stack.trailingAnchor.constraint(equalTo: view.trailingAnchor))
        pageFeatures.sidebarLayout = layout
        pageFeatures.preferencesObserver = NotificationCenter.default.addObserver(
            forName: EditorPreferences.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applySidebarLayout(animated: true)
                self?.applyScrollDirection()
            }
        }
        applySidebarLayout(animated: false)
        applyScrollDirection()
    }

    /// Settings > Document Editing > Scrolling Direction, or More > Scrolling Direction.
    func applyScrollDirection() {
        let horizontal = EditorPreferences.current.scrollDirection == .horizontal
        guard stack.isHorizontal != horizontal else { return }
        stack.isHorizontal = horizontal
        sidebar.updateCurrent()
        refresh()
    }

    /// `...` > Show As. Remembered on the device.
    func sidebarShowAs(window: Bool) {
        UserDefaults.standard.set(window, forKey: Self.windowKey)
        applySidebarLayout(animated: true)
    }

    /// Puts the column where the settings say, shown or hidden.
    func applySidebarLayout(animated: Bool) {
        guard let l = pageFeatures.sidebarLayout else { return }
        let right = sidebarOnRight, windowed = sidebarWindowed
        let phone = PhoneLayout.isOn
        let width = phone ? max(view.bounds.width, PagesSidebar.width) : PagesSidebar.width
        let inset = PagesSidebar.windowInset
        sidebar.isWindowed = windowed
        sidebar.dividerOnLeft = right
        view.layoutIfNeeded()
        // The undo capsule floats at the page area's top corner; a window on the same side
        // starts 8 pt under it.
        let capsule = undoCapsule.frame
        let sameSide = !undoCapsule.isHidden && (capsule.midX < view.bounds.midX) != right
        sidebar.windowTopInset = sameSide
            ? max(PagesSidebar.windowInset, capsule.maxY - sidebar.frame.minY + 8) : PagesSidebar.windowInset
        // Deactivate first so the two sets never conflict.
        NSLayoutConstraint.deactivate(l.core + l.right + [l.dockedRight, l.windowLeft, l.windowRight])
        if right {
            l.right[0].constant = isSidebarShown ? (windowed ? -inset : 0) : width
            NSLayoutConstraint.activate(l.right + [windowed ? l.windowRight : l.dockedRight])
        } else {
            sidebarLeading.constant = isSidebarShown ? (windowed ? inset : 0) : -width
            if windowed || phone {
                // iPhone: the list covers the pages; they keep the whole width under it and do not move.
                // The core's trailing edge stays; only the pages' leading edge leaves the sidebar.
                NSLayoutConstraint.activate([sidebarLeading, l.windowLeft] + l.core.filter { $0.firstAttribute == .trailing })
            } else {
                NSLayoutConstraint.activate(l.core)
            }
        }
        guard animated else { return view.layoutIfNeeded() }
        NibMotion.animate(NibMotion.sidebar) { self.view.layoutIfNeeded() }
    }
}

/// The constraints `applySidebarLayout` switches between.
final class SidebarLayoutState {
    let core: [NSLayoutConstraint]
    let right: [NSLayoutConstraint]
    let dockedRight: NSLayoutConstraint
    let windowLeft: NSLayoutConstraint
    let windowRight: NSLayoutConstraint

    init(core: [NSLayoutConstraint], right: [NSLayoutConstraint], dockedRight: NSLayoutConstraint,
         windowLeft: NSLayoutConstraint, windowRight: NSLayoutConstraint) {
        self.core = core
        self.right = right
        self.dockedRight = dockedRight
        self.windowLeft = windowLeft
        self.windowRight = windowRight
    }
}
