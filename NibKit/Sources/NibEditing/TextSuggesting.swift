import Foundation

/// Suggesting mode: what one change to the text becomes when it is suggested
/// instead of made. Pure, over the text and the marks on its characters, so the editor and the tests share it.
///
/// - Characters that are themselves a pending insertion are removed for real (taking back your own suggestion).
/// - Other characters are marked deleted (they stay until the deletion is accepted). Characters already marked deleted
///   keep their mark; paragraph breaks and block attachments are left alone (not suggested).
/// - The typed text goes after the struck text, marked inserted; it continues the insertion right before it, if any.
public enum TextSuggesting {
    public enum Op: Equatable, Sendable {
        /// Remove these characters (UTF-16 range in the text before the change).
        case remove(NSRange)
        /// Mark these characters deleted by suggestion `id`.
        case markDeleted(NSRange, id: String)
        /// Insert `text` at `at` (before the change), marked inserted by suggestion `id`.
        case insert(at: Int, text: String, id: String)
    }

    public struct Plan: Equatable, Sendable {
        public var ops: [Op]
        /// Where the caret goes, in the text after the change.
        public var caret: Int
        /// Suggestion ids this change started (each needs a record).
        public var newIDs: [String]
    }

    /// The plan for replacing `range` of `text` with `replacement`. `insertID(i)` and `deleteID(i)` read the marks of
    /// character `i`; `newID` makes an id.
    public static func plan(replacing range: NSRange, with replacement: String, in text: NSString,
                            insertID: (Int) -> String?, deleteID: (Int) -> String?, newID: () -> String) -> Plan {
        let lower = max(0, min(range.location, text.length)), upper = max(lower, min(NSMaxRange(range), text.length))
        var ops: [Op] = []
        var newIDs: [String] = []
        var removed = 0

        // Segments of the range by what happens to them.
        enum Fate: Equatable { case remove, strike, keep }
        func fate(_ i: Int) -> Fate {
            let c = text.character(at: i)
            if c == 10 || c == 0xFFFC { return .keep }
            if insertID(i) != nil { return .remove }
            if deleteID(i) != nil { return .keep }
            return .strike
        }
        var strikeID: String?
        func deletionID() -> String {
            if let strikeID { return strikeID }
            // Continue a deletion that touches the range (backspacing through a word is one suggestion).
            var inside: String?
            for k in lower ..< upper where inside == nil { inside = deleteID(k) }
            let id = inside ?? (upper < text.length ? deleteID(upper) : nil) ?? (lower > 0 ? deleteID(lower - 1) : nil) ?? {
                let n = newID()
                newIDs.append(n)
                return n
            }()
            strikeID = id
            return id
        }
        var i = lower
        while i < upper {
            let f = fate(i)
            var j = i + 1
            while j < upper, fate(j) == f { j += 1 }
            let seg = NSRange(location: i, length: j - i)
            switch f {
            case .remove:
                ops.append(.remove(seg))
                removed += seg.length
            case .strike: ops.append(.markDeleted(seg, id: deletionID()))
            case .keep: break
            }
            i = j
        }
        let added = (replacement as NSString).length
        if added > 0 {
            // Typed text goes before a selected trailing paragraph break or block, not into the paragraph after it.
            var at = upper
            while at > lower, [10, 0xFFFC].contains(text.character(at: at - 1)) { at -= 1 }
            let id = (lower > 0 ? insertID(lower - 1) : nil) ?? {
                let n = newID()
                newIDs.append(n)
                return n
            }()
            ops.append(.insert(at: at, text: replacement, id: id))
            return Plan(ops: ops, caret: at - removed + added, newIDs: newIDs)
        }
        return Plan(ops: ops, caret: lower, newIDs: newIDs)
    }

    /// Suggesting mode, for a replacement the Mac made itself in the text storage, past the text view's delegate (an
    /// autocorrection): what the replaced stretch becomes so it is tracked as typing it would be. `document` holds the
    /// replacement at `range` already; `old` is the text it replaced, with its attributes. The result goes in place of
    /// `range`: the old text with each character struck (or, a pending insertion, removed), the new text inserted after
    /// it, marked with `insertKey` and `deleteKey` (the ids continue a suggestion that touches it, as typing does).
    public static func trackedReplacement(of range: NSRange, in document: NSAttributedString, old: NSAttributedString,
                                          insertKey: NSAttributedString.Key, deleteKey: NSAttributedString.Key,
                                          newID: () -> String) -> (text: NSAttributedString, newIDs: [String]) {
        let new = document.attributedSubstring(from: range)
        let oldText = (document.string as NSString).replacingCharacters(in: range, with: old.string) as NSString
        let end = range.location + old.length
        func attrs(_ i: Int) -> [NSAttributedString.Key: Any] {
            if i < range.location { return document.attributes(at: i, effectiveRange: nil) }
            if i < end { return old.attributes(at: i - range.location, effectiveRange: nil) }
            return document.attributes(at: i - old.length + range.length, effectiveRange: nil)
        }
        let p = plan(replacing: NSRange(location: range.location, length: old.length), with: new.string, in: oldText,
                     insertID: { attrs($0)[insertKey] as? String }, deleteID: { attrs($0)[deleteKey] as? String },
                     newID: newID)
        func start(_ op: Op) -> Int {
            switch op {
            case .remove(let r), .markDeleted(let r, _): r.location
            case .insert(let at, _, _): at
            }
        }
        func isInsert(_ op: Op) -> Bool { if case .insert = op { true } else { false } }
        // From the end backwards, in the text before the change; at one place the removal or strike first.
        let ops = p.ops.sorted { start($0) != start($1) ? start($0) > start($1) : !isInsert($0) && isInsert($1) }
        let out = NSMutableAttributedString(attributedString: old)
        for op in ops {
            switch op {
            case .remove(let r):
                out.deleteCharacters(in: NSRange(location: r.location - range.location, length: r.length))
            case .markDeleted(let r, let id):
                out.addAttribute(deleteKey, value: id, range: NSRange(location: r.location - range.location, length: r.length))
            case .insert(let at, let text, let id):
                let inserted = NSMutableAttributedString(attributedString: text == new.string ? new : NSAttributedString(string: text))
                let all = NSRange(location: 0, length: inserted.length)
                inserted.removeAttribute(deleteKey, range: all)
                inserted.addAttribute(insertKey, value: id, range: all)
                out.insert(inserted, at: at - range.location)
            }
        }
        return (out, p.newIDs)
    }
}
