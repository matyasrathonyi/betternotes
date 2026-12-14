import Foundation

/// Where a link points.
public struct VaultTarget: Hashable, Sendable {
    /// The note or attachment, relative to the vault root.
    public var path: String
    /// The heading the subpath named, when found.
    public var heading: VaultHeading?
    /// The block the subpath named (`#^id`), when found.
    public var block: VaultBlockID?
}

/// One backlink: a link in `source` that resolves to the note asked about.
public struct VaultBacklink: Hashable, Sendable {
    public var source: String
    public var link: VaultLink
}

/// The notes of one vault, their links resolved both ways, and their tags. A value: built on a background task,
/// handed to the main actor whole. Updated per file; only links that can resolve differently are resolved again.
///
/// Resolution: a path from the root, then
/// relative to the source; else every file whose path ends with the target, case ignored; the source's own folder
/// wins, else the shortest path. Aliases never resolve a link.
public struct VaultIndex: Sendable {
    public private(set) var notes: [String: VaultNote] = [:]
    public private(set) var attachments: Set<String> = []
    /// Folded path of every note and attachment to its path.
    private var byPath: [String: String] = [:]
    /// Folded file name (with extension) to the paths with that name.
    private var byName: [String: [String]] = [:]
    /// For each source, the resolved path of each of its links (same order as `VaultNote.links`), nil if unresolved.
    public private(set) var targets: [String: [String?]] = [:]
    /// Target path to the notes with at least one link to it.
    public private(set) var incoming: [String: Set<String>] = [:]
    /// Folded file name a link names (with `.md` implied) to the notes holding such a link, resolved or not: a file
    /// that appears or goes with that name may change where those links point.
    private var linksByName: [String: Set<String>] = [:]

    public init() {}

    public init(notes: [VaultNote], attachments: [String] = []) {
        for a in attachments { addName(a) ; self.attachments.insert(a) }
        for n in notes {
            self.notes[n.path] = n
            addName(n.path)
        }
        for n in notes {
            registerLinks(of: n)
            relink(n.path)
        }
    }

    // MARK: Updates

    /// Adds or replaces a note.
    public mutating func upsert(_ note: VaultNote) {
        let path = note.path
        if let old = notes[path] {
            unregisterLinks(of: old)
            notes[path] = note
            registerLinks(of: note)
            relink(path)
            return
        }
        notes[path] = note
        addName(path)
        registerLinks(of: note)
        relinkNamers(of: path)
        relink(path)
    }

    public mutating func remove(_ path: String) {
        if let old = notes.removeValue(forKey: path) {
            unregisterLinks(of: old)
            if let ts = targets.removeValue(forKey: path) {
                for t in Set(ts.compactMap { $0 }) {
                    incoming[t]?.remove(path)
                    if incoming[t]?.isEmpty == true { incoming.removeValue(forKey: t) }
                }
            }
        } else if attachments.remove(path) == nil {
            return
        }
        removeName(path)
        relinkNamers(of: path)
    }

    public mutating func addAttachment(_ path: String) {
        guard !attachments.contains(path) else { return }
        attachments.insert(path)
        addName(path)
        relinkNamers(of: path)
    }

    /// A rename or move: the note's content is unchanged.
    public mutating func move(_ from: String, to: String) {
        if var n = notes[from] {
            remove(from)
            n.path = to
            upsert(n)
        } else if attachments.contains(from) {
            remove(from)
            addAttachment(to)
        }
    }

    private mutating func addName(_ path: String) {
        byPath[VaultPath.fold(path)] = path
        byName[VaultPath.fold(VaultPath.name(of: path)), default: []].append(path)
    }

    private mutating func removeName(_ path: String) {
        byPath.removeValue(forKey: VaultPath.fold(path))
        let key = VaultPath.fold(VaultPath.name(of: path))
        byName[key]?.removeAll { $0 == path }
        if byName[key]?.isEmpty == true { byName.removeValue(forKey: key) }
    }

    private static func nameKeys(_ target: String) -> [String] {
        let t = target.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        let last = VaultPath.fold(VaultPath.name(of: t))
        return last.hasSuffix(".md") ? [last] : [last, last + ".md"]
    }

