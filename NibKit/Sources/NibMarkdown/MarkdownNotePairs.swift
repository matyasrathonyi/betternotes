import Foundation

/// Pairing in a Markdown note.
/// Rich text documents keep their own rule (`MarkdownTyping.pairAction` in NibEditing).
extension MarkdownEditing {
    /// Opening characters and their closers.
    static let notePairs: [String: String] = ["*": "*", "_": "_", "`": "`", "(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'"]
    /// Characters that wrap a selection on one line: the pairs and `=`, `~`, `$`.
    static let noteWrapping: Set<String> = Set(notePairs.keys).union(["=", "~", "$"])
    /// Characters that also wrap a selection over several lines. The others replace it and pair at the caret.
    public static let noteMultiLineWrapping: Set<String> = ["`", "=", "~", "$"]

    /// A bracket pairs before a space, the line end or one of `)]}:;>`; a character that closes itself (`*`, `_`,
    /// backtick, quotes) only between spaces or line edges. A typed closer steps over one a rule put there. Over a
    /// selection: wraps it, one character each side.
    public static let notePairRule: PairRule = { typed, before, after, selection, autoCloserAfter in
        if selection {
            guard noteWrapping.contains(typed) else { return nil }
            return .wrap(open: typed, close: notePairs[typed] ?? typed)
        }
        if autoCloserAfter, let after, String(after) == typed, notePairs.values.contains(typed) { return .typeThrough }
        guard let close = notePairs[typed] else { return nil }
        if close == typed {
            if let after, !after.isWhitespace { return nil }
            if let before, !before.isWhitespace { return nil }
        } else if let after, !(after.isWhitespace || ")]}:;>".contains(after)) {
            return nil
        }
        return .pair(open: typed, close: close)
    }

    /// Backspace between an opening character and its closer removes both, whoever typed them.
    public static let notePairDeleteRule: PairDeleteRule = { before, after in
        guard let before, let after, let close = notePairs[String(before)] else { return false }
        return close == String(after)
    }
}
