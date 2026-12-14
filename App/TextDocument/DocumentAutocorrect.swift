import UIKit
import NibEditing

/// The Mac: autocorrection in a text document's body, as the Mac's setting (and Edit > Spelling and Grammar > Correct
/// Spelling Automatically) says, in Editing and Suggesting mode alike (`AutocorrectRule`, NibKit). The setting is fixed
/// when the text view is made: the Mac reads it only when the text view takes focus, so it never follows the mode.
///
/// The Mac makes a correction in the text storage itself, without asking the text view's delegate (observed), with
/// its own attributes and none of Nib's, which the document is read and saved from. As the text storage's delegate,
/// before the edit is processed, this gives the correction the replaced word's attributes (`AutocorrectRestore`,
/// NibKit: within one paragraph, character by character, only Nib's keys and the formatting). Then, in the same turn of
/// the run loop: in Suggesting the correction becomes a suggestion (`trackSystemReplacement`: the replaced word struck,
/// or, the writer's own pending insertion, replaced, as typing over it does); in code and equations, and over struck
/// text, it is taken back (`takeBackSystemReplacement`). Undo and Redo replaying a step are left as they are. A
/// replacement that does reach the delegate is refused there in the same places (`takes`).
/// Table cells and columns keep autocorrection off; Markdown notes too.
@MainActor
final class DocumentAutocorrect: NSObject, NSTextStorageDelegate {
    private weak var editor: TextDocumentViewController?

    private init(_ editor: TextDocumentViewController) {
        self.editor = editor
    }

    /// Installs it on the editor's text view (the Mac only; `SpellMarkUndo.configure` set the text view's autocorrection).
    static func install(on editor: TextDocumentViewController) {
        guard SpellMarkUndo.isOn else { return }
        let keeper = DocumentAutocorrect(editor)
        editor.autocorrect = keeper
        editor.textView.textStorage.delegate = keeper
    }

    /// Whether the text view takes a change the Mac makes on its own (`SystemReplacement`): never in code or equations,
    /// nor over struck text in Suggesting. Typing, Backspace and composing pass.
    static func takes(_ editor: TextDocumentViewController, range: NSRange, text: String) -> Bool {
        guard SpellMarkUndo.isOn else { return true }
        let textView = editor.textView
        guard SystemReplacement.isSystem(range: range, replacement: text, selection: textView.selectedRange,
                                         composing: textView.markedTextRange != nil) else { return true }
        let storage = textView.textStorage
        guard NSMaxRange(range) <= storage.length else { return true }
        return SystemReplacement.allowed(
            range: range,
            inCode: { AutocorrectRestore.isCode(storage.attributes(at: $0, effectiveRange: nil)) },
            struck: { storage.attribute(.nibSuggestDelete, at: $0, effectiveRange: nil) != nil })
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorage.EditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        // The text view's storage, edited on the main thread: the delegate is asked there.
        nonisolated(unsafe) let storage = textStorage
        MainActor.assumeIsolated { restore(storage, editedMask, editedRange, delta) }
    }

    private func restore(_ storage: NSTextStorage, _ mask: NSTextStorage.EditActions, _ range: NSRange, _ delta: Int) {
        guard mask.contains(.editedCharacters), let editor, editor.editingMode != .viewing,
              editor.textView.textStorage === storage, editor.textView.autocorrectionType != .no, !MarkdownPaste.active,
              range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= storage.length,
              range.length <= AutocorrectRestore.maxLength else { return }
        let old = NSRange(location: range.location, length: range.length - delta)
        guard old.length > 0, old.length <= AutocorrectRestore.maxLength,
              let before = SpellMarkUndo.textBeforeEdit(editor.textView, range: old) else { return }
        let new = storage.attributedSubstring(from: range)
        let fixed = AutocorrectRestore.attributes(old: before, new: new)
        #if DEBUG
        // What a replacement brings (runtime checks of the system's corrections): lengths, keys, restored or not (no
        // text: it may be the user's). In Suggesting a system replacement here went past `suggestChange`: untracked.
        let keys = Set(new.attributes(at: 0, effectiveRange: nil).keys.map(\.rawValue)).sorted()
        NSLog("[NibAutocorrect] %@ %d -> %d keys %@ restored %d",
              editor.editingMode == .suggesting ? (fixed == nil ? "suggesting" : "system, tracking") : "editing",
              before.length, new.length, keys.joined(separator: ","), fixed == nil ? 0 : 1)
        #endif
        // Typing and the app's own edits come in with Nib's attributes, so this finds nothing to restore. A replacement
        // the Mac made in the storage itself (an autocorrection: the text view's delegate is not asked) keeps its
        // paragraph's block and formatting.
        guard let fixed else { return }
        for (i, attributes) in fixed.enumerated() {
            storage.setAttributes(attributes, range: NSRange(location: range.location + i, length: 1))
        }
        // Then, once the storage is done with the edit: in code or equations, or over struck text, the correction is
        // taken back; otherwise in Suggesting it becomes a suggestion, as typing it would. Not while Undo or Redo
        // replays a step: the step after it in the same group puts back what this made the first time.
        if let m = editor.textView.undoManager, m.isUndoing || m.isRedoing { return }
        let suggesting = editor.editingMode == .suggesting
        let takenBack = !SystemReplacement.allowed(
            range: NSRange(location: 0, length: before.length),
            inCode: { AutocorrectRestore.isCode(before.attributes(at: $0, effectiveRange: nil)) },
            struck: { before.attribute(.nibSuggestDelete, at: $0, effectiveRange: nil) != nil })
        guard takenBack || suggesting else { return }
        // In this turn of the run loop, before it closes the undo group the correction opened, so one Undo takes back
        // the correction and this together (a main queue task ran a turn later: Undo then left the correction untracked).
        let replaced = NSRange(location: range.location, length: range.length)
        let correction = new.string
        nonisolated(unsafe) let replacedText = before
        nonisolated(unsafe) weak var target = editor
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                guard let editor = target else { return }
                if takenBack { editor.takeBackSystemReplacement(replaced, correction: correction, old: replacedText) }
                else { editor.trackSystemReplacement(replaced, correction: correction, old: replacedText) }
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
