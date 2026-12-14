import UIKit
import NibEditing

/// View > Zoom In, Zoom Out, Actual Size and Zoom to Fit (Command-plus, Command-minus, Command-0, Command-9) when no
/// responder before the app delegate takes them:
/// - the library in front: the grid's tile size (`LibraryTileSize`; not Zoom to Fit, not in the list);
/// - an editor in front that is not in the responder chain (nothing in it holds the keyboard): that editor's zoom,
///   as if it were.
/// The editors in the chain answer their own zoom first (`KindEditorController`, `EditorViewController`).
@MainActor
enum MenuZoomRoute {
    static let commands: [MacMenuBar.Command] = [.zoomIn, .zoomOut, .actualSize, .zoomToFit]

    /// Nil for any other command.
    static func canRun(_ command: MacMenuBar.Command) -> Bool? {
        guard commands.contains(command) else { return nil }
        guard !blocked() else { return false }
        if let editor = frontEditor() { return editor.canRunMenuCommand(command) }
        guard let change = tileChange(command), let store = StorageSession.current?.store else { return false }
        return store.canChangeTiles(change)
    }

    /// False for any other command.
    static func run(_ command: MacMenuBar.Command) -> Bool {
        guard commands.contains(command) else { return false }
        guard !blocked() else { return true }
        if let editor = frontEditor() {
            if editor.canRunMenuCommand(command) { editor.runMenuCommand(command) }
        } else if let change = tileChange(command) {
            StorageSession.current?.store?.changeTiles(change)
        }
        return true
    }

    static func tileChange(_ command: MacMenuBar.Command) -> LibraryTileSize.Change? {
        switch command {
        case .zoomIn: .bigger
        case .zoomOut: .smaller
        case .actualSize: .actualSize
        default: nil
        }
    }

    /// A sheet or an alert over the window, or the Settings window in front: no zoom.
    private static func blocked() -> Bool {
        if MacMenu.topSheet() != nil { return true }
        guard let window = keyWindow() else { return true }
        if let scene = window.windowScene, SettingsWindow.isSettings(scene.session) { return true }
        var top = window.rootViewController
        while let next = top?.presentedViewController {
            if next is UIAlertController { return true }
            top = next
        }
        return false
    }

    /// The key window: on the Mac AppKit's (`MacMenu.keyWindowScene`); on the iPad, with two windows side by side,
    /// the one that has the keyboard.
    private static func keyWindow() -> UIWindow? {
        #if targetEnvironment(macCatalyst)
        return MacMenu.keyWindowScene()?.keyWindow
        #else
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? MacMenu.keyWindowScene()?.keyWindow
        #endif
    }

    /// The editor showing in the key window (its document tab), nil while the library shows.
    static func frontEditor() -> MacMenuCommandHandling? {
        guard let window = keyWindow() else { return nil }
        var stack = [window.rootViewController].compactMap { $0 }
        while let vc = stack.popLast() {
            if vc is KindEditorController || vc is EditorViewController, let h = vc as? MacMenuCommandHandling,
               let v = vc.viewIfLoaded, v.window != nil, !v.isHidden, v.alpha > 0.01 {
                return h
            }
            stack += vc.children
            if let p = vc.presentedViewController { stack.append(p) }
        }
        return nil
    }
}