    private mutating func registerLinks(of n: VaultNote) {
        for l in n.links { for k in Self.nameKeys(l.target) { linksByName[k, default: []].insert(n.path) } }
    }

    private mutating func unregisterLinks(of n: VaultNote) {
        for l in n.links { for k in Self.nameKeys(l.target) { linksByName[k]?.remove(n.path) } }
    }

    /// Resolves the links of every note naming the file at `path` again.
    private mutating func relinkNamers(of path: String) {
        let key = VaultPath.fold(VaultPath.name(of: path))
        for source in linksByName[key] ?? [] where notes[source] != nil { relink(source) }
    }

    private mutating func relink(_ source: String) {
        guard let n = notes[source] else { return }
        let old = Set((targets[source] ?? []).compactMap { $0 })
        let new = n.links.map { resolvePath($0.target, kind: $0.kind, from: source) }
        targets[source] = new
        let now = Set(new.compactMap { $0 })
        for t in old.subtracting(now) {
            incoming[t]?.remove(source)
            if incoming[t]?.isEmpty == true { incoming.removeValue(forKey: t) }
        }
        for t in now.subtracting(old) { incoming[t, default: []].insert(source) }
    }

    // MARK: Resolution

    /// The note or attachment a link target names, seen from `source`. An empty target is the source itself.
    public func resolvePath(_ rawTarget: String, kind: VaultLink.Kind = .wikilink, from source: String) -> String? {
        let target = rawTarget.trimmingCharacters(in: .whitespaces)
        if target.isEmpty { return notes[source] != nil ? source : nil }
        let folded = VaultPath.fold(target)
        let candidates = folded.hasSuffix(".md") ? [target] : [target + ".md", target]
        let sourceFolder = VaultPath.folder(of: source)
        // A path: from the root, then from the source's folder (Markdown links: the other way round).
        if target.contains("/") {
            for c in candidates {
                let rootPath = VaultPath.normalize(c.hasPrefix("/") ? String(c.dropFirst()) : c)
                let relPath = VaultPath.normalize(VaultPath.join(sourceFolder, c))
                let order = kind == .markdown ? [relPath, rootPath] : [rootPath, relPath]
                for p in order.compactMap({ $0 }) {
                    if let hit = byPath[VaultPath.fold(p)] { return hit }
                }
            }
        }
        // By name: every file whose path ends with the target.
        for c in candidates {
            let comps = c.split(separator: "/").filter { $0 != "." && $0 != ".." }
            guard let lastComp = comps.last else { continue }
            let suffix = VaultPath.fold(comps.joined(separator: "/"))
            guard let list = byName[VaultPath.fold(String(lastComp))] else { continue }
            let matches = list.filter { p in
                let f = VaultPath.fold(p)
                return f == suffix || f.hasSuffix("/" + suffix)
            }
            if let best = Self.pick(matches, near: sourceFolder) { return best }
        }
        return nil
    }

    /// The file at exactly this path (case ignored), if any.
    public func exactPath(_ path: String) -> String? { byPath[VaultPath.fold(path)] }

    /// Same folder as the source first, else the shortest path.
    static func pick(_ paths: [String], near folder: String) -> String? {
        if paths.count <= 1 { return paths.first }
        if let same = paths.filter({ VaultPath.folder(of: $0) == folder }).min() { return same }
        return paths.min { a, b in
            let ca = VaultPath.components(a), cb = VaultPath.components(b)
            if ca != cb { return ca < cb }
            if a.utf16.count != b.utf16.count { return a.utf16.count < b.utf16.count }
            return a < b
        }
    }

    /// Where a link of `source` points, with its heading or block when the subpath names one that exists.
    public func resolve(_ link: VaultLink, from source: String) -> VaultTarget? {
        guard let path = resolvePath(link.target, kind: link.kind, from: source) else { return nil }
        var t = VaultTarget(path: path)
        if let sub = link.subpath, let note = notes[path] {
            if sub.hasPrefix("^") {
                let id = VaultPath.fold(String(sub.dropFirst()))
                t.block = note.blockIDs.first { VaultPath.fold($0.id) == id }
            } else {
                t.heading = Self.heading(sub, in: note)
            }
        }
        return t
    }

