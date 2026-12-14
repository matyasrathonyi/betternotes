import Foundation
import NibFormat

/// Bulleted, numbered and check lists in text boxes. A list paragraph keeps its visible
/// marker in the text (`• `, `1. `, `☐ `), after one tab per indent level, and its paragraph run says
/// it is a list item (FORMAT.md section 4, version 2). Everything here works on plain strings in
/// UTF-16 offsets, so the editor's text view and the host tests share it.
public enum TextLists {
    public static let bullet = "• "
    public static let check = "☐ "
    public static let checked = "☑ "
    public static let maxIndent = 6

    public static func marker(_ list: ListStyle, number: Int = 1, isChecked: Bool = false) -> String {
        switch list {
        case .bullet: bullet
        case .number: "\(number). "
        case .check: isChecked ? checked : check
        case .other: ""
        }
    }

    /// The marker with its indent tabs.
    public static func prefix(_ list: ListStyle, number: Int = 1, isChecked: Bool = false, indent: Int = 0) -> String {
        String(repeating: "\t", count: max(0, indent)) + marker(list, number: number, isChecked: isChecked)
    }

    /// UTF-16 length of the tabs and marker a list paragraph starts with (0 when it has none).
    public static func prefixLength(_ paragraph: String, list: ListStyle) -> Int {
        let units = Array(paragraph.utf16)
        var i = 0
        while i < units.count, units[i] == 0x09 { i += 1 }
        let rest = String(decoding: units[i...], as: UTF16.self)
        switch list {
        case .bullet:
            return rest.hasPrefix(bullet) ? i + bullet.utf16.count : 0
        case .check:
            if rest.hasPrefix(check) { return i + check.utf16.count }
            return rest.hasPrefix(checked) ? i + checked.utf16.count : 0
        case .number:
            let digits = rest.utf16.prefix { $0 >= 0x30 && $0 <= 0x39 }.count
            guard digits > 0 else { return 0 }
            let after = Array(rest.utf16.dropFirst(digits).prefix(2))
            return after == [0x2E, 0x20] ? i + digits + 2 : 0
        case .other:
            return 0
        }
    }

    /// Typing `- `, `* `, `1. ` or `1) ` at the start of a paragraph starts a list. Returns the kind
    /// and how many UTF-16 units of the typed prefix (tabs included) to replace.
    public static func autoList(_ paragraphStart: String) -> (list: ListStyle, length: Int, indent: Int)? {
        let units = Array(paragraphStart.utf16)
        var i = 0
        while i < units.count, units[i] == 0x09 { i += 1 }
        let rest = String(decoding: units[i...], as: UTF16.self)
        if rest == "- " || rest == "* " { return (.bullet, units.count, i) }
        if rest == "1. " || rest == "1) " { return (.number, units.count, i) }
        if rest == "[] " || rest == "[ ] " { return (.check, units.count, i) }
        return nil
    }

    /// The number each paragraph should show: consecutive numbered paragraphs at one indent count
    /// 1, 2, 3; a plain paragraph ends every list; a deeper level starts again at 1.
    public static func numbers(_ looks: [ParagraphRun?]) -> [Int?] {
        var counts: [Int: Int] = [:]
        return looks.map { look in
            guard let look, let list = look.list else {
                counts = [:]
                return nil
            }
            let level = look.indent ?? 0
            for k in counts.keys where k > level { counts[k] = nil }
            guard list == .number else {
                counts[level] = nil
                return nil
            }
            let n = (counts[level] ?? 0) + 1
            counts[level] = n
            return n
        }
    }

    /// One replacement in `text`, UTF-16 range and new string.
    public struct Edit: Equatable, Sendable {
        public var location: Int
        public var length: Int
        public var replacement: String
        public init(location: Int, length: Int, replacement: String) {
            self.location = location
            self.length = length
            self.replacement = replacement
        }
    }

