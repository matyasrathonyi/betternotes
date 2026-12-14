import UIKit

/// Runs a rule's storage edit for the text view's undo manager. The rule registers its own exact undo step right
/// after its edit.
@MainActor
enum MarkdownUndoKeep {
    /// Runs `body` (a rule's storage edit).
    static func during<T>(_ manager: UndoManager, _ body: () -> T) -> T {
        body()
    }
}
