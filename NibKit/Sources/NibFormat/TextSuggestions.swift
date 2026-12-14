import Foundation

// Suggested edits on text documents (FORMAT.md section 11, `suggestions`). The marks are run fields inside the blocks
// (`suggestInsert`, `suggestDelete`: the suggestion's id), so the kind travels with the text; the records are a
// document field keyed by id holding only when and by whom.

public struct TextSuggestion: Codable, Sendable, Hashable {
    public var created: Date?
    public var author: String?
    public var extra: JSONObject

    public init(created: Date? = .nibNow(), author: String? = nil, extra: JSONObject = [:]) {
        self.created = created
        self.author = author
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case created, author }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        created = (try? c.decodeIfPresent(Date.self, forKey: .created)) ?? nil
        author = (try? c.decodeIfPresent(String.self, forKey: .author)) ?? nil
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(created, forKey: .created)
        try c.encodeIfPresent(author, forKey: .author)
        try encoder.encodeUnknownFields(extra)
    }
}

public enum TextSuggestionKind: String, Sendable, Hashable { case insert, delete }

extension TextRun {
    /// The suggestion that inserted these characters (`suggestInsert`), pending until accepted.
    public var suggestInsert: String? {
        get { if case .string(let s)? = extra["suggestInsert"], !s.isEmpty { s } else { nil } }
        set { extra["suggestInsert"] = newValue.flatMap { $0.isEmpty ? nil : .string($0) } }
    }

    /// The suggestion that deletes these characters (`suggestDelete`): they stay until it is accepted.
    public var suggestDelete: String? {
        get { if case .string(let s)? = extra["suggestDelete"], !s.isEmpty { s } else { nil } }
        set { extra["suggestDelete"] = newValue.flatMap { $0.isEmpty ? nil : .string($0) } }
    }
}

/// One suggestion as the panel lists it.
public struct TextSuggestionSpan: Sendable, Hashable {
    public var id: String
    public var kind: TextSuggestionKind
    public var block: Int
    public var range: Range<Int>
}

extension TextDocument {
    /// Every suggestion mark in document order (touching runs of one id joined).
    public var suggestionSpans: [TextSuggestionSpan] {
        var out: [TextSuggestionSpan] = []
        for (b, block) in blocks.enumerated() where !block.type.isAtomic {
            let length = (block.text as NSString).length
            var spans: [TextSuggestionSpan] = []
            for run in block.runs {
                let lower = max(0, min(run.start, length)), upper = max(lower, min(run.start + run.length, length))
                guard upper > lower else { continue }
                if let id = run.suggestInsert { spans.append(TextSuggestionSpan(id: id, kind: .insert, block: b, range: lower ..< upper)) }
                if let id = run.suggestDelete { spans.append(TextSuggestionSpan(id: id, kind: .delete, block: b, range: lower ..< upper)) }
            }
            spans.sort { $0.range.lowerBound != $1.range.lowerBound ? $0.range.lowerBound < $1.range.lowerBound : $0.kind.rawValue < $1.kind.rawValue }
            for s in spans {
                if let last = out.last, last.block == b, last.id == s.id, last.kind == s.kind, last.range.upperBound >= s.range.lowerBound {
                    out[out.count - 1].range = last.range.lowerBound ..< max(last.range.upperBound, s.range.upperBound)
                } else {
                    out.append(s)
                }
            }
        }
        return out
    }

    public var hasSuggestions: Bool { blocks.contains { $0.runs.contains { $0.suggestInsert != nil || $0.suggestDelete != nil } } }

    /// The document with the suggestions in `ids` (all when nil) accepted or rejected: an accepted insertion and a
    /// rejected deletion lose their mark; a rejected insertion and an accepted deletion lose their text. Records of
    /// suggestions with no mark left go.
    public func resolvingSuggestions(_ ids: Set<String>? = nil, accept: Bool) -> TextDocument {
        var out = self
        for b in out.blocks.indices where !out.blocks[b].type.isAtomic {
            var block = out.blocks[b]
            guard block.runs.contains(where: { $0.suggestInsert != nil || $0.suggestDelete != nil }) else { continue }
            func hit(_ id: String?) -> Bool { id.map { ids?.contains($0) ?? true } ?? false }
            var removals: [Range<Int>] = []
            for run in block.runs {
                let r = run.start ..< run.start + run.length
                if hit(run.suggestInsert), !accept { removals.append(r) }
                if hit(run.suggestDelete), accept { removals.append(r) }
            }
            block.runs = block.runs.compactMap { run in
                var r = run
                if hit(r.suggestInsert) { r.suggestInsert = nil }
                if hit(r.suggestDelete) { r.suggestDelete = nil }
                return r.isPlain ? nil : r
            }
            let (text, runs) = TextRunEdit.removing(removals, from: block.text, runs: block.runs)
            block.text = text
            block.runs = runs
            out.blocks[b] = block
        }
        out.suggestions = out.prunedSuggestionRecords()
        return out
    }

    /// The text as it was before any suggestion: what export draws unless asked to show suggestions.
    public var withoutSuggestions: TextDocument { hasSuggestions ? resolvingSuggestions(accept: false) : self }

    /// The document with its suggestions drawn as plain formatting, for an export that shows them (PDF with
    /// Suggestions): insertions underlined in green, deletions struck in red. Not for saving.
    public var markingSuggestions: TextDocument {
        guard hasSuggestions else { return self }
        var out = self
        let green = RGBA(hex: "#1E8E3E"), red = RGBA(hex: "#D93025")
        for b in out.blocks.indices {
            for r in out.blocks[b].runs.indices {
                if out.blocks[b].runs[r].suggestInsert != nil {
                    out.blocks[b].runs[r].underline = true
                    out.blocks[b].runs[r].rgba = green
                } else if out.blocks[b].runs[r].suggestDelete != nil {
                    out.blocks[b].runs[r].strike = true
                    out.blocks[b].runs[r].rgba = red
                }
            }
        }
        return out
    }

    /// The records that still have a mark.
    public func prunedSuggestionRecords() -> [String: TextSuggestion] {
        guard !suggestions.isEmpty else { return [:] }
        var used = Set<String>()
        for block in blocks { for run in block.runs { run.suggestInsert.map { used.insert($0) }; run.suggestDelete.map { used.insert($0) } } }
        return suggestions.filter { used.contains($0.key) }
    }
}

/// Removing character ranges from a block's text, its runs following (as an attributed string moves its attributes).
public enum TextRunEdit {
    public static func removing(_ ranges: [Range<Int>], from text: String, runs: [TextRun]) -> (String, [TextRun]) {
        guard !ranges.isEmpty else { return (text, runs) }
        let ns = NSMutableString(string: text)
        // Merge overlapping ranges, then remove from the end.
        var merged: [Range<Int>] = []
        for r in ranges.map({ max(0, min($0.lowerBound, ns.length)) ..< max(0, min($0.upperBound, ns.length)) })
            .filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, last.upperBound >= r.lowerBound {
                merged[merged.count - 1] = last.lowerBound ..< max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        var out = runs
        for r in merged.reversed() {
            ns.deleteCharacters(in: NSRange(location: r.lowerBound, length: r.count))
            out = out.compactMap { run in
                var x = run
                let s = run.start, e = run.start + run.length
                func map(_ p: Int) -> Int { p <= r.lowerBound ? p : p >= r.upperBound ? p - r.count : r.lowerBound }
                x.start = map(s)
                x.length = map(e) - x.start
                return x.length > 0 ? x : nil
            }
        }
        return (ns as String, out)
    }
}