    /// The edits that make every list paragraph's prefix match its look (indent, kind, number), in
    /// back-to-front order so they apply one after another without moving each other. A list
    /// paragraph that lost its marker (deleted by hand) gets it back.
    public static func fixups(text: String, looks: [(range: Range<Int>, look: ParagraphRun?)]) -> [Edit] {
        let nums = numbers(looks.map(\.look))
        let units = Array(text.utf16)
        var out: [Edit] = []
        for (k, entry) in looks.enumerated() {
            guard let look = entry.look, let list = look.list else { continue }
            if case .other = list { continue }
            let r = entry.range
            var end = r.upperBound
            if end > r.lowerBound, let last = units[safe: end - 1], last == 0x0A || last == 0x0D || last == 0x2029 || last == 0x2028 { end -= 1 }
            let para = String(decoding: units[r.lowerBound..<end], as: UTF16.self)
            let have = prefixLength(para, list: list)
            let current = String(decoding: Array(para.utf16.prefix(have)), as: UTF16.self)
            let isChecked = look.checked ?? current.hasSuffix(checked)
            let want = prefix(list, number: nums[k] ?? 1, isChecked: isChecked, indent: look.indent ?? 0)
            if current != want { out.append(Edit(location: r.lowerBound, length: have, replacement: want)) }
        }
        return out.reversed()
    }

    /// `t` with UTF-16 `location ..< location + length` replaced by `string`. Character runs and
    /// paragraph runs follow the text: inserted text takes the look of the unit before it (or after
    /// it at the start).
    public static func replacing(_ t: TextObject, location: Int, length: Int, with string: String) -> TextObject {
        let n = t.text.utf16.count
        guard location >= 0, length >= 0, location + length <= n else { return t }
        var runLook = [TextRun?](repeating: nil, count: n)
        for r in t.runs where r.length > 0 {
            for k in max(0, r.start)..<min(n, r.start + r.length) { runLook[k] = r }
        }
        var paraLook = [ParagraphRun?](repeating: nil, count: n)
        for (range, look) in TextParagraphs.looks(t.paragraphs, text: t.text) {
            for k in range where k < n { paraLook[k] = look }
        }
        let inserted = string.utf16.count
        let fillRun = location > 0 ? runLook[location - 1] : (n > location + length ? runLook[location + length] : nil)
        let fillPara = location > 0 ? paraLook[location - 1] : (n > location + length ? paraLook[location + length] : nil)
        runLook.replaceSubrange(location..<(location + length), with: Array(repeating: fillRun, count: inserted))
        paraLook.replaceSubrange(location..<(location + length), with: Array(repeating: fillPara, count: inserted))
        let ns = NSMutableString(string: t.text)
        ns.replaceCharacters(in: NSRange(location: location, length: length), with: string)
        var out = t
        out.text = ns as String
        var runs: [TextRun] = []
        for (k, look) in runLook.enumerated() {
            guard var r = look else { continue }
            r.start = k
            r.length = 1
            runs.append(r)
        }
        out.runs = TextRuns.merged(runs)
        out.paragraphs = TextParagraphs.runs(text: out.text) { k in k < paraLook.count ? paraLook[k] : nil }
        return out
    }

    /// Turns every paragraph of `t` into a `kind` list item (markers written, numbers counted), or
    /// back into plain paragraphs (markers removed).
    public static func toggledList(_ t: TextObject, _ kind: ListStyle, on: Bool) -> TextObject {
        var out = t
        let looks = TextParagraphs.looks(t.paragraphs, text: t.text)
        // Back to front, so earlier offsets stay valid.
        for (range, look) in looks.reversed() {
            let units = Array(out.text.utf16)
            var end = range.upperBound
            if end > range.lowerBound, [0x0A, 0x0D, 0x2028, 0x2029].contains(units[end - 1]) { end -= 1 }
            let para = String(decoding: units[range.lowerBound..<end], as: UTF16.self)
            let had = look?.list.map { prefixLength(para, list: $0) } ?? 0
            let indent = look?.indent ?? 0
            let want = on ? prefix(kind, indent: indent) : ""
            out = replacing(out, location: range.lowerBound, length: had, with: want)
            // The paragraph's look: list on or off.
            var p = look ?? ParagraphRun(start: 0, length: 0)
            p.list = on ? kind : nil
            if !on { p.checked = nil }
            out.paragraphs = setLook(p, atParagraphStarting: range.lowerBound, in: out)
        }
        let fixed = fixups(text: out.text, looks: TextParagraphs.looks(out.paragraphs, text: out.text))
        for e in fixed { out = replacing(out, location: e.location, length: e.length, with: e.replacement) }
        return out
    }

