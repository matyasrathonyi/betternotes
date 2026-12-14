import Foundation

/// A replacement the Mac makes in a text document on its own (an autocorrection, a smart quote or dash, Text
/// Replacement, a spelling suggestion chosen from a menu), told from typing by its shape when it reaches the text view's
/// delegate: it replaces existing text that is not the selection, with text, while nothing is being composed. Typing
/// replaces the selection or nothing; Backspace and Delete replace with nothing.
public enum SystemReplacement {
    public static func isSystem(range: NSRange, replacement: String, selection: NSRange, composing: Bool) -> Bool {
        !composing && range.length > 0 && !replacement.isEmpty && range != selection
    }

    /// Whether the document takes it. Code and equations keep what was typed: a correction there would change an
    /// identifier or a formula (`inCode(i)`: character `i` is in a code or equation block, inline code or an inline
    /// equation). Struck text is never corrected, in any mode (`struck(i)`): the checker reads struck and new text as
    /// one word, and its correction would bring the struck word back, or spread the strike over the correction.
    public static func allowed(range: NSRange, inCode: (Int) -> Bool, struck: (Int) -> Bool) -> Bool {
        for i in range.location ..< NSMaxRange(range) where inCode(i) || struck(i) { return false }
        return true
    }

    /// The selection after a suggested system replacement of `range` that made the text `delta` characters longer: one
    /// after the replaced text moves with it, one before stays (the replacement is away from the caret, as when the
    /// Mac corrects a word after the space typed behind it). Nil when the selection overlaps the range (the caret then
    /// goes to the end of the inserted text, as typing does).
    public static func selection(after range: NSRange, delta: Int, selection: NSRange) -> NSRange? {
        if selection.location >= NSMaxRange(range) {
            return NSRange(location: max(0, selection.location + delta), length: selection.length)
        }
        if NSMaxRange(selection) <= range.location { return selection }
        return nil
    }
}
