import Foundation

/// The tags of a Markdown note as Obsidian reads them, and the library's way of adding and removing one.
///
/// Reading: the frontmatter's `tags` (or `tag`) property, a list or a scalar split at commas and spaces, plus every
/// inline `#tag` the parser finds (none inside code, math, comments or the frontmatter). A leading `#` in the
/// frontmatter is dropped, as Obsidian does.
///
/// Writing (only when the person adds or removes a tag from the library's Tags sheet): the frontmatter
/// `tags` list, through `MDFrontmatter.setItems`, so every other byte of the note stays as it was. A block list stays
/// a block list and a flow list stays a flow list; a scalar or an empty `tags:` becomes a block list, as Obsidian's
/// Properties writes it. New tags go into `tags`, never the singular `tag` Obsidian 1.9 stopped reading (a note that has
/// only `tag:` gets a `tags` property). A note without frontmatter gets one at its start holding the list. An inline
/// `#tag` in the text is never edited: removing a tag that is also written in the text leaves it there (`Removal`).
public enum MarkdownTags {
    /// Case folded, as Obsidian compares tags (`Work` and `work` are one tag).
    public static func fold(_ tag: String) -> String {
        tag.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    /// Whether `tag` (or a tag nested below it) is `filter`: `project` matches `project` and `project/alpha`.
    public static func matches(_ tag: String, filter: String) -> Bool {
        let t = fold(tag), f = fold(filter)
        return t == f || t.hasPrefix(f + "/")
    }

    /// What a person typed as a tag, made into one Obsidian reads: leading `#` dropped, white space inside turned to
    /// `-`, characters a tag cannot hold dropped, slashes at the ends and doubled slashes dropped. nil when nothing is
    /// left or only digits are (Obsidian does not read `#2026` as a tag).
    public static func normalized(_ typed: String) -> String? {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("#") { s.removeFirst() }
        var out = ""
        var lastWasSpace = false
        for ch in s {
            if ch.isWhitespace {
                lastWasSpace = true
                continue
            }
            if lastWasSpace, !out.isEmpty { out.append("-") }
            lastWasSpace = false
            if isTagCharacter(ch) { out.append(ch) }
        }
        // Control and format characters (C1 controls, zero-width marks) make YAML Obsidian cannot read, or tags that look
        // alike and differ: dropped.
        out = String(String.UnicodeScalarView(out.unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        }))
        let parts = out.split(separator: "/", omittingEmptySubsequences: true)
        let joined = parts.joined(separator: "/")
        guard !joined.isEmpty, !joined.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return joined
    }

    /// The note's own line ending: the one most lines use; `fallback` for a note of one line.
    static func lineEnding(of text: String, fallback: String) -> String {
        let u = Array(text.utf16)
        guard u.contains(10) || u.contains(13) else { return fallback }
        return MarkdownFileText.string(for: MarkdownFileText.dominantLineEnding(u))
    }

    /// The characters the parser reads inside an inline tag (MarkdownInline `tag(at:)`): ASCII letters and digits,
    /// `_`, `-`, `/`, and anything outside ASCII.
    static func isTagCharacter(_ ch: Character) -> Bool {
        guard ch.isASCII else { return true }
        return ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "/"
    }

    /// A note's tags, without `#`, in the order they appear: the frontmatter's first, then the text's.
    public struct Found: Equatable, Sendable {
        public var frontmatter: [String]
        public var inline: [String]

        public init(frontmatter: [String] = [], inline: [String] = []) {
            self.frontmatter = frontmatter
            self.inline = inline
        }

        /// Every tag once (case folded), first spelling kept.
        public var all: [String] {
            var seen = Set<String>()
            return (frontmatter + inline).filter { seen.insert(MarkdownTags.fold($0)).inserted }
        }
    }

    public static func tags(in text: String) -> Found { tags(in: MarkdownDocument(text)) }

    public static func tags(in doc: MarkdownDocument) -> Found {
        var found = Found()
        let u = doc.units
        for (i, b) in doc.blocks.enumerated() {
            if i == 0, b.kind == .frontmatter {
                let fm = MDFrontmatter.parse(u, block: b.range)
                for p in fm.properties where MDPropertyType.isTagsKey(p.key) {
                    for item in p.items {
                        let name = item.hasPrefix("#") ? String(item.dropFirst()) : item
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        if !trimmed.isEmpty { found.frontmatter.append(trimmed) }
                    }
                }
                continue
            }
            for t in b.tokens where t.kind == .tag {
                let a = b.range.location + t.range.location + 1, z = b.range.location + t.range.location + t.range.length
                if z > a { found.inline.append(String(decoding: u[a..<z], as: UTF16.self)) }
            }
        }
        return found
    }

    /// Why a tag could not be written.
    public enum EditError: Error, Equatable, Sendable {
        /// The frontmatter holds YAML this reader does not edit (the `tags` value is nested or a block scalar, or a
        /// line it cannot place): the note is left as it is.
        case frontmatterNotEditable
        /// Not a tag Obsidian reads.
        case invalidTag
    }

