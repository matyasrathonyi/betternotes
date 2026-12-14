import SwiftUI
import UIKit
import NibEditing

/// Opens `PointerMenu`s from the mouse, one per window: a press on a menu button opens its menu at once (macOS opens
/// menus on mouse down) and the same press keeps going in the menu (drag to a row, release picks it); a right-click
/// or Control-click on a view with a context menu opens it at the pointer. Every other press fails here at once and
/// goes on as before (other recognizers wait for that, which is immediate).
///
/// Menu sources, looked up from the pressed view outwards:
/// - a view with `pointerMenuItems` (UIKit) or a `PointerMenuMarker` (SwiftUI's `.pointerMenu` and
///   `.pointerContextMenu`) under the pointer;
/// - in a view tree that opted in with `adoptsSystemMenus`: a `UIButton` whose system menu opens on a click
///   (`showsMenuAsPrimaryAction`), and a system context menu made with `UIContextMenuConfiguration.nib(...)`, drawn as
///   the app's menu. Other system menus there stay the system's.
@MainActor
final class PointerMenuTracker: UIGestureRecognizer {
    private var start: CGPoint = .zero
    private var startTime: TimeInterval = 0
    private var travelled: CGFloat = 0
    private weak var overlay: PointerMenuOverlay?

    /// Puts a tracker on every window of the app as it appears (Mac only, unless `-NibMacNativeMenus YES`).
    static func installEverywhere() {
        guard PointerMenu.isOn else { return }
        let install: (Notification) -> Void = { note in
            MainActor.assumeIsolated {
                if let window = note.object as? UIWindow { install(on: window) }
            }
        }
        NotificationCenter.default.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main, using: install)
        NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main, using: install)
    }

    static func install(on window: UIWindow) {
        guard PointerMenu.isOn, !(window.gestureRecognizers ?? []).contains(where: { $0 is PointerMenuTracker }) else { return }
        let tracker = PointerMenuTracker(target: nil, action: nil)
        tracker.cancelsTouchesInView = true
        tracker.delaysTouchesBegan = true
        tracker.delaysTouchesEnded = false
        window.addGestureRecognizer(tracker)
        // The right button never reaches a recognizer on the Mac; it reaches context menu interactions only. The
        // window's own interaction answers where no view has one (`WindowContextMenu`), and a view's `.nib(...)`
        // configuration opens the app's menu itself.
        window.addInteraction(UIContextMenuInteraction(delegate: WindowContextMenu.shared))
    }

    // Every other recognizer waits for this one to fail, which it does at once unless a menu opens.
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        !(other is PointerMenuTracker)
    }
    override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, let touch = touches.first, let window = view as? UIWindow, PointerMenuOverlay.current == nil,
              let hitView = touch.view else { state = .failed; return }
        let point = touch.location(in: window)
        let secondary = event.buttonMask.contains(.secondary) || event.modifierFlags.contains(.control)
        let opened: PointerMenuOverlay?
        if secondary {
            opened = Self.openContextMenu(from: hitView, at: point, in: window)
        } else if event.buttonMask.isEmpty || event.buttonMask == .primary {
            opened = Self.openButtonMenu(from: hitView, at: point, in: window)
        } else {
            opened = nil
        }
        guard let opened else { state = .failed; return }
        overlay = opened
        start = point
        startTime = touch.timestamp
        travelled = 0
        // A context menu opens on the press and stays open; the release only picks after a drag.
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, let overlay, let window = view else { return }
        let p = touch.location(in: window)
        travelled = max(travelled, hypot(p.x - start.x, p.y - start.y))
        overlay.track(p)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, let overlay, let window = view else { state = .ended; return }
        let p = touch.location(in: window)
        overlay.release(at: p, travelled: max(travelled, hypot(p.x - start.x, p.y - start.y)), held: touch.timestamp - startTime)
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }

    override func reset() {
        super.reset()
        overlay = nil
        travelled = 0
    }

    // MARK: Sources

    private static func openButtonMenu(from hitView: UIView, at point: CGPoint, in window: UIWindow) -> PointerMenuOverlay? {
        if let marker = PointerMenuMarker.find(at: point, in: window, hitView: hitView, context: false),
           let items = marker.primary?(), !items.isEmpty {
            return marker.present(items)
        }
        var v: UIView? = hitView
        while let view = v, view !== window {
            if let provider = view.pointerMenuItems, let items = provider(), !items.isEmpty {
                return PointerMenu.present(items, from: view, identifier: view.accessibilityIdentifier.map { $0 + ".menu" })
            }
            if let button = view as? UIButton, button.showsMenuAsPrimaryAction, button.isEnabled, let menu = button.menu,
               button.nibAdoptsSystemMenus {
                let items = PointerMenuItem.items(from: menu)
                guard !items.isEmpty else { return nil }
                return PointerMenu.present(items, from: button, identifier: button.accessibilityIdentifier.map { $0 + ".menu" })
            }
            v = view.superview
        }
        return nil
    }

    static func openContextMenu(from hitView: UIView, at point: CGPoint, in window: UIWindow) -> PointerMenuOverlay? {
        if let marker = PointerMenuMarker.find(at: point, in: window, hitView: hitView, context: true),
           let items = marker.context?(), !items.isEmpty {
            return PointerMenu.present(items, at: point, in: window, identifier: marker.identifier.map { $0 + ".context" })
        }
        var v: UIView? = hitView
        while let view = v, view !== window {
            if let provider = view.pointerContextMenuItems {
                guard let items = provider(window.convert(point, to: view)), !items.isEmpty else { return nil }
                return PointerMenu.present(items, at: point, in: window, identifier: view.accessibilityIdentifier.map { $0 + ".context" })
            }
            if hitView.nibAdoptsSystemMenus, let asked = systemContextMenu(of: view, at: window.convert(point, to: view)) {
                // The view has a system context menu: shown as the app's, or none here (nil).
                guard let menu = asked else { return nil }
                let items = PointerMenuItem.items(from: menu)
                guard !items.isEmpty else { return nil }
                return PointerMenu.present(items, at: point, in: window, identifier: view.accessibilityIdentifier.map { $0 + ".context" })
            }
            v = view.superview
        }
        return nil
    }
}

