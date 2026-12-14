import Foundation
import NibFormat

/// Switching an edited Markdown note back to a text document: the note converts as it reads now, and the formatting
/// of the document it was switched from (`kept`) is put back where it still fits. A paragraph whose text and kind are
/// unchanged takes the kept paragraph whole (its fonts, sizes, colours, alignment, spacing, comment and suggestion
/// marks); the page setup and the Markdown typing mode come back too. What could not be put back is counted, so the
/// person is told.
public enum KeptFormatting {
    public struct Result: Sendable {
        public var document: TextDocument
        /// Formatted paragraphs of the kept document whose text changed or went: their formatting is not back.
        public var paragraphsNotRestored: Int
        /// Comment threads whose marked text changed or went.
        public var commentsDropped: Int
        /// Suggested edits whose marked text changed or went.
        public var suggestionsDropped: Int

        /// One line for the person; nil when everything came back.
        public var summary: String? {
            var parts: [String] = []
            func count(_ n: Int, _ one: String, _ many: String) { if n > 0 { parts.append(n == 1 ? "1 \(one)" : "\(n) \(many)") } }
            count(paragraphsNotRestored, "edited paragraph lost its formatting", "edited paragraphs lost their formatting")
            count(commentsDropped, "comment was removed", "comments were removed")
            count(suggestionsDropped, "suggestion was removed", "suggestions were removed")
            guard !parts.isEmpty else { return nil }
            let list = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
            return list.prefix(1).uppercased() + list.dropFirst() + "."
        }
    }

    /// The Markdown kind a block reads back as: what tells two blocks of the same text apart in a note.
    static func markdownKind(_ type: TextBlockType) -> TextBlockType {
        switch type {
        case .title: .heading1
        case .subtitle: .paragraph
        case .toggle: .bullet
        default: type
        }
    }

    static func hasFormatting(_ b: TextBlock) -> Bool {
        !b.runs.isEmpty || !b.paragraphFormat.isEmpty || markdownKind(b.type) != b.type || b.cellFormats != nil
            || b.columnWidths != nil
    }

    public static func reapply(kept: TextDocument, onto converted: TextDocument) -> Result {
        var out = converted
        out.page = kept.page
        out.markdownTyping = kept.markdownTyping
        out.defaultFont = kept.defaultFont
        // Kept blocks by text, in order: each is taken at most once, the first unused one of the same kind.
        var pool: [String: [Int]] = [:]
        for (i, b) in kept.blocks.enumerated() where !b.type.isAtomic || b.type == .divider {
            pool[b.text, default: []].append(i)
        }
        var used = Set<Int>()
        for i in out.blocks.indices {
            let b = out.blocks[i]
            guard let candidates = pool[b.text],
                  let k = candidates.first(where: { !used.contains($0) && markdownKind(kept.blocks[$0].type) == markdownKind(b.type) })
            else { continue }
            used.insert(k)
            var taken = kept.blocks[k]
            taken.sync = nil
            taken.conflict = nil
            // The first block stays the title the note gave (a text document opens with its title).
            if i == 0, b.type == .title { taken.type = .title }
            out.blocks[i] = taken
        }
        // Ids stay unique: a kept id the converted blocks already use elsewhere gets a new one.
        var seen = Set<String>()
        for i in out.blocks.indices {
            if seen.contains(out.blocks[i].id) { out.blocks[i].id = UUID().uuidString }
            seen.insert(out.blocks[i].id)
        }
        let notRestored = kept.blocks.indices.filter { !used.contains($0) && hasFormatting(kept.blocks[$0]) }.count
        // Comment and suggestion records whose marks came back with their blocks.
        var commentIDs = Set<String>(), suggestionIDs = Set<String>()
        for block in out.blocks {
            for run in block.runs {
                commentIDs.formUnion(run.commentIDs)
                if let s = run.suggestInsert { suggestionIDs.insert(s) }
                if let s = run.suggestDelete { suggestionIDs.insert(s) }
            }
        }
        out.comments = kept.comments.filter { commentIDs.contains($0.key) }
        out.suggestions = kept.suggestions.filter { suggestionIDs.contains($0.key) }
        return Result(document: out, paragraphsNotRestored: notRestored,
                      commentsDropped: kept.comments.count - out.comments.count,
                      suggestionsDropped: kept.suggestions.count - out.suggestions.count)
    }
}

public extension TextDocument {
    /// What a switch to a Markdown note does not carry over, in plain words, in a fixed order; empty when nothing is
    /// lost. (The document itself is kept: switching back before editing the note restores it all.)
    var markdownLosses: [String] {
        var fonts = false, colours = false, layout = false, subtitles = false, toggles = false, columns = false
        var toc = false, breaks = false, widths = false
        func scan(_ blocks: [TextBlock]) {
            for b in blocks {
                for r in b.runs {
                    if r.font != nil || r.size != nil { fonts = true }
                    if r.rgba != nil || r.highlight != nil { colours = true }
                }
                if !b.paragraphFormat.isEmpty { layout = true }
                for row in b.cellFormats ?? [] {
                    for cell in row {
                        if cell.align != nil { layout = true }
                        for r in cell.runs {
                            if r.font != nil || r.size != nil { fonts = true }
                            if r.rgba != nil || r.highlight != nil { colours = true }
                        }
                    }
                }
                if b.columnWidths != nil { widths = true }
                switch b.type {
                case .subtitle: subtitles = true
                case .toggle: toggles = true
                case .columns: columns = true
                case .toc: toc = true
                case .pageBreak: breaks = true
                default: break
                }
                for column in b.columns ?? [] { scan(column) }
            }
        }
        scan(blocks)
        var out: [String] = []
        if fonts { out.append("Fonts and text sizes") }
        if colours { out.append("Text colours and highlights") }
        if layout { out.append("Alignment, line spacing and indents") }
        if widths { out.append("Table column widths") }
        if subtitles { out.append("Subtitles (become plain text)") }
        if toggles { out.append("Toggle lists (become bullets)") }
        if columns { out.append("Columns") }
        if toc { out.append("Table of contents") }
        if breaks { out.append("Page breaks") }
        if !page.isEmpty { out.append("Page setup (paper, margins, headers and footers)") }
        if !comments.isEmpty { out.append(comments.count == 1 ? "1 comment" : "\(comments.count) comments") }
        if !suggestions.isEmpty { out.append(suggestions.count == 1 ? "1 suggested edit" : "\(suggestions.count) suggested edits") }
        return out
    }
}
