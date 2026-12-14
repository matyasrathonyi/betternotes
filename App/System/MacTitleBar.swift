import UIKit

/// Mac: no system title bar strip, so the app has more room and reserves the traffic lights' space itself.
/// Every Mac window (library, editors, Settings) hides
/// its title row and has no toolbar, so its content runs to the top of the window; the app keeps the window buttons'
/// (close, minimise, zoom) corner clear itself: in an editor the tab row starts after them and is the window's top
/// row; in the library the sidebar's top leaves their room, or with the sidebar collapsed the page's bar starts after
/// them. The window keeps its title for the Window menu, Mission Control and accessibility.
///
/// The hidden title bar's band (the top 28 Mac points) still moves the window from the row's empty parts, as a title
/// bar does (measured with real mouse events); it also takes a press that is held and then dragged, so a
/// tab reorders as soon as it is dragged, not after a hold (`DocumentTabBar`).
///
/// This began as the editor-only switch `-NibMacTitleBarTabs YES` and is the default since; the one way
/// back to the system title bar is `-NibMacSystemTitleBar YES` (any build, Mac only). The iPad and iPhone never change.
@MainActor
enum MacTitleBar {
    static var isOn: Bool { MacWindows.isOn && !systemBarWanted }

    private static let systemBarWanted = UserDefaults.standard.bool(forKey: "NibMacSystemTitleBar")

    /// A window's scene connected or its content appeared: its title row hidden and no toolbar.
    static func hideSystemBar(in scene: UIWindowScene?) {
        guard isOn, let scene else { return }
        #if targetEnvironment(macCatalyst)
        guard let bar = scene.titlebar else { return }
        if bar.titleVisibility != .hidden { bar.titleVisibility = .hidden }
        if bar.toolbar != nil { bar.toolbar = nil }
        #endif
    }

    /// The window buttons' room from the window's left edge, in app points: they end 70 Mac points in on macOS 27
    /// (measured). Home starts there; its 60 pt button's own padding is the air after them, so its icon
    /// sits about 17 Mac points after the zoom button, as a sidebar button does in Safari or Notes. None in full
    /// screen, where the buttons hide with the menu bar.
    static func windowButtonsInset(for view: UIView) -> CGFloat {
        guard isOn, let scene = view.window?.windowScene, !scene.isFullScreen else { return 0 }
        return (70 / MacWindows.macScale).rounded()
    }

    /// The editors' tab row height. The window buttons' centre is 15.0 Mac points (19.5 app points) below the
    /// window's top (measured on captures) and cannot be moved through Catalyst; the row's items (Home,
    /// the tabs, 36 pt, at the row's bottom) centre on it when the row is 37.5 tall, against 46 on the iPad.
    static var tabRowHeight: CGFloat { isOn ? 37.5 : 46 }

    /// A tab's segment inset from the top and bottom of its 36 pt cell in the title row: 4, so the open tab's
    /// segment (28 tall) keeps 4 Mac points from the window's top; 2 elsewhere (`TabCell.segmentInset`).
    static let segmentInsetY: CGFloat = 4
}