// MARK: - UIKit sources

private nonisolated(unsafe) var menuItemsKey: UInt8 = 0
private nonisolated(unsafe) var contextItemsKey: UInt8 = 0
private nonisolated(unsafe) var adoptsKey: UInt8 = 0

private final class Box<T>: NSObject {
    let value: T
    init(_ value: T) { self.value = value }
}

extension UIView {
    /// A click on this view opens these rows as the app's menu (`PointerMenu`), Mac only.
    var pointerMenuItems: (() -> [PointerMenuItem]?)? {
        get { (objc_getAssociatedObject(self, &menuItemsKey) as? Box<() -> [PointerMenuItem]?>)?.value }
        set { objc_setAssociatedObject(self, &menuItemsKey, newValue.map { Box($0) }, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// A right-click or Control-click on this view opens these rows at the pointer (the point is in this view);
    /// nil rows: no menu there.
    var pointerContextMenuItems: ((CGPoint) -> [PointerMenuItem]?)? {
        get { (objc_getAssociatedObject(self, &contextItemsKey) as? Box<(CGPoint) -> [PointerMenuItem]?>)?.value }
        set { objc_setAssociatedObject(self, &contextItemsKey, newValue.map { Box($0) }, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// System menus in this view tree show as the app's menu instead: a button's menu that opens on a click, and a
    /// context menu made with `UIContextMenuConfiguration.nib(...)` (right-click or Control-click).
    var adoptsSystemMenus: Bool {
        get { (objc_getAssociatedObject(self, &adoptsKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &adoptsKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    var nibAdoptsSystemMenus: Bool {
        var v: UIView? = self
        while let view = v {
            if view.adoptsSystemMenus { return true }
            v = view.superview
        }
        return false
    }
}

// MARK: - SwiftUI sources

/// An invisible view behind a SwiftUI control that marks where its menu opens from. It takes no touches; the window's
/// `PointerMenuTracker` finds it under the pointer.
@MainActor
final class PointerMenuMarker: UIView {
    var primary: (() -> [PointerMenuItem])?
    var context: (() -> [PointerMenuItem])?
    var identifier: String?

    private static let all = NSHashTable<PointerMenuMarker>.weakObjects()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        Self.all.add(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Opens `items` under this marker (a click or VoiceOver's activate on its control).
    @discardableResult
    func present(_ items: [PointerMenuItem]) -> PointerMenuOverlay? {
        PointerMenu.present(items, from: self, identifier: identifier.map { $0 + ".menu" })
    }

    func presentPrimary() {
        guard let items = primary?(), !items.isEmpty else { return }
        present(items)
    }

    #if DEBUG
    /// `MacProbe`'s `openmenu:<id>` / `contextmenu:<id>`: opens the menu of the visible marker or UIKit view with
    /// that identifier in the key window.
    static func debugOpen(_ id: String, context: Bool) -> String {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else {
            return "openmenu: no key window"
        }
        if let marker = all.allObjects.first(where: {
            $0.window === window && $0.identifier == id && $0.isVisibleInWindow && (context ? $0.context != nil : $0.primary != nil)
        }) {
            if context, let items = marker.context?() {
                let f = marker.convert(marker.bounds, to: window)
                PointerMenu.present(items, at: CGPoint(x: f.midX, y: f.midY), in: window, identifier: id + ".context")
            } else {
                marker.presentPrimary()
            }
            return "openmenu \(id) \(PointerMenu.current != nil)"
        }
        func find(_ v: UIView) -> UIView? {
            if v.accessibilityIdentifier == id, !v.isHidden { return v }
            for s in v.subviews { if let hit = find(s) { return hit } }
            return nil
        }
        guard let view = find(window) else { return "openmenu \(id): not found" }
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        if context {
            var v: UIView? = view
            while let cur = v {
                if let p = cur.pointerContextMenuItems, let items = p(view.convert(center, to: cur)) {
                    PointerMenu.present(items, at: center, in: view)
                    break
                }
                if view.nibAdoptsSystemMenus, let asked = PointerMenuTracker.systemContextMenu(of: cur, at: view.convert(center, to: cur)) {
                    if let menu = asked { PointerMenu.present(PointerMenuItem.items(from: menu), at: center, in: view) }
                    break
                }
                v = cur.superview
            }
        } else if let button = view as? UIButton, let menu = button.menu {
            PointerMenu.present(PointerMenuItem.items(from: menu), from: button, identifier: id + ".menu")
        } else if let p = view.pointerMenuItems, let items = p() {
            PointerMenu.present(items, from: view, identifier: id + ".menu")
        } else {
            // A SwiftUI toolbar button: its control runs `PointerMenuHandle.open()`.
            func control(_ v: UIView) -> UIControl? {
                if let c = v as? UIControl { return c }
                for s in v.subviews { if let c = control(s) { return c } }
                return nil
            }
            control(view)?.sendActions(for: .touchUpInside)
            if PointerMenu.current == nil { control(view)?.sendActions(for: .primaryActionTriggered) }
        }
        return "openmenu \(id) \(PointerMenu.current != nil)"
    }
    #endif

    /// The smallest visible marker under `point` with a menu of that kind, in the view tree that was pressed (a
    /// marker under a sheet or behind another hosting view does not count).
    static func find(at point: CGPoint, in window: UIWindow, hitView: UIView, context: Bool) -> PointerMenuMarker? {
        var best: (PointerMenuMarker, CGFloat)?
        for marker in all.allObjects where marker.window === window && (context ? marker.context != nil : marker.primary != nil) {
            guard marker.isVisibleInWindow, marker.isDescendant(of: hitView) || hitView.isDescendant(of: marker.hostRoot) else { continue }
            let frame = marker.convert(marker.bounds, to: window)
            guard frame.contains(point), marker.clipRect(in: window).contains(point) else { continue }
            let area = frame.width * frame.height
            if best == nil || area < best!.1 { best = (marker, area) }
        }
        return best?.0
    }

    /// The nearest hosting view above (SwiftUI's), else the window.
    private var hostRoot: UIView {
        var v = superview
        while let view = v {
            if String(describing: type(of: view)).contains("Hosting") { return view }
            v = view.superview
        }
        return window ?? self
    }

    fileprivate var isVisibleInWindow: Bool {
        var v: UIView? = self
        while let view = v {
            if view.isHidden || view.alpha < 0.01 { return false }
            v = view.superview
        }
        return true
    }

    /// The part of the window this marker shows through (clipped by scroll views and clipping ancestors).
    private func clipRect(in window: UIWindow) -> CGRect {
        var rect = window.bounds
        var v = superview
        while let view = v, view !== window {
            if view.clipsToBounds { rect = rect.intersection(view.convert(view.bounds, to: window)) }
            v = view.superview
        }
        return rect
    }
}

private struct PointerMenuMarkerView: UIViewRepresentable {
    var identifier: String?
    var primary: (() -> [PointerMenuItem])?
    var context: (() -> [PointerMenuItem])?
    var handle: PointerMenuHandle?

    func makeUIView(context: Context) -> PointerMenuMarker { PointerMenuMarker() }

    func updateUIView(_ marker: PointerMenuMarker, context ctx: Context) {
        marker.identifier = identifier
        marker.primary = primary
        marker.context = context
        handle?.marker = marker
    }
}

/// Lets a SwiftUI control open its menu from code (a keyboard press or VoiceOver's activate on the control).
@MainActor
final class PointerMenuHandle {
    fileprivate weak var marker: PointerMenuMarker?
    fileprivate var id: String?
    fileprivate var items: (() -> [PointerMenuItem])?

    func open() {
        if let marker, marker.window != nil { return marker.presentPrimary() }
        // A toolbar item: SwiftUI makes it a bar button and drops the marker behind it. Its view carries the id. A
        // sheet's bar is on the Mac in a window of its own that no scene lists; the
        // presented controllers lead to it. Front-most first: the presented windows, then the key window.
        guard let id, let items else { return }
        var windows: [UIWindow] = []
        let listed = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .filter { !$0.isHidden }.sorted { $0.isKeyWindow && !$1.isKeyWindow }
        for w in listed {
            var shown: [UIWindow] = []
            var vc = w.rootViewController
            while let p = vc?.presentedViewController {
                if let pw = p.viewIfLoaded?.window, pw !== w { shown.insert(pw, at: 0) }
                vc = p
            }
            for x in shown + [w] where !windows.contains(where: { $0 === x }) { windows.append(x) }
        }
        func find(_ v: UIView) -> UIView? {
            if v.accessibilityIdentifier == id, !v.isHidden, v.window != nil { return v }
            for s in v.subviews.reversed() { if let hit = find(s) { return hit } }
            return nil
        }
        guard let source = windows.lazy.compactMap({ find($0) }).first else { return }
        PointerMenu.present(items(), from: source, identifier: id + ".menu")
    }
}

extension View {
    /// The Mac: a click (mouse down) on this view opens `items` as the app's menu under it; press, drag and release
    /// picks a row. Use on a `Button` whose action calls `handle.open()`, so the keyboard and VoiceOver open it too.
    func pointerMenu(id: String? = nil, handle: PointerMenuHandle? = nil,
                     _ items: @escaping () -> [PointerMenuItem]) -> some View {
        background(PointerMenuMarkerView(identifier: id, primary: items, handle: handle))
    }

    /// The Mac: a right-click or Control-click on this view opens `items` at the pointer.
    func pointerContextMenu(id: String? = nil, _ items: @escaping () -> [PointerMenuItem]) -> some View {
        background(PointerMenuMarkerView(identifier: id, context: items))
    }
}

/// A SwiftUI button that opens the app's menu (`PointerMenu`): on mouse down, or on Return, Space or VoiceOver's
/// activate.
struct PointerMenuButton<Label: View>: View {
    var id: String?
    let items: () -> [PointerMenuItem]
    @ViewBuilder let label: () -> Label
    @State private var handle = PointerMenuHandle()

    init(id: String? = nil, items: @escaping () -> [PointerMenuItem], @ViewBuilder label: @escaping () -> Label) {
        self.id = id
        self.items = items
        self.label = label
    }

    var body: some View {
        handle.id = id
        handle.items = items
        return Button { handle.open() } label: { label() }
            .pointerMenu(id: id, handle: handle, items)
    }
}

// MARK: - System context menus read as the app's

private nonisolated(unsafe) var configurationKey: UInt8 = 0

extension UIContextMenuConfiguration {
    /// `UIContextMenuConfiguration(identifier:previewProvider:actionProvider:)` whose menu the app's own Mac menus can
    /// also read (`PointerMenuTracker`, in a view tree with `adoptsSystemMenus`); the system gets the same configuration.
    ///
    /// On the Mac (`PointerMenu.isOn`) a right-click asks for this configuration: the app's menu opens at `point` in
    /// `view` (the interaction's location) and the system gets an empty menu, which it does not show (nil would hand
    /// the click to the next interaction, a text view's own text menu). Reading the menu
    /// (`PointerMenuTracker.systemContextMenu`) gets it as before.
    static func nib(from view: UIView?, at point: CGPoint, identifier: NSCopying? = nil,
                    previewProvider: UIContextMenuContentPreviewProvider? = nil,
                    actionProvider: UIContextMenuActionProvider?) -> UIContextMenuConfiguration {
        if PointerMenu.isOn, !PointerMenuTracker.reading {
            if PointerMenuOverlay.current == nil, let view, let window = view.window, let menu = actionProvider?([]) {
                let items = PointerMenuItem.items(from: menu)
                if !items.isEmpty { PointerMenu.present(items, at: view.convert(point, to: window), in: window) }
            }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in UIMenu(children: []) }
        }
        let c = UIContextMenuConfiguration(identifier: identifier, previewProvider: previewProvider, actionProvider: actionProvider)
        if let actionProvider {
            objc_setAssociatedObject(c, &configurationKey, Box(actionProvider), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        return c
    }

    /// The menu now, when made with `nib(...)`.
    var nibMenu: UIMenu? {
        (objc_getAssociatedObject(self, &configurationKey) as? Box<UIContextMenuActionProvider>)?.value([])
    }
}

extension PointerMenuTracker {
    /// True while the app reads a view's system context menu (its `.nib(...)` configuration hands the menu over).
    static var reading = false

    /// The system context menu `view` would show at `point` (in `view`), asked the way UIKit asks: a collection or
    /// table view's delegate for the item under the point, else the view's own context menu interaction.
    static func systemContextMenu(of view: UIView, at point: CGPoint) -> UIMenu?? {
        reading = true
        defer { reading = false }
        if let cv = view as? UICollectionView, let delegate = cv.delegate {
            guard let ip = cv.indexPathForItem(at: point) else { return .some(nil) }
            if delegate.responds(to: #selector(UICollectionViewDelegate.collectionView(_:contextMenuConfigurationForItemsAt:point:))) {
                return .some(delegate.collectionView?(cv, contextMenuConfigurationForItemsAt: [ip], point: point)?.nibMenu)
            }
            if delegate.responds(to: #selector(UICollectionViewDelegate.collectionView(_:contextMenuConfigurationForItemAt:point:))) {
                return .some(delegate.collectionView?(cv, contextMenuConfigurationForItemAt: ip, point: point)?.nibMenu)
            }
        }
        if let tv = view as? UITableView, let delegate = tv.delegate,
           delegate.responds(to: #selector(UITableViewDelegate.tableView(_:contextMenuConfigurationForRowAt:point:))) {
            guard let ip = tv.indexPathForRow(at: point) else { return .some(nil) }
            return .some(delegate.tableView?(tv, contextMenuConfigurationForRowAt: ip, point: point)?.nibMenu)
        }
        // A button whose menu opens on a right-click (or a long press on the iPad): that menu.
        if let button = view as? UIButton, let menu = button.menu, button.isContextMenuInteractionEnabled {
            return .some(menu)
        }
        // A configuration not made with `nib(...)` gives nil here: the tracker lets the system show its menu.
        // The app's own interaction, not UIKit's (a text view carries one of its own for the text menu).
        let uikit = Bundle(for: UIView.self)
        for case let interaction as UIContextMenuInteraction in view.interactions {
            guard let delegate = interaction.delegate, Bundle(for: type(of: delegate)) !== uikit else { continue }
            return .some(delegate.contextMenuInteraction(interaction, configurationForMenuAtLocation: point)?.nibMenu)
        }
        return nil
    }
}

extension View {
    /// The right-click menu: the app's own on the Mac (`PointerMenu`), the system's `contextMenu` elsewhere (and with
    /// `-NibMacNativeMenus YES`).
    @ViewBuilder
    func appContextMenu<M: View>(id: String? = nil, pointer: @escaping () -> [PointerMenuItem],
                                 @ViewBuilder system: () -> M) -> some View {
        if PointerMenu.isOn {
            pointerContextMenu(id: id, pointer)
        } else {
            contextMenu(menuItems: system)
        }
    }
}


/// The window's own context menu interaction (`PointerMenuTracker.install`): a right-click where no view has a system
/// context menu of its own opens the app's (a `.pointerContextMenu` marker, `pointerContextMenuItems`) and the system
/// shows nothing.
@MainActor
final class WindowContextMenu: NSObject, UIContextMenuInteractionDelegate {
    static let shared = WindowContextMenu()

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard PointerMenuOverlay.current == nil, let window = interaction.view as? UIWindow,
              let hit = window.hitTest(location, with: nil) else { return nil }
        _ = PointerMenuTracker.openContextMenu(from: hit, at: location, in: window)
        return nil
    }
}
