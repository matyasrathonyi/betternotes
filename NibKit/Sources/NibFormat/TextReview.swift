import Foundation

// Comments on text documents (FORMAT.md section 11, `comments`). Anchors are run fields inside the blocks, so they move
// with the text they mark and merge with their block; the records are a document field keyed by id, so two devices'
// comments and replies merge per id.

/// One comment thread: the first comment, its replies and its state.
public struct TextComment: Codable, Sendable, Hashable {
    public var text: String
    public var created: Date?
    public var author: String?
    public var resolved: Bool
    /// The anchored text when the comment was made: shown when the anchor's text is gone.
    public var quote: String
    public var replies: [String: TextCommentReply]
    public var extra: JSONObject

    public init(text: String, created: Date? = .nibNow(), author: String? = nil, resolved: Bool = false, quote: String = "",
                replies: [String: TextCommentReply] = [:], extra: JSONObject = [:]) {
        self.text = text
        self.created = created
        self.author = author
        self.resolved = resolved
        self.quote = quote
        self.replies = replies
        self.extra = extra
    }

    /// The replies oldest first (ties by id, so the order is the same on every device).
    public var orderedReplies: [(id: String, reply: TextCommentReply)] {
        replies.map { ($0.key, $0.value) }.sorted {
            let a = $0.1.created ?? .distantPast, b = $1.1.created ?? .distantPast
            return a != b ? a < b : $0.0 < $1.0
        }
    }

    enum CodingKeys: String, KnownKeys { case text, created, author, resolved, quote, replies }

    // Every field reads leniently: a value of the wrong type reads as absent, so any object is a comment.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        created = (try? c.decodeIfPresent(Date.self, forKey: .created)) ?? nil
        author = (try? c.decodeIfPresent(String.self, forKey: .author)) ?? nil
        resolved = (try? c.decodeIfPresent(Bool.self, forKey: .resolved)) ?? false
        quote = (try? c.decodeIfPresent(String.self, forKey: .quote)) ?? ""
        let raw = (try? c.decodeIfPresent([String: LenientObject<TextCommentReply>].self, forKey: .replies)) ?? nil
        replies = (raw ?? [:]).compactMapValues(\.value)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(created, forKey: .created)
        try c.encodeIfPresent(author, forKey: .author)
        if resolved { try c.encode(true, forKey: .resolved) }
        if !quote.isEmpty { try c.encode(quote, forKey: .quote) }
        if !replies.isEmpty { try c.encode(replies, forKey: .replies) }
        try encoder.encodeUnknownFields(extra)
    }
}

public struct TextCommentReply: Codable, Sendable, Hashable {
    public var text: String
    public var created: Date?
    public var author: String?
    public var extra: JSONObject

    public init(text: String, created: Date? = .nibNow(), author: String? = nil, extra: JSONObject = [:]) {
        self.text = text
        self.created = created
        self.author = author
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case text, created, author }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        created = (try? c.decodeIfPresent(Date.self, forKey: .created)) ?? nil
        author = (try? c.decodeIfPresent(String.self, forKey: .author)) ?? nil
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(created, forKey: .created)
        try c.encodeIfPresent(author, forKey: .author)
        try encoder.encodeUnknownFields(extra)
    }
}

/// A value that reads as nil instead of failing the whole container (a record that is not an object).
struct LenientObject<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}

// MARK: Anchors in runs

extension TextRun {
    /// The comments over these characters (`comments`, sorted ids). Empty when none.
    public var commentIDs: [String] {
        get {
            guard case .array(let a)? = extra["comments"] else { return [] }
            return a.compactMap { if case .string(let s) = $0, !s.isEmpty { s } else { nil } }
        }
        set {
            let ids = Array(Set(newValue.filter { !$0.isEmpty })).sorted()
            extra["comments"] = ids.isEmpty ? nil : .array(ids.map { .string($0) })
        }
    }

    /// No formatting and no marks: a run that says nothing.
    public var isPlain: Bool {
        bold == nil && italic == nil && underline == nil && strike == nil && rgba == nil && size == nil && font == nil
            && highlight == nil && link == nil && extra.isEmpty
    }
}

/// Where a comment is anchored: one span per block it marks.
public struct TextAnchorSpan: Sendable, Hashable {
    public var block: Int
    public var blockID: String
    public var range: Range<Int>

    public init(block: Int, blockID: String, range: Range<Int>) {
        self.block = block
        self.blockID = blockID
        self.range = range
    }
}