    /// `text` with `tag` added to its frontmatter `tags` list; `text` itself when the note already carries the tag in
    /// its frontmatter (any spelling). A tag written only inline is still added to the frontmatter: the person asked
    /// for it there, and the inline one stays.
    public static func adding(_ tag: String, to text: String, lineEnding fallback: String = "\n") throws -> String {
        guard let tag = normalized(tag) else { throw EditError.invalidTag }
        var doc = MarkdownDocument(text)
        // Already in the frontmatter (in `tags`, or the old `tag` Obsidian 1.9 still shows in its source): the note stays
        // as it is, before anything is added.
        if tags(in: doc).frontmatter.contains(where: { fold($0) == fold(tag) }) { return text }
        let le = lineEnding(of: text, fallback: fallback)
        var current = text
        if MDFrontmatter.of(doc) == nil {
            // A note without frontmatter: one at its start, holding `tags:`, then the list below.
            guard let made = MDFrontmatter.create(key: "tags", lineEnding: le, selection: NSRange(location: 0, length: 0)) else {
                throw EditError.frontmatterNotEditable
            }
            current = made.applied(to: current)
            doc = MarkdownDocument(current)
        }
        guard var fm = MDFrontmatter.of(doc), fm.valid else { throw EditError.frontmatterNotEditable }
        func tagsIndex(_ f: MDFrontmatter) -> Int? { f.properties.firstIndex { $0.key.lowercased() == "tags" } }
        var index = tagsIndex(fm)
        if index == nil {
            guard let added = fm.add(key: "tags", units: doc.units, lineEnding: le, selection: NSRange(location: 0, length: 0)) else {
                throw EditError.frontmatterNotEditable
            }
            current = added.applied(to: current)
            doc = MarkdownDocument(current)
            guard let again = MDFrontmatter.of(doc), again.valid else { throw EditError.frontmatterNotEditable }
            fm = again
            index = tagsIndex(fm)
        }
        guard let index else { throw EditError.frontmatterNotEditable }
        let p = fm.properties[index]
        if case .complex = p.value { throw EditError.frontmatterNotEditable }
        guard let edit = fm.setItems(index, p.allItems + [tag], type: .tags, units: doc.units, lineEnding: le,
                                     selection: NSRange(location: 0, length: 0)) else {
            throw EditError.frontmatterNotEditable
        }
        return edit.applied(to: current)
    }

    /// What removing a tag did.
    public struct Removal: Equatable, Sendable {
        /// The note's new text (the same text when the frontmatter did not hold the tag).
        public var text: String
        /// The tag is still written in the note's text (`#tag`), which this never edits: the note keeps the tag.
        public var stillInline: Bool
        /// A frontmatter list held the tag and it was taken out.
        public var removed: Bool = false
    }

    /// `text` with every spelling of `tag` taken out of its frontmatter `tags` list (an emptied list leaves `tags:`).
    /// Inline `#tag`s in the text stay: `stillInline` says the note still carries it.
    public static func removing(_ tag: String, from text: String, lineEnding fallback: String = "\n") throws -> Removal {
        let doc = MarkdownDocument(text)
        let key = fold(tag.hasPrefix("#") ? String(tag.dropFirst()) : tag)
        let stillInline = tags(in: doc).inline.contains { fold($0) == key }
        guard let fm = MDFrontmatter.of(doc) else { return Removal(text: text, stillInline: stillInline) }
        var current = text
        // Every `tags`/`tag` property, last first, so earlier ranges stay valid.
        let indices = fm.properties.indices.filter { MDPropertyType.isTagsKey(fm.properties[$0].key) }
        guard !indices.isEmpty else { return Removal(text: text, stillInline: stillInline) }
        guard fm.valid else { throw EditError.frontmatterNotEditable }
        let le = lineEnding(of: text, fallback: fallback)
        var removed = false
        for index in indices.reversed() {
            let d = MarkdownDocument(current)
            guard let f = MDFrontmatter.of(d), f.properties.indices.contains(index) else { throw EditError.frontmatterNotEditable }
            let p = f.properties[index]
            func strip(_ s: String) -> String { fold(s.hasPrefix("#") ? String(s.dropFirst()) : s) }
            // A value this reader does not edit (nested items, a block scalar): it may hold the tag, so nothing is changed
            // and the person is told, never a silent no-op.
            if case .complex = p.value { throw EditError.frontmatterNotEditable }
            guard p.items.contains(where: { strip($0) == key }) else { continue }
            let kept: [String]
            if case .scalar = p.value {
                kept = p.items.filter { strip($0) != key }
            } else {
                kept = p.allItems.filter { strip($0) != key }
            }
            guard let edit = f.setItems(index, kept, type: .tags, units: d.units, lineEnding: le,
                                        selection: NSRange(location: 0, length: 0)) else { continue }
            current = edit.applied(to: current)
            removed = true
        }
        return Removal(text: current, stillInline: stillInline, removed: removed)
    }
}

/// Counting tags across many items: case folded together (the first spelling met is
/// shown), a nested tag counting for each of its levels (`a/b` counts for `a` and for `a/b`), each item once per tag.
public enum TagCounts {
    public static func count(_ itemTags: [[String]]) -> [(name: String, count: Int)] {
        var shown: [String: String] = [:]
        var counts: [String: Int] = [:]
        for tags in itemTags {
            var seen = Set<String>()
            for t in tags {
                let parts = t.split(separator: "/")
                for k in parts.indices {
                    let name = parts[...k].joined(separator: "/")
                    let key = MarkdownTags.fold(name)
                    if shown[key] == nil { shown[key] = name }
                    if seen.insert(key).inserted { counts[key, default: 0] += 1 }
                }
            }
        }
        return counts.map { (name: shown[$0.key] ?? $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// A search typed with tags: each `#tag` word (a tag Obsidian reads) is a tag filter, the other words are the text.
public enum TagQuery {
    public static func split(_ text: String) -> (tags: [String], rest: String) {
        var tags: [String] = []
        var rest: [Substring] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            if word.hasPrefix("#"), word.count > 1, !word.dropFirst().hasPrefix("#"),
               let tag = MarkdownTags.normalized(String(word)), MarkdownTags.fold(tag) == MarkdownTags.fold(String(word.dropFirst())) {
                tags.append(tag)
            } else {
                rest.append(word)
            }
        }
        return (tags, rest.joined(separator: " "))
    }
}