    /// Paragraph runs of `t` with the paragraph that starts at `start` given `look`.
    public static func setLook(_ look: ParagraphRun, atParagraphStarting start: Int, in t: TextObject) -> [ParagraphRun] {
        let looks = TextParagraphs.looks(t.paragraphs, text: t.text)
        return TextParagraphs.runs(text: t.text) { k in
            guard let entry = looks.first(where: { $0.range.contains(k) || ($0.range.isEmpty && $0.range.lowerBound == k) }) else { return nil }
            return entry.range.lowerBound == start ? look : entry.look
        }
    }

    /// Applies edits from `fixups` to a plain string.
    public static func apply(_ edits: [Edit], to text: String) -> String {
        let s = NSMutableString(string: text)
        for e in edits { s.replaceCharacters(in: NSRange(location: e.location, length: e.length), with: e.replacement) }
        return s as String
    }
}

fileprivate extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Paragraph styles for typed text: Title, Heading 1 to 4, Body, Paragraph, Caption and
/// Overline. The look is written into the
/// runs (size and weight) so it survives any reader; the preset name is kept for the menu's check.
public enum ParagraphPresets {
    public struct Preset: Sendable, Equatable {
        public var id: String
        public var title: String
        public var size: Double
        public var bold: Bool
        public var italic: Bool
        public var uppercase: Bool
    }

    public static let all: [Preset] = [
        Preset(id: "title", title: "Title", size: 34, bold: true, italic: false, uppercase: false),
        Preset(id: "heading1", title: "Heading 1", size: 28, bold: true, italic: false, uppercase: false),
        Preset(id: "heading2", title: "Heading 2", size: 24, bold: true, italic: false, uppercase: false),
        Preset(id: "heading3", title: "Heading 3", size: 20, bold: true, italic: false, uppercase: false),
        Preset(id: "heading4", title: "Heading 4", size: 18, bold: true, italic: false, uppercase: false),
        Preset(id: "body", title: "Body", size: 17, bold: false, italic: false, uppercase: false),
        Preset(id: "paragraph", title: "Paragraph", size: 15, bold: false, italic: false, uppercase: false),
        Preset(id: "caption", title: "Caption", size: 13, bold: false, italic: true, uppercase: false),
        Preset(id: "overline", title: "Overline", size: 12, bold: true, italic: false, uppercase: true),
    ]

    public static func preset(_ id: String?) -> Preset? { all.first { $0.id == id } }

    /// Full-Page Typing's paragraph style picker: `H1`, `H2`, `Body`. The ids are the
    /// heading presets' (informational, FORMAT.md section 4).
    public static let fullPage: [Preset] = [
        Preset(id: "heading1", title: "H1", size: 24, bold: true, italic: false, uppercase: false),
        Preset(id: "heading2", title: "H2", size: 20, bold: true, italic: false, uppercase: false),
        Preset(id: "body", title: "Body", size: 17, bold: false, italic: false, uppercase: false),
    ]

    /// The full-page style a paragraph shows: its preset when it has one of the three, else the one
    /// its size and weight match (a new full page starts as `H1`).
    public static func fullPageStyle(preset: String?, size: Double, bold: Bool) -> Preset {
        if let p = fullPage.first(where: { $0.id == preset }) { return p }
        if bold && size >= 22 { return fullPage[0] }
        if bold && size >= 19 { return fullPage[1] }
        return fullPage[2]
    }
}