extension TextDocument {
    /// Each comment's spans, in document order (runs of one comment that touch are joined).
    public var commentAnchors: [String: [TextAnchorSpan]] {
        var out: [String: [TextAnchorSpan]] = [:]
        for (b, block) in blocks.enumerated() where !block.type.isAtomic {
            let length = (block.text as NSString).length
            for run in block.runs.sorted(by: { $0.start < $1.start }) {
                let lower = max(0, min(run.start, length)), upper = max(lower, min(run.start + run.length, length))
                guard upper > lower else { continue }
                for id in run.commentIDs {
                    if var spans = out[id], let last = spans.last, last.block == b, last.range.upperBound >= lower {
                        spans[spans.count - 1].range = last.range.lowerBound ..< max(last.range.upperBound, upper)
                        out[id] = spans
                    } else {
                        out[id, default: []].append(TextAnchorSpan(block: b, blockID: block.id, range: lower ..< upper))
                    }
                }
            }
        }
        return out
    }

    /// The text a comment marks now (spans joined with newlines), or nil when no character carries it.
    public func anchoredText(_ id: String) -> String? {
        guard let spans = commentAnchors[id], !spans.isEmpty else { return nil }
        return spans.map { span in
            let ns = blocks[span.block].text as NSString
            return ns.substring(with: NSRange(location: span.range.lowerBound, length: span.range.count))
        }.joined(separator: "\n")
    }

    /// The comments in reading order: anchored ones by where they start, then those whose text is gone, oldest first.
    public var commentOrder: [String] {
        let anchors = commentAnchors
        func key(_ id: String) -> [Int] { anchors[id]?.first.map { [$0.block, $0.range.lowerBound] } ?? [Int.max, 0] }
        return comments.keys.sorted { a, b in
            let ka = key(a), kb = key(b)
            if ka != kb { return ka.lexicographicallyPrecedes(kb) }
            let ca = comments[a]?.created ?? .distantPast, cb = comments[b]?.created ?? .distantPast
            return ca != cb ? ca < cb : a < b
        }
    }

    /// Keep Both on a conflict copy: the block `id`, now a paragraph of its own, gets comment and suggestion ids of its
    /// own for the marks it shares with another block (a conflict copy carries its original's), each record copied
    /// under the new id with its replies. Resolving or deleting the comment, or accepting the suggestion, in one
    /// paragraph then leaves the other's alone. An id only this block uses stays. The new
    /// ids come from the old id and the block's id, so two devices that both keep both make the same ones.
    public func detachingSharedMarks(ofBlock id: String) -> TextDocument {
        guard let b = blocks.firstIndex(where: { $0.id == id }) else { return self }
        var elsewhere = Set<String>()
        for (k, block) in blocks.enumerated() where k != b {
            for run in block.runs {
                elsewhere.formUnion(run.commentIDs)
                run.suggestInsert.map { _ = elsewhere.insert($0) }
                run.suggestDelete.map { _ = elsewhere.insert($0) }
            }
        }
        let suffix = "-" + TextMerge.hex8(id)
        func moved(_ mark: String) -> String { elsewhere.contains(mark) ? mark + suffix : mark }
        var out = self
        for r in out.blocks[b].runs.indices {
            var run = out.blocks[b].runs[r]
            let ids = run.commentIDs
            for old in ids where elsewhere.contains(old) {
                if let record = comments[old], out.comments[moved(old)] == nil { out.comments[moved(old)] = record }
            }
            run.commentIDs = ids.map(moved)
            for old in [run.suggestInsert, run.suggestDelete].compactMap({ $0 }) where elsewhere.contains(old) {
                if let record = suggestions[old], out.suggestions[moved(old)] == nil { out.suggestions[moved(old)] = record }
            }
            run.suggestInsert = run.suggestInsert.map(moved)
            run.suggestDelete = run.suggestDelete.map(moved)
            out.blocks[b].runs[r] = run
        }
        return out
    }

    /// The document with every comment mark whose record is missing taken out of the runs (a deleted comment's marks
    /// that an undo put back). Runs left with nothing else go.
    public func droppingOrphanCommentMarks() -> TextDocument {
        var out = self
        for b in out.blocks.indices {
            guard out.blocks[b].runs.contains(where: { !$0.commentIDs.isEmpty }) else { continue }
            out.blocks[b].runs = out.blocks[b].runs.compactMap { run in
                let ids = run.commentIDs
                guard !ids.isEmpty else { return run }
                let kept = ids.filter { comments[$0] != nil }
                guard kept != ids else { return run }
                var r = run
                r.commentIDs = kept
                return r.isPlain ? nil : r
            }
        }
        return out
    }
}

/// The editor's rule for comment marks on typed text: typing carries a comment only between two characters that both
/// carry it, so typing inside a commented range grows it and typing at either end does not.
public enum TextCommentTyping {
    public static func ids(before: [String], after: [String]) -> [String] {
        let b = Set(before)
        return after.filter { b.contains($0) }.sorted()
    }
}
