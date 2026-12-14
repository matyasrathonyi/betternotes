import Foundation

/// Rename and move keep links working. Pure: the app reads each file, calls `rewrite`, and saves the result
/// through the editor's save path.
///
/// Only the target part of a link changes (`[[Old#Heading|alias]]` becomes `[[New#Heading|alias]]`); every other
/// byte stays. A link is rewritten only when it pointed at a file before and, unchanged, would point elsewhere (or
/// nowhere) after: links that still resolve to the same file are left as they are.
public enum VaultRename {
    public struct Move: Hashable, Sendable {
        public var from: String
        public var to: String
        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }
    }

    /// Where a path is after the moves.
    public static func map(_ path: String, _ moves: [Move]) -> String {
        moves.first { $0.from == path }?.to ?? path
    }

    /// Where a path was before the moves.
    public static func unmap(_ path: String, _ moves: [Move]) -> String {
        moves.first { $0.to == path }?.from ?? path
    }

    /// The index after the moves.
    public static func after(_ before: VaultIndex, _ moves: [Move]) -> VaultIndex {
        var idx = before
        for m in moves { idx.move(m.from, to: m.to) }
        return idx
    }

    /// The notes (paths after the moves) whose links may need rewriting, with how many links each.
    /// Links that pointed at a moved file but cannot name it any more (a name holding `#`, `|`, `[` or `]`): they
    /// break whatever the person answers, so the prompt says so.
    public static func blocked(before: VaultIndex, after: VaultIndex, moves: [Move]) -> Int {
        var n = 0
        for m in moves {
            for s in before.incoming[m.from] ?? [] {
                let sa = map(s, moves)
                guard let note = after.notes[sa] else { continue }
                for l in note.links {
                    guard before.resolvePath(l.target, kind: l.kind, from: s) == m.from,
                          after.resolvePath(l.target, kind: l.kind, from: sa) != m.to else { continue }
                    if targetText(for: l, to: m.to, from: sa, in: after) == nil { n += 1 }
                }
            }
        }
        return n
    }

    public static func plan(before: VaultIndex, moves: [Move]) -> (after: VaultIndex, files: [String: Int]) {
        let after = after(before, moves)
        var candidates = Set<String>()
        for m in moves {
            for s in before.incoming[m.from] ?? [] { candidates.insert(map(s, moves)) }
            if after.notes[m.to] != nil { candidates.insert(m.to) }
            candidates.formUnion(after.sources(naming: VaultPath.name(of: m.to)))
        }
        var files: [String: Int] = [:]
        for s in candidates {
            guard let note = after.notes[s] else { continue }
            let n = edits(note.links, sourceBefore: unmap(s, moves), sourceAfter: s, before: before, after: after, moves: moves).count
            if n > 0 { files[s] = n }
        }
        return (after, files)
    }

    /// `text` (the note now at `sourceAfter`) with its links rewritten; nil when nothing changes.
    public static func rewrite(_ text: String, sourceAfter: String, before: VaultIndex, after: VaultIndex,
                               moves: [Move]) -> (text: String, links: Int)? {
        let e = edits(in: text, sourceAfter: sourceAfter, before: before, after: after, moves: moves)
        guard !e.isEmpty else { return nil }
        let s = NSMutableString(string: text)
        for edit in e { s.replaceCharacters(in: edit.range, with: edit.text) }
        return (s as String, e.count)
    }

    /// One link target to replace: a UTF-16 range of the text and what goes there (never a line break).
    public struct Edit: Equatable, Sendable {
        public var range: NSRange
        public var text: String
    }

    /// Where a caret or selection goes when `edits` (last first) are applied: text before it that changed length moves
    /// it; a caret inside or at the start of a rewritten target goes to that target's end (never into new text); a
    /// selection that overlaps one grows or shrinks with it. Edits after it leave it where it is.
    public static func selection(_ s: NSRange, after edits: [Edit]) -> NSRange {
        var sel = s
        for e in edits {
            let newLength = (e.text as NSString).length
            let delta = newLength - e.range.length
            if e.range.upperBound <= sel.location {
                sel.location += delta
            } else if sel.length == 0 {
                if sel.location >= e.range.location { sel.location = e.range.location + newLength }
            } else if e.range.location < sel.upperBound {
                let lower = min(sel.location, e.range.location)
                let upper = max(sel.upperBound, e.range.upperBound) + delta
                sel = NSRange(location: lower, length: upper - lower)
            }
        }
        return sel
    }

    /// The link targets of `text` to replace, last first (so each range is still right after the ones applied before
    /// it). An open editor applies them one by one, leaving every other character as it is.
    public static func edits(in text: String, sourceAfter: String, before: VaultIndex, after: VaultIndex,
                             moves: [Move]) -> [Edit] {
        let note = VaultNote(path: sourceAfter, text: text)
        return edits(note.links, sourceBefore: unmap(sourceAfter, moves), sourceAfter: sourceAfter, before: before,
                     after: after, moves: moves)
            .map { Edit(range: $0.0, text: $0.1) }
            .sorted { $0.range.location > $1.range.location }
    }

    static func edits(_ links: [VaultLink], sourceBefore: String, sourceAfter: String, before: VaultIndex,
                      after: VaultIndex, moves: [Move]) -> [(NSRange, String)] {
        var out: [(NSRange, String)] = []
        for l in links {
            // An empty target (`[[#Heading]]`) is the note itself wherever it goes.
            guard !l.target.trimmingCharacters(in: .whitespaces).isEmpty,
                  let was = before.resolvePath(l.target, kind: l.kind, from: sourceBefore) else { continue }
            let want = map(was, moves)
            let moved = want != was || sourceAfter != sourceBefore
            if l.kind == .markdown, moved,
               let relBefore = VaultPath.normalize(VaultPath.join(VaultPath.folder(of: sourceBefore), l.target)),
               before.exactPath(relBefore) == was {
                // A relative Markdown link stays a relative path that other tools (GitHub, a static site) follow, not
                // only one that resolves by name.
                let rel = VaultPath.normalize(VaultPath.join(VaultPath.folder(of: sourceAfter), l.target))
                if let rel, after.exactPath(rel) == want { continue }
            } else if after.resolvePath(l.target, kind: l.kind, from: sourceAfter) == want {
                continue
            }
            guard let text = targetText(for: l, to: want, from: sourceAfter, in: after) else { continue }
            out.append((l.targetRange.ns, text))
        }
        return out
    }

    /// The target text that makes `link` point at `path` from `source`, in the link's own form; nil when no text
    /// can (a name a wikilink cannot hold).
    static func targetText(for link: VaultLink, to path: String, from source: String, in index: VaultIndex) -> String? {
        switch link.kind {
        case .markdown:
            let rel = relativePath(from: VaultPath.folder(of: source), to: path)
            let raw = rel.addingPercentEncoding(withAllowedCharacters: markdownAllowed) ?? rel
            guard index.resolvePath(rel, kind: .markdown, from: source) == path else { return nil }
            return raw
        case .wikilink, .embed:
            var text = index.linkText(to: path, from: source)
            // A link that spelled out `.md` keeps it.
            if VaultPath.isNote(path), VaultPath.fold(link.target).hasSuffix(".md") { text += ".md" }
            // Characters a wikilink target cannot hold.
            if text.contains(where: { "|#[]\n\r".contains($0) }) { return nil }
            guard index.resolvePath(text, kind: link.kind, from: source) == path else { return nil }
            // The written link must parse back to this target.
            let probe = VaultNote(path: source, text: "[[" + text + "]]")
            guard probe.links.count == 1, probe.links[0].target == text else { return nil }
            return text
        }
    }

    /// Path characters a Markdown link destination keeps as they are (space and parentheses are encoded).
    static let markdownAllowed: CharacterSet = {
        var c = CharacterSet.urlPathAllowed
        // `:` would read as a URL scheme.
        c.remove(charactersIn: "():")
        return c
    }()

    /// `to` relative to `folder`: `../` for each folder to leave.
    public static func relativePath(from folder: String, to path: String) -> String {
        let a = folder.split(separator: "/").map(String.init)
        let b = path.split(separator: "/").map(String.init)
        var i = 0
        while i < a.count, i < b.count - 1, a[i] == b[i] { i += 1 }
        return (Array(repeating: "..", count: a.count - i) + b[i...]).joined(separator: "/")
    }
}
