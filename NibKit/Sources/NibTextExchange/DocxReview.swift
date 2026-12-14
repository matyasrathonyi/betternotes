import Foundation
import NibFormat

/// Comments and suggested edits in Word files (FORMAT.md section 11 `comments`, `suggestions`): comments as
/// `commentRangeStart` / `commentRangeEnd` / `commentReference` with `word/comments.xml`, a reply as its own comment
/// on the same range linked to its thread in `word/commentsExtended.xml` (`w15:paraIdParent`, `w15:done` for
/// resolved); pending insertions as `w:ins`, pending deletions as `w:del` with `w:delText`.
enum WordReview {
    static let w14 = "http://schemas.microsoft.com/office/word/2010/wordml"
    static let w15 = "http://schemas.microsoft.com/office/word/2012/wordml"
    static let commentsType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments"
    static let commentsExtendedType = "http://schemas.microsoft.com/office/2011/relationships/commentsExtended"
    /// Word needs an author on every comment and change; Nib's records have none unless they came from Word.
    static let defaultAuthor = "Betternotes"

    /// ` w:date="..."` with fractional seconds (neighbouring changes stay apart), or nothing when there is no date
    /// (the attribute is optional).
    static func dateAttribute(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return " w:date=\"\(f.string(from: d))\""
    }

    static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        return (try? Date(s, strategy: .iso8601))
            ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

extension DocxExport {
    struct Review {
        /// One w:comment: the thread's first comment or one reply.
        struct Entry { var id: Int; var paraID: String; var parent: String?; var text: String; var author: String?; var date: Date?; var done: Bool }

        let records: [String: TextComment]
        let suggestions: [String: TextSuggestion]
        /// The block that holds the end of each comment's anchor.
        let lastBlock: [String: String]
        var current = ""
        var open: [String] = []
        var closed = Set<String>()
        var threads: [String: [Int]] = [:]
        var entries: [Entry] = []
        var nextID = 0
        var nextPara = 1

        init(_ doc: TextDocument) {
            records = doc.comments
            suggestions = doc.suggestions
            var last: [String: String] = [:]
            for (id, spans) in doc.commentAnchors { if let s = spans.last { last[id] = s.blockID } }
            lastBlock = last
        }

        mutating func enter(_ blockID: String) { current = blockID }

        private mutating func paraID() -> String {
            defer { nextPara += 1 }
            return String(format: "%08X", nextPara)
        }

        /// The thread's Word ids, made the first time it is anchored.
        private mutating func thread(_ id: String) -> [Int] {
            if let t = threads[id] { return t }
            guard let c = records[id] else { return [] }
            var ids: [Int] = []
            let parentPara = paraID()
            entries.append(Entry(id: nextID, paraID: parentPara, parent: nil, text: c.text, author: c.author, date: c.created, done: c.resolved))
            ids.append(nextID)
            nextID += 1
            for (_, reply) in c.orderedReplies {
                entries.append(Entry(id: nextID, paraID: paraID(), parent: parentPara, text: reply.text, author: reply.author,
                                     date: reply.created, done: c.resolved))
                ids.append(nextID)
                nextID += 1
            }
            threads[id] = ids
            return ids
        }

        mutating func starts(_ ids: [String]) -> String {
            var out = ""
            for id in ids where !open.contains(id) && !closed.contains(id) && records[id] != nil {
                open.append(id)
                for n in thread(id) { out += "<w:commentRangeStart w:id=\"\(n)\"/>" }
            }
            return out
        }

        /// Closes the comments that end after this stretch: not in a later stretch of this paragraph, and this is
        /// the last paragraph they mark.
        mutating func ends(after ids: [String], later: [[String]]) -> String {
            var out = ""
            for id in ids where open.contains(id) && lastBlock[id] == current && !later.contains(where: { $0.contains(id) }) {
                out += close(id)
            }
            return out
        }

        mutating func closeAll() -> String { open.map { close($0) }.joined() }

        private mutating func close(_ id: String) -> String {
            open.removeAll { $0 == id }
            closed.insert(id)
            let ids = threads[id] ?? []
            return ids.map { "<w:commentRangeEnd w:id=\"\($0)\"/>" }.joined()
                + ids.map { "<w:r><w:commentReference w:id=\"\($0)\"/></w:r>" }.joined()
        }

        /// The opening tag of a tracked change for suggestion `id`.
        mutating func change(_ kind: String, _ id: String) -> String {
            defer { nextID += 1 }
            let s = suggestions[id]
            return "<w:\(kind) w:id=\"\(nextID)\" w:author=\"\(WordML.escape(s?.author ?? WordReview.defaultAuthor))\""
                + WordReview.dateAttribute(s?.created) + ">"
        }

        var contentTypes: String {
            guard !entries.isEmpty else { return "" }
            return "<Override PartName=\"/word/comments.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml\"/>"
                + "<Override PartName=\"/word/commentsExtended.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.commentsExtended+xml\"/>"
        }

        var relationships: [(String, String)] {
            entries.isEmpty ? [] : [(WordReview.commentsType, "comments.xml"), (WordReview.commentsExtendedType, "commentsExtended.xml")]
        }