    /// `A#B`: heading B under a heading A, else the first heading B.
    public static func heading(_ subpath: String, in note: VaultNote) -> VaultHeading? {
        let parts = subpath.split(separator: "#").map { VaultPath.headingKey(String($0)) }.filter { !$0.isEmpty }
        guard let last = parts.last else { return nil }
        let keys = note.headings.map { VaultPath.headingKey($0.text) }
        let hits = keys.indices.filter { keys[$0] == last }
        guard parts.count > 1 else { return hits.first.map { note.headings[$0] } }
        for h in hits {
            // Walk up the parents of h and match the earlier parts in order.
            var need = parts.count - 2
            var level = note.headings[h].level
            var k = h - 1
            while k >= 0, need >= 0 {
                if note.headings[k].level < level {
                    if keys[k] == parts[need] { need -= 1 }
                    level = note.headings[k].level
                }
                k -= 1
            }
            if need < 0 { return note.headings[h] }
        }
        return hits.first.map { note.headings[$0] }
    }

    /// The text a new link to `path` from `source` should name: the title when that resolves to `path`, else the
    /// path from the root (Obsidian's default "shortest path when possible"; a root note gets a leading `/`). Notes
    /// drop `.md`.
    public func linkText(to path: String, from source: String) -> String {
        let note = VaultPath.isNote(path)
        let title = note ? VaultPath.title(of: path) : VaultPath.name(of: path)
        if resolvePath(title, from: source) == path { return title }
        let full = note ? String(path.dropLast(3)) : path
        // A note at the root whose name means another note from here: `/` makes it a path from the root.
        return full.contains("/") ? full : "/" + full
    }

    // MARK: Queries

    /// The links in other notes (and in the note itself) that resolve to `path`, by source path then position.
    public func backlinks(to path: String) -> [VaultBacklink] {
        var out: [VaultBacklink] = []
        for source in (incoming[path] ?? []).sorted() {
            guard let n = notes[source], let ts = targets[source] else { continue }
            for (i, l) in n.links.enumerated() where i < ts.count && ts[i] == path {
                out.append(VaultBacklink(source: source, link: l))
            }
        }
        return out
    }

    /// Links that resolve nowhere, by source.
    public func unresolved(in source: String) -> [VaultLink] {
        guard let n = notes[source], let ts = targets[source] else { return [] }
        return n.links.enumerated().filter { $0.offset < ts.count && ts[$0.offset] == nil }.map(\.element)
    }

    /// Every tag with the number of notes that use it, case folded together (the first spelling met in path order
    /// is shown). Nested tags count for each level.
    public func tagCounts() -> [(name: String, count: Int)] {
        var shown: [String: String] = [:]
        var counts: [String: Int] = [:]
        for path in notes.keys.sorted() {
            guard let n = notes[path] else { continue }
            var seen = Set<String>()
            for t in n.tags {
                let parts = t.name.split(separator: "/")
                for k in parts.indices {
                    let name = parts[...k].joined(separator: "/")
                    let key = VaultPath.fold(name)
                    if shown[key] == nil { shown[key] = name }
                    if seen.insert(key).inserted { counts[key, default: 0] += 1 }
                }
            }
        }
        return counts.map { (shown[$0.key] ?? $0.key, $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Notes that hold `tag` or a tag nested below it.
    public func notes(tagged tag: String) -> [String] {
        let key = VaultPath.fold(tag.hasPrefix("#") ? String(tag.dropFirst()) : tag)
        return notes.values.filter { n in
            n.tags.contains { t in
                let f = VaultPath.fold(t.name)
                return f == key || f.hasPrefix(key + "/")
            }
        }.map(\.path).sorted()
    }

    /// Notes holding a link that names a file called `name` (with `.md` implied), resolved or not.
    public func sources(naming name: String) -> Set<String> {
        var out = Set<String>()
        for k in Self.nameKeys(name) { out.formUnion(linksByName[k] ?? []) }
        return out
    }

    /// Every path the index knows (notes and attachments).
    public var allPaths: [String] { Array(notes.keys) + Array(attachments) }
}
