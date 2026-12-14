#if DEBUG
import Foundation
import ObjectiveC

/// DEBUG, with `-NibUndoLog`: logs who empties an undo manager (`removeAllActions`, with or without a target), with the
/// call stack.
enum UndoClearLog {
    static func install() {
        guard !installed, UserDefaults.standard.bool(forKey: "NibUndoLog") else { return }
        installed = true
        swap(NSSelectorFromString("removeAllActions"), #selector(UndoManager.nibLogRemoveAllActions))
        swap(NSSelectorFromString("removeAllActionsWithTarget:"), #selector(UndoManager.nibLogRemoveAllActionsWithTarget(_:)))
    }

    nonisolated(unsafe) private static var installed = false

    private static func swap(_ a: Selector, _ b: Selector) {
        guard let m1 = class_getInstanceMethod(UndoManager.self, a), let m2 = class_getInstanceMethod(UndoManager.self, b)
        else { return }
        method_exchangeImplementations(m1, m2)
    }
}

extension UndoManager {
    @objc func nibLogRemoveAllActions() {
        NSLog("[NibUndoGroup] removeAllActions on \(type(of: self)) can undo \(canUndo)\n\(Thread.callStackSymbols.prefix(16).joined(separator: "\n"))")
        nibLogRemoveAllActions()
    }

    @objc func nibLogRemoveAllActionsWithTarget(_ target: Any) {
        NSLog("[NibUndoGroup] removeAllActions(withTarget: \(type(of: target))) on \(type(of: self)) can undo \(canUndo)\n\(Thread.callStackSymbols.prefix(16).joined(separator: "\n"))")
        nibLogRemoveAllActionsWithTarget(target)
    }
}
#endif
