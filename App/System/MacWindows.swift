import SwiftUI
import UIKit

/// Mac windows (library and document windows; Settings has its own, `SettingsWindow`):
/// - each window comes back where it was: macOS closes an app's windows at quit unless the person turned that off,
///   so the frame of the window last moved or resized is kept (as AppKit's frame autosave) and the first window of
///   a launch takes it; a window the system restores keeps its own frame;
/// - a minimum size at which the library and every editor still lay out;
/// - the window's title (the Window menu, Mission Control) names what the window shows: the open document, else the
///   library page; its title bar strip is hidden (`MacTitleBar`).
/// The iPad and iPhone are unchanged.
@MainActor
enum MacWindows {
    static var isOn: Bool {
        #if targetEnvironment(macCatalyst)
        InputStyleMode.isPointerFirst
        #else
        false
        #endif
    }

    /// The smallest window at which the library and every editor still lay out, in Mac points (window frames):
    /// checked at 700 x 500 on the library, a notebook with its pages sidebar, a whiteboard and a text document with
    /// its format bar. DEBUG: `-NibMacMinimumSize <w>x<h>` tries another.
    static let minimumSize: CGSize = {
        #if DEBUG
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-NibMacMinimumSize"),
           i + 1 < ProcessInfo.processInfo.arguments.count {
            let v = ProcessInfo.processInfo.arguments[i + 1].split(separator: "x").compactMap { Double($0) }
            if v.count == 2 { return CGSize(width: v[0], height: v[1]) }
        }
        #endif
        return CGSize(width: 700, height: 500)
    }()

    /// `minimumSize` in the app's own points: the scaled iPad idiom draws them at 77 % on the Mac, and the scene's size
    /// restrictions are in them (main's 820 x 600 was 631 x 462 Mac points).
    static var minimumContentSize: CGSize {
        CGSize(width: (minimumSize.width / macScale).rounded(.up), height: (minimumSize.height / macScale).rounded(.up))
    }

    /// Mac points per app point in the scaled iPad idiom (`UIDeviceFamily` 2).
    static let macScale: CGFloat = 0.77

    /// The frame of the window last moved or resized, as `[x, y, width, height]` in the system's frame.
    private static let lastFrameKey = "nib.mac.windowFrame"
    /// Frames by scene session: a window the system restores keeps its own.
    private static let framesKey = "nib.mac.windowFrames"

    /// A library or document window connected: its minimum size, and the last window's frame when it is the only
    /// such window and not one the system brought back.
    static func connect(_ scene: UIWindowScene) {
        guard isOn else { return }
        scene.sizeRestrictions?.minimumSize = minimumContentSize
        MacTitleBar.hideSystemBar(in: scene)
        let id = scene.session.persistentIdentifier
        let others = documentScenes.filter { $0 !== scene }
        if let own = frames[id] {
            apply(own, to: scene)
        } else if others.isEmpty, let last = lastFrame {
            apply(last, to: scene)
        }
    }

    /// The window's content is in it: the minimum size again. Set only when the scene connects, SwiftUI's window
    /// replaced it (a corner drag went down to 539 x 409, with 820 x 600 set); the Settings window sets
    /// its own size here too (`SettingsWindow.setUp`).
    static func contentAppeared(in scene: UIWindowScene) {
        guard isOn else { return }
        scene.sizeRestrictions?.minimumSize = minimumContentSize
        MacTitleBar.hideSystemBar(in: scene)
    }

    /// The window moved, resized or changed display: its frame is kept (not in full screen, where macOS keeps the
    /// window's own frame to come back to).
    static func remember(_ scene: UIWindowScene) {
        guard isOn, !scene.isFullScreen, !SettingsWindow.isSettings(scene.session),
              scene.activationState != .unattached else { return }
        #if targetEnvironment(macCatalyst)
        let f = scene.effectiveGeometry.systemFrame
        guard f.width >= minimumSize.width - 1, f.height >= minimumSize.height - 1 else { return }
        let value = [f.minX, f.minY, f.width, f.height].map { Double($0) }
        UserDefaults.standard.set(value, forKey: lastFrameKey)
        var all = UserDefaults.standard.dictionary(forKey: framesKey) as? [String: [Double]] ?? [:]
        all[scene.session.persistentIdentifier] = value
        // Closed windows' frames go.
        let open = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        all = all.filter { open.contains($0.key) }
        UserDefaults.standard.set(all, forKey: framesKey)
        #endif
    }

    /// At launch: the windows open at quit come back at the next launch, each with its own tabs (its scene storage
    /// keeps the window's id), unless the person chose otherwise in System Settings (Desktop & Dock, "Close windows
    /// when quitting an application"): that choice, once made, is in the global domain, which wins over this
    /// registered default.
    static func prepare() {
        guard isOn else { return }
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": true])
    }

    /// The app is quitting (Command-Q): windows that disconnect now keep their tabs for the next launch.
    private(set) static var isQuitting = false

    static func prepareForQuit() { isQuitting = true }

    /// A library or document window disconnected (closed, or the app quits): its documents are released
    /// (`LibraryStore.windowClosed`).
    static func disconnected(_ scene: UIScene) {
        guard isOn, let store = StorageSession.current?.store,
              let seam = store.liveSeams.first(where: { $0.windowScene === scene }) else { return }
        store.windowClosed(seam, quitting: isQuitting)
    }

    /// AppKit's `NSWindowDidChangeOcclusionStateNotification`: a window was minimized, hidden, covered or shown again.
    static let occlusionChanged = Notification.Name("NSWindowDidChangeOcclusionStateNotification")