        var parts: [(String, String)] {
            guard !entries.isEmpty else { return [] }
            var comments = Writer.xmlHead + "<w:comments xmlns:w=\"\(WordML.w)\" xmlns:w14=\"\(WordReview.w14)\" xmlns:mc=\"\(WordML.markupCompatibility)\" mc:Ignorable=\"w14\">"
            for e in entries {
                let author = e.author ?? WordReview.defaultAuthor
                comments += "<w:comment w:id=\"\(e.id)\" w:author=\"\(WordML.escape(author))\"\(WordReview.dateAttribute(e.date))"
                    + " w:initials=\"\(WordML.escape(String(author.prefix(1))))\">"
                let lines = e.text.components(separatedBy: "\n")
                for (i, line) in lines.enumerated() {
                    let para = i == lines.count - 1 ? " w14:paraId=\"\(e.paraID)\" w14:textId=\"77777777\"" : ""
                    comments += "<w:p\(para)><w:r><w:t xml:space=\"preserve\">\(WordML.escape(line))</w:t></w:r></w:p>"
                }
                comments += "</w:comment>"
            }
            comments += "</w:comments>"
            var ex = Writer.xmlHead + "<w15:commentsEx xmlns:w15=\"\(WordReview.w15)\">"
            for e in entries {
                ex += "<w15:commentEx w15:paraId=\"\(e.paraID)\"" + (e.parent.map { " w15:paraIdParent=\"\($0)\"" } ?? "")
                    + " w15:done=\"\(e.done ? 1 : 0)\"/>"
            }
            ex += "</w15:commentsEx>"
            return [("word/comments.xml", comments), ("word/commentsExtended.xml", ex)]
        }
    }
}

/// A Word file's comments as Nib threads: each top-level comment is a thread keyed by a new id; a comment whose
/// `commentsExtended` entry names a parent is a reply in that thread (its range marks nothing more).
struct WordComments {
    struct Item { var wordID: String; var text: String; var author: String?; var date: Date?; var paraID: String? }

    /// Word comment id to the thread's Nib id (replies map to their thread's).
    var thread: [String: String] = [:]
    /// A thread's own Word id: only its range end closes the anchor.
    var parentWordID: [String: String] = [:]
    var items: [Item] = []
    var parentOf: [String: String] = [:]   // Word id of a reply to Word id of its thread's first comment
    var done: [String: Bool] = [:]          // Word id to resolved

    init(comments: XNode?, extended: XNode?) {
        guard let comments else { return }
        var byPara: [String: String] = [:]
        for c in comments.children(WordML.w, "comment") {
            guard let id = c.attr("id") else { continue }
            let paragraphs = c.descendants(WordML.w, "p")
            let text = paragraphs.map { p in
                p.descendants(WordML.w, "t").map(\.text).joined()
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let para = paragraphs.last?.attr("paraId", prefix: "w14")
            if let para { byPara[para] = id }
            items.append(Item(wordID: id, text: text, author: c.attr("author").flatMap { $0.isEmpty ? nil : $0 },
                              date: WordReview.parseDate(c.attr("date")), paraID: para))
        }
        if let extended {
            for e in extended.children where e.name == "commentEx" {
                guard let para = e.attr("paraId"), let id = byPara[para] else { continue }
                if let parent = e.attr("paraIdParent").flatMap({ byPara[$0] }), parent != id { parentOf[id] = parent }
                done[id] = e.attr("done") == "1"
            }
        }
        // A reply's parent may itself be a reply in some files: follow to the top. Each comment's top is kept, so a
        // long chain of replies is walked once, not once a reply (20,000 chained replies took 47 s).
        var tops: [String: String] = [:]
        func root(_ id: String) -> String {
            var x = id, seen = Set<String>(), path: [String] = []
            while tops[x] == nil, let p = parentOf[x], !seen.contains(p) { seen.insert(x); path.append(x); x = p }
            let top = tops[x] ?? x
            for y in path { tops[y] = top }
            return top
        }
        var nibID: [String: String] = [:]
        for item in items where parentOf[item.wordID] == nil {
            let n = UUID().uuidString
            nibID[item.wordID] = n
            parentWordID[n] = item.wordID
        }
        for item in items { thread[item.wordID] = nibID[root(item.wordID)] }
    }

    /// The threads, with the quote taken from the text they mark in `doc`.
    func records(in doc: TextDocument) -> [String: TextComment] {
        var out: [String: TextComment] = [:]
        // Once for all threads: `anchoredText` reads the whole document on each call.
        let anchors = doc.commentAnchors
        func quote(_ id: String) -> String {
            let text = (anchors[id] ?? []).map { span in
                (doc.blocks[span.block].text as NSString).substring(with: NSRange(location: span.range.lowerBound, length: span.range.count))
            }.joined(separator: "\n")
            return String(text.prefix(500))
        }
        for item in items where parentOf[item.wordID] == nil {
            guard let id = thread[item.wordID] else { continue }
            out[id] = TextComment(text: item.text, created: item.date, author: item.author, resolved: done[item.wordID] ?? false,
                                  quote: quote(id))
        }
        for item in items {
            guard parentOf[item.wordID] != nil, let id = thread[item.wordID], out[id] != nil else { continue }
            out[id]?.replies[UUID().uuidString] = TextCommentReply(text: item.text, created: item.date, author: item.author)
        }
        return out
    }
}
