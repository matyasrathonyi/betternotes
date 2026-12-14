import Foundation

/// The Mac's autocorrection in a text document (`App/TextDocument/DocumentAutocorrect.swift`): the system replaces a word
/// with the corrected one carrying the system's attributes and none of Nib's (`nib.*`: block type and id, runs,
/// comments, suggestions), which the document is read and saved from. This works out the attributes the correction
/// should carry instead: each new character takes the formatting of the old character in the same place, as typing
/// over the word would have, and keeps the system's other attributes (the checker's marks).
///
/// Only a replacement within one paragraph qualifies: one stretch of text without line or paragraph breaks or
/// attachment characters, both sides at most `maxLength` long (a long paragraph), every old character carrying Nib's
/// attributes and some new one carrying none (typed characters carry them from the typing attributes; those keep
/// their own). Anything else (a paste, a multi-paragraph rewrite, an edit of the app's own) is left alone.
public enum AutocorrectRestore {
    public static let maxLength = 1024

    /// The attribute keys a correction takes from the word it replaced: Nib's own and the formatting Nib reads back.
    /// By raw name (UIKit's `.font`, `.foregroundColor`, `.backgroundColor`, `.paragraphStyle`, `.underlineStyle`,
    /// `.strikethroughStyle`, `.link`): this package has only Foundation.
    public static let formattingKeys: Set<NSAttributedString.Key> = Set(
        ["NSFont", "NSColor", "NSBackgroundColor", "NSParagraphStyle", "NSUnderline", "NSStrikethrough", "NSLink"]
            .map { NSAttributedString.Key(rawValue: $0) })

    /// Whether text with these attributes is code or an equation (a code or equation block, inline code or an inline
    /// equation), which the Mac's own replacements leave alone (`SystemReplacement.allowed`).
    public static func isCode(_ attributes: [NSAttributedString.Key: Any]) -> Bool {
        if let type = attributes[NSAttributedString.Key("nib.blockType")] as? String, type == "code" || type == "equation" {
            return true
        }
        return attributes[NSAttributedString.Key("nib.inlineCode")] != nil
            || attributes[NSAttributedString.Key("nib.inlineEquation")] != nil
    }

    public static func isNibKey(_ key: NSAttributedString.Key) -> Bool { key.rawValue.hasPrefix("nib.") }

    /// Characters a correction never contains: line, paragraph and page breaks, and attachments.
    private static let barred: Set<unichar> = [0x0A, 0x0D, 0x0C, 0x2028, 0x2029, 0xFFFC]

    /// The attributes for each character of `new` (the correction as the storage holds it), or nil when the edit is not
    /// a correction to restore. `old` is the text it replaced, with its attributes.
    public static func attributes(old: NSAttributedString,
                                 new: NSAttributedString) -> [[NSAttributedString.Key: Any]]? {
        guard old.length > 0, new.length > 0, old.length <= maxLength, new.length <= maxLength else { return nil }
        let o = old.string as NSString, n = new.string as NSString
        for s in [o, n] {
            for i in 0..<s.length where barred.contains(s.character(at: i)) { return nil }
        }
        var oldOK = true
        old.enumerateAttributes(in: NSRange(location: 0, length: old.length)) { a, _, stop in
            if !a.keys.contains(where: isNibKey) { oldOK = false; stop.pointee = true }
        }
        var newLacksNib = false
        new.enumerateAttributes(in: NSRange(location: 0, length: new.length)) { a, _, stop in
            if !a.keys.contains(where: isNibKey) { newLacksNib = true; stop.pointee = true }
        }
        guard oldOK, newLacksNib else { return nil }
        // Common start and end: those characters keep their own old attributes. The changed middle takes the old
        // middle's character at the same place (the last one when the new middle is longer); with no old middle (an
        // insertion), the old character before it, as typing does.
        var prefix = 0
        while prefix < o.length, prefix < n.length, o.character(at: prefix) == n.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < o.length - prefix, suffix < n.length - prefix,
              o.character(at: o.length - 1 - suffix) == n.character(at: n.length - 1 - suffix) { suffix += 1 }
        let oldMiddleEnd = o.length - 1 - suffix
        return (0..<n.length).map { i in
            var now = new.attributes(at: i, effectiveRange: nil)
            // A typed character (the typing attributes carry Nib's keys) keeps its own.
            if now.keys.contains(where: isNibKey) { return now }
            let source: Int
            if i < prefix { source = i }
            else if i >= n.length - suffix { source = o.length - (n.length - i) }
            else if prefix <= oldMiddleEnd { source = min(i, oldMiddleEnd) }
            else { source = max(0, prefix - 1) }
            let was = old.attributes(at: source, effectiveRange: nil)
            for key in Array(now.keys) where formattingKeys.contains(key) { now[key] = nil }
            for (key, value) in was where isNibKey(key) || formattingKeys.contains(key) { now[key] = value }
            return now
        }
    }
}

/// Where the Mac's autocorrection is on, as the Mac's setting says. Fixed per text view when the view is made, never per
/// editing mode: the Mac reads a text view's setting only when it takes focus (a change while typing did not hold),
/// so a document's body keeps it in Suggesting too, where a correction is tracked as typing is.
public enum AutocorrectRule {
    public enum Surface: Sendable, CaseIterable {
        /// A text document's body (`TextDocumentViewController.textView`).
        case documentBody
        /// A table cell or column of a text document (their own text views).
        case documentCell
        /// A Markdown note: spelling marks and no correction of what was typed (syntax included).
        case markdownNote
    }

    public static func corrects(_ surface: Surface) -> Bool { surface == .documentBody }
}