    /// Whether the window of `scene` is on screen and not fully covered (AppKit's occlusion state has its visible bit).
    /// True when that is not known (not a Mac window, no AppKit window found for the scene).
    static func isVisible(_ scene: UIWindowScene?) -> Bool {
        #if targetEnvironment(macCatalyst)
        guard isOn, let scene,
              let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject
        else { return true }
        // Hidden only when every AppKit window of the scene is (a scene can have more than one).
        var found = false
        for window in app.value(forKey: "windows") as? [NSObject] ?? [] where window.responds(to: NSSelectorFromString("uiWindows")) {
            guard let ui = window.value(forKey: "uiWindows") as? [UIWindow], ui.contains(where: { $0.windowScene === scene }),
                  window.responds(to: NSSelectorFromString("occlusionState")),
                  let state = window.value(forKey: "occlusionState") as? UInt
            else { continue }
            if state & 2 != 0 { return true } // NSWindowOcclusionStateVisible
            found = true
        }
        return !found
        #else
        return true
        #endif
    }

    /// Brings the window of `seam` to the front; false when it is not a Mac window that can be (the caller then
    /// explains instead).
    @discardableResult
    static func focus(_ seam: EditorSeam) -> Bool {
        guard isOn, let scene = seam.windowScene, scene.activationState != .unattached else { return false }
        UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil) { error in
            NSLog("[Nib] window focus: \(error.localizedDescription)")
        }
        return true
    }

    /// A window closed: the system forgets its session, its frame goes too.
    static func forget(_ session: UISceneSession) {
        guard isOn else { return }
        var all = UserDefaults.standard.dictionary(forKey: framesKey) as? [String: [Double]] ?? [:]
        all[session.persistentIdentifier] = nil
        UserDefaults.standard.set(all, forKey: framesKey)
    }

    /// The window's title: the active document's name while the editor shows, else the library page's.
    static func setTitle(_ title: String, of scene: UIWindowScene?) {
        guard isOn, let scene, scene.title != title else { return }
        scene.title = title
    }

    /// Library and document windows (not Settings).
    static var documentScenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication && !SettingsWindow.isSettings($0.session) }
    }

    private static var lastFrame: CGRect? { rect(UserDefaults.standard.array(forKey: lastFrameKey) as? [Double]) }

    private static var frames: [String: CGRect] {
        let all = UserDefaults.standard.dictionary(forKey: framesKey) as? [String: [Double]] ?? [:]
        return all.compactMapValues(rect)
    }

    private static func rect(_ v: [Double]?) -> CGRect? {
        guard let v, v.count == 4, v[2] > 0, v[3] > 0 else { return nil }
        return CGRect(x: v[0], y: v[1], width: max(v[2], minimumSize.width), height: max(v[3], minimumSize.height))
    }

    private static func apply(_ frame: CGRect, to scene: UIWindowScene) {
        #if targetEnvironment(macCatalyst)
        guard scene.effectiveGeometry.systemFrame != frame else { return }
        scene.requestGeometryUpdate(.Mac(systemFrame: frame)) { error in
            NSLog("[Nib] window frame: \(error.localizedDescription)")
        }
        #endif
    }
}

/// Hands its window's scene to `found` once the view is in a window (and again when it moves to another).
struct WindowSceneReader: UIViewRepresentable {
    let found: (UIWindowScene) -> Void

    func makeUIView(context: Context) -> ReaderView { ReaderView(found: found) }
    func updateUIView(_ view: ReaderView, context: Context) { view.found = found }

    final class ReaderView: UIView {
        var found: (UIWindowScene) -> Void
        init(found: @escaping (UIWindowScene) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { found(scene) }
        }
    }
}

/// One device pixel of the display a view is on, which changes when its window moves to another display (a Mac
/// with a second screen); `UIScreen.main` names only the main display.
@MainActor
enum DisplayPixel {
    /// The scale of the display `view` is on (its window's), else the current trait collection's.
    static func scale(of view: UIView) -> CGFloat {
        let own = view.traitCollection.displayScale
        if own > 0 { return own }
        let current = UITraitCollection.current.displayScale
        return current > 0 ? current : 2
    }

    /// One device pixel in points for `view`.
    static func width(of view: UIView) -> CGFloat { 1 / max(scale(of: view), 1) }

    /// Calls `apply` with the display scale of `view` now and whenever it changes.
    static func follow(_ view: UIView, _ apply: @escaping (CGFloat) -> Void) {
        apply(scale(of: view))
        view.registerForTraitChanges([UITraitDisplayScale.self]) { (v: UIView, _: UITraitCollection) in
            apply(scale(of: v))
        }
    }

    /// Keeps `constraint` one device pixel of `view`'s display.
    static func hairline(_ constraint: NSLayoutConstraint, of view: UIView) {
        follow(view) { [weak constraint] scale in constraint?.constant = 1 / max(scale, 1) }
    }

    /// Sizes `line` as a hairline `length` points long: `flat` lays it across (one pixel tall), else upright.
    static func sizeLine(_ line: UIView, length: CGFloat, flat: Bool) {
        line.translatesAutoresizingMaskIntoConstraints = false
        let thin = (flat ? line.heightAnchor : line.widthAnchor).constraint(equalToConstant: 1)
        let long = (flat ? line.widthAnchor : line.heightAnchor).constraint(equalToConstant: length)
        hairline(thin, of: line)
        NSLayoutConstraint.activate([thin, long])
    }

    /// The width of the window in front (popover and sheet placement). On the Mac every window reports a key
    /// window of its own; AppKit's key window decides.
    static var frontWindowWidth: CGFloat {
        #if targetEnvironment(macCatalyst)
        if let w = MacMenu.keyWindowScene()?.keyWindow?.bounds.width { return w }
        #endif
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow }?.bounds.width
            ?? scenes.first?.effectiveGeometry.coordinateSpace.bounds.width ?? 0
    }
}
