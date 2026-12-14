import SwiftUI
import UIKit

/// Pointer first (the Mac): keys for a SwiftUI sheet or cover whose own views never get the keyboard. A presented
/// SwiftUI screen does not take the first responder from the view under it (the library page holds it, so the arrow
/// keys and Return went to the library behind the cover), and SwiftUI's key shortcuts and `onKeyPress` only see keys
/// that reach the screen's own responder chain. This view sits behind the screen's content, takes the keyboard when
/// it lands in a window (and again with `reclaim`), and turns its keys into `handle` calls. A text field in the screen
/// takes the keyboard from it as usual, and gives it back when it ends editing (`reclaim`). The iPad and iPhone never
/// install one (`macKeys` does nothing there).
struct MacKeyCatcher: UIViewRepresentable {
    struct Key: Hashable {
        let input: String
        let modifiers: UIKeyModifierFlags
        init(_ input: String, _ modifiers: UIKeyModifierFlags = []) { self.input = input; self.modifiers = modifiers }
        static let up = Key(UIKeyCommand.inputUpArrow), down = Key(UIKeyCommand.inputDownArrow)
        static let left = Key(UIKeyCommand.inputLeftArrow), right = Key(UIKeyCommand.inputRightArrow)
        static let `return` = Key("\r"), escape = Key(UIKeyCommand.inputEscape), space = Key(" ")
        static let home = Key(UIKeyCommand.inputHome), end = Key(UIKeyCommand.inputEnd)
        func hash(into hasher: inout Hasher) { hasher.combine(input); hasher.combine(modifiers.rawValue) }
    }

    let keys: [Key]
    /// Changes when the screen wants the keyboard back (a page changed, a text field closed).
    var reclaim: Int = 0
    let handle: (Key) -> Void

    func makeUIView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.backgroundColor = .clear
        v.focusEffect = nil
        return v
    }

    func updateUIView(_ v: CatcherView, context: Context) {
        v.keys = keys
        v.handle = handle
        if v.reclaim != reclaim {
            v.reclaim = reclaim
            v.takeKeyboardSoon()
        }
    }

    final class CatcherView: UIView {
        var keys: [Key] = []
        var handle: (Key) -> Void = { _ in }
        var reclaim = 0

        override var canBecomeFirstResponder: Bool { true }
        override var canBecomeFocused: Bool { true }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { takeKeyboardSoon() }
        }

        /// After the presentation settles (the view under the screen gives the keyboard up only once it is covered).
        func takeKeyboardSoon() {
            for delay in [0.05, 0.4] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.window != nil, !self.isFirstResponder else { return }
                    self.window?.windowScene?.focusSystem?.requestFocusUpdate(to: self)
                    self.becomeFirstResponder()
                }
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            keys.map { k in
                let c = UIKeyCommand(input: k.input, modifierFlags: k.modifiers, action: #selector(pressed(_:)))
                c.wantsPriorityOverSystemBehavior = true
                return c
            }
        }

        @objc private func pressed(_ c: UIKeyCommand) {
            guard let input = c.input else { return }
            handle(Key(input, c.modifierFlags.intersection([.command, .shift, .alternate, .control])))
        }
    }
}
