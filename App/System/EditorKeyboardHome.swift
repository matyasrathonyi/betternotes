import UIKit

/// The Mac (pointer first): the open editor holds the keyboard, so the menu bar's editor commands (View > Zoom In, Zoom
/// Out, Actual Size, Zoom to Fit and their keys) validate against it from the moment its window shows, without a click
/// into the document first. Menu bar items validate along the responder chain from the first responder; a text document
/// or a Markdown note that opened with nothing focused had no first responder, so every editor item stayed dimmed.
/// On the iPad and the iPhone every call here does nothing.
@MainActor enum EditorKeyboardHome {
    /// `editor` takes the keyboard when nothing inside its view holds it (a text view the editor focused keeps it).
    static func claim(_ editor: UIViewController) {
        guard InputStyleMode.isPointerFirst, editor.isViewLoaded, editor.view.window != nil,
              !holdsKeyboard(editor.view) else { return }
        editor.becomeFirstResponder()
    }

    /// `editor`'s window became key: the editor takes the keyboard when nothing in the window holds it (a panel or a
    /// field that has it keeps it).
    static func windowBecameKey(_ note: Notification, editor: UIViewController) {
        guard InputStyleMode.isPointerFirst, editor.isViewLoaded, let window = editor.view.window,
              note.object as? UIWindow === window, editor.presentedViewController == nil else { return }
        let current = FirstResponder.find()
        let none = current == nil || current is UIWindow || current is UIApplication || current is UIWindowScene
            || (current as? UIView).map { $0.window !== window } == true
        if none { claim(editor) }
    }

    static func holdsKeyboard(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains(where: holdsKeyboard)
    }
}
