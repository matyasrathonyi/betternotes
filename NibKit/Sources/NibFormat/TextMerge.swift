import Foundation
import CryptoKit

/// A block's merge lineage (`sync`, FORMAT.md section 11 "Merging"). `rev` names one run of edits by one editor
/// session; `seq` counts saves of a changed block within that run; `past` lists earlier `rev.seq` steps, newest first.
public struct TextBlockSync: Codable, Sendable, Hashable {
    public var rev: String
    public var seq: Int
    public var past: [String]
    /// 8 hex of the block's content when stamped (`h`). A build that keeps `sync` as an unknown field and edits the
    /// text leaves a stamp whose `h` no longer matches: such a stamp, or one without `h`, says nothing.
    public var hash: String?

    /// How many earlier steps a block keeps. A run of edits only starts when another session edits the block, so
    /// this covers many device hand-overs.
    public static let pastLimit = 32

    public init(rev: String, seq: Int = 1, past: [String] = [], hash: String? = nil) {
        self.rev = rev
        self.seq = seq
        self.past = past
        self.hash = hash
    }

    enum CodingKeys: String, CodingKey { case rev, seq, past, hash = "h" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rev = try c.decode(String.self, forKey: .rev)
        seq = max(0, (try? c.decodeIfPresent(Int.self, forKey: .seq)) ?? 0)
        past = (try? c.decodeIfPresent([String].self, forKey: .past)) ?? []
        hash = try? c.decodeIfPresent(String.self, forKey: .hash)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rev, forKey: .rev)
        try c.encode(seq, forKey: .seq)
        if !past.isEmpty { try c.encode(past, forKey: .past) }
        try c.encodeIfPresent(hash, forKey: .hash)
    }

    var step: String { "\(rev).\(seq)" }

    /// True when this block's version includes every edit of `other`'s (same run and at least as far, or `other`'s
    /// step is in this one's past).
    public func descends(from other: TextBlockSync) -> Bool {
        if rev == other.rev { return seq >= other.seq }
        for entry in past {
            guard let dot = entry.lastIndex(of: ".") else { continue }
            if entry[..<dot] == other.rev, let s = Int(entry[entry.index(after: dot)...]), s >= other.seq { return true }
        }
        return false
    }
}

/// A block a merge kept next to the block it conflicts with (`conflict`): both devices edited block `of`.
public struct TextConflictMark: Codable, Sendable, Hashable {
    /// The id of the block this one is the other device's version of.
    public var of: String
    /// The device that saved this version, when known (`NSFileVersion.localizedNameOfSavingComputer`).
    public var from: String?

    public init(of: String, from: String? = nil) {
        self.of = of
        self.from = from
    }
}

/// Three-way merge of text documents by block id (FORMAT.md section 11 "Merging").
/// Pure and deterministic: no clock, no randomness.
public enum TextMerge {
    public struct Result: Sendable, Equatable {
        public var document: TextDocument
        /// Ids of conflict copies this merge added (blocks both sides edited).
        public var conflicts: [String]
        /// Document fields both sides changed differently; ours was kept.
        public var fieldConflicts: [String]
    }

    /// Merges `theirs` into `ours`. `base` is their common ancestor when known (the last file this device read or
    /// wrote); without it only the blocks' `sync` lineage tells one-sided edits from edits on both sides, and every
    /// block either side has is kept. `theirDevice` names the other side on conflict copies.
    ///
    /// Without a base the leading side (it keeps the id of a block both edited, sets the order and wins document
    /// fields) does not depend on which one is ours: a side that already holds everything of the other leads (the
    /// merge changes nothing), else the side ranked first by its content (`leads`). So two devices that merge the same
    /// two files the other way round get the same blocks and stop writing after one round, and merging a file with a
    /// version it already took in changes nothing.
    public static func merge(base: TextDocument?, ours: TextDocument, theirs: TextDocument,
                             theirDevice: String? = nil) -> Result {
        guard base == nil else { return merge(leading: base, ours: ours, theirs: theirs, theirDevice: theirDevice) }
        let kept = merge(leading: nil, ours: ours, theirs: theirs, theirDevice: theirDevice)
        // The copy then holds our own version; this side's device name is not known here.
        var swapped = merge(leading: nil, ours: theirs, theirs: ours, theirDevice: nil)
        swapped.document.writes = joinedWrites(ours.writes, theirs.writes)
        let oursHolds = sameContent(kept.document, ours), theirsHolds = sameContent(swapped.document, theirs)
        // Both "hold" the other when they differ only where the leading side wins anyway (order, a document field):
        // ranked by content like any other pair.
        if oursHolds != theirsHolds { return oursHolds ? kept : swapped }
        return leads(theirs, over: ours) ? swapped : kept
    }

    /// Words for the merge notice when document fields differed between the devices (`fieldConflicts`): one version of
    /// each was kept, so the person is told what to check. Nil when there were none. (Before, the notice
    /// said only "Merged", or nothing, when the other device's page setup or a comment was dropped.) Neutral about which
    /// device changed what: without a common base the merge cannot tell, and either side's version can be the one kept.
    /// The format versions are not listed: the larger one is always taken and nothing is lost.
    public static func fieldConflictNote(_ names: [String]) -> String? {
        var parts: [String] = []
        for name in names where name != "formatVersion" && name != "minReaderFormatVersion" {
            let key = name.split(separator: ".").first.map(String.init) ?? name
            let part = switch key {
            case "page": "the page setup"
            case "comments": "comments"
            case "suggestions": "suggestions"
            case "markdownTyping": "the Markdown typing mode"
            case "defaultFont": "the default font"
            default: "document settings"
            }
            if !parts.contains(part) { parts.append(part) }
        }
        guard !parts.isEmpty else { return nil }
        let list = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        return "\(list.prefix(1).uppercased() + list.dropFirst()) differed between the devices; one version was kept."
    }

    /// Equal but for `writes`.
    static func sameContent(_ a: TextDocument, _ b: TextDocument) -> Bool {
        var x = a, y = b
        x.writes = []
        y.writes = []
        return x == y
    }

    /// Whether `a` ranks before `b` for a merge without a base: the smaller digest of the content (blocks without
    /// `sync`, fields without `writes`). Equal content ranks neither.
    static func leads(_ a: TextDocument, over b: TextDocument) -> Bool {
        func key(_ d: TextDocument) -> String {
            var e = d
            e.writes = []
            for i in e.blocks.indices { e.blocks[i].sync = nil }
            return digest(e)
        }
        return key(a) < key(b)
    }

    /// Hex SHA-256 of the document's canonical JSON (sorted keys).
    public static func digest(_ doc: TextDocument) -> String { digest(canonical(.object(json(doc)))) }

    /// Hex SHA-256 of a string.
    public static func digest(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func merge(leading base: TextDocument?, ours: TextDocument, theirs: TextDocument,
                      theirDevice: String?) -> Result {
        // A file with a repeated id (damaged, or written by another tool) keeps every block: later repeats get ids
        // of their own.
        let base = base.map(uniqueIDs), ours = uniqueIDs(ours), theirs = uniqueIDs(theirs)
        let baseByID = base.map { index($0.blocks) } ?? [:]
        let oursByID = index(ours.blocks)
        let theirsByID = index(theirs.blocks)

        // 1. Each id's outcome: the blocks it becomes (nothing when deleted) and the conflict copy after it.
        var outcome: [String: TextBlock] = [:]
        var copies: [String: TextBlock] = [:]
        var conflicts: [String] = []
        let allIDs = Set(oursByID.keys).union(theirsByID.keys)
        for id in allIDs {
            let b = baseByID[id], o = oursByID[id], t = theirsByID[id]
            switch (o, t) {
            case let (o?, t?):
                switch resolve(base: b, ours: o, theirs: t) {
                case .take(let block): outcome[id] = block
                case .conflict:
                    outcome[id] = o
                    let copy = conflictCopy(of: t, original: id, device: theirDevice)
                    if oursByID[copy.id] == nil && theirsByID[copy.id] == nil {
                        copies[id] = copy
                        conflicts.append(copy.id)
                    }
                }
            case let (o?, nil):
                // Theirs deleted it (when the base had it) or ours added it. Deleted text goes only when ours did not
                // change it.
                if let b, same(b, o) { continue }
                outcome[id] = o
            case let (nil, t?):
                if let b, same(b, t) { continue }
                outcome[id] = t
            case (nil, nil): break
            }
        }

        // 2. Order: the side that reordered shared blocks leads.
        let theirsLeads: Bool = {
            guard let base else { return false }
            return reordered(theirs.blocks, against: base.blocks) && !reordered(ours.blocks, against: base.blocks)
        }()
        let primary = theirsLeads ? theirs.blocks : ours.blocks
        let secondary = theirsLeads ? ours.blocks : theirs.blocks
        var order: [String] = primary.map(\.id).filter { outcome[$0] != nil }
        var placed = Set(order)
        for (i, block) in secondary.enumerated() where outcome[block.id] != nil && !placed.contains(block.id) {
            // After the nearest earlier block of the other side that is placed; else before the nearest later one.
            var at: Int?
            for j in stride(from: i - 1, through: 0, by: -1) {
                if let k = order.firstIndex(of: secondary[j].id) { at = k + 1; break }
            }
            if at == nil {
                for j in (i + 1)..<secondary.count {
                    if let k = order.firstIndex(of: secondary[j].id) { at = k; break }
                }
            }
            let index = at ?? order.count
            order.insert(block.id, at: index)
            placed.insert(block.id)
        }

        // 3. Conflict copies right after their block and any copies of it already there.
        var blocks: [TextBlock] = []
        blocks.reserveCapacity(order.count + copies.count)
        for id in order {
            guard let block = outcome[id] else { continue }
            blocks.append(block)
        }
        for (id, copy) in copies.sorted(by: { $0.key < $1.key }) {
            guard var at = blocks.firstIndex(where: { $0.id == id }) else { blocks.append(copy); continue }
            while at + 1 < blocks.count, blocks[at + 1].conflict?.of == id { at += 1 }
            blocks.insert(copy, at: at + 1)
        }
        // A conflict copy of a version its block has since moved past (the block's lineage includes the copy's) holds
        // nothing that block does not: dropped, so two devices editing one block do not pile up copies.
        let byID = index(blocks)
        var copiesOf: [String: [TextBlock]] = [:]
        for b in blocks { if let of = b.conflict?.of { copiesOf[of, default: []].append(b) } }
        blocks.removeAll { b in
            guard let mark = b.conflict, let copySync = valid(b) else { return false }
            if let block = byID[mark.of], let s = valid(block), s.descends(from: copySync) { return true }
            // An older version of another copy of the same block (a device still typing in it).
            return (copiesOf[mark.of] ?? []).contains { other in
                guard other.id != b.id, let so = valid(other) else { return false }
                // The same version twice keeps the first; an older version of another copy goes.
                if so.rev == copySync.rev && so.seq == copySync.seq { return other.id < b.id }
                return so.descends(from: copySync) && !copySync.descends(from: so)
            }
        }
        // Only the first block is the title.
        for i in blocks.indices.dropFirst() where blocks[i].type == .title {
            let wasValid = valid(blocks[i]) != nil
            blocks[i].type = .heading1
            // The stamp stays the version's, its hash taken again for the new type.
            if wasValid {
                let hash = contentHash(blocks[i])
                blocks[i].sync?.hash = hash
            }
        }

        // 4. Document fields.
        var fieldConflicts: [String] = []
        var document = mergeFields(base: base, ours: ours, theirs: theirs, conflicts: &fieldConflicts)
        document.blocks = blocks
        document.writes = joinedWrites(ours.writes, theirs.writes)
        return Result(document: document, conflicts: conflicts.sorted(), fieldConflicts: fieldConflicts.sorted())
    }

    // MARK: Blocks

    enum Resolution { case take(TextBlock), conflict }

    static func resolve(base b: TextBlock?, ours o: TextBlock, theirs t: TextBlock) -> Resolution {
        if same(o, t) {
            // Same content: keep the stamp that includes the other, or one that includes both.
            if o.sync == t.sync { return .take(o) }
            guard let so = valid(o), let st = valid(t) else { return .take(valid(o) == nil && valid(t) != nil ? t : o) }
            if so.rev == st.rev && so.seq == st.seq {
                // The same step with different pasts: one stamp both devices compute alike.
                var joined = o
                joined.sync?.past = Array(Set(so.past + st.past).sorted().prefix(TextBlockSync.pastLimit))
                return .take(joined)
            }
            if so.descends(from: st) { return .take(o) }
            if st.descends(from: so) { return .take(t) }
            var joined = o
            joined.sync = joinedSync(so, st, content: content(o))
            return .take(joined)
        }
        if let b {
            // One side is the base version: the other side's block wins. (When iCloud kept another device's save over
            // this one's, this one's is a conflict version, merged back without a base by `ConflictMerge.textDocument`.)
            if same(o, b) { return .take(t) }
            if same(t, b) { return .take(o) }
        }
        if let so = valid(o), let st = valid(t) {
            let tIncludesO = st.descends(from: so), oIncludesT = so.descends(from: st)
            // The same step with different content (a copy marked by two devices): the smaller content hash, the same
            // pick on both.
            if tIncludesO && oIncludesT { return .take(contentHash(t) < contentHash(o) ? t : o) }
            if tIncludesO { return .take(t) }
            if oIncludesT { return .take(o) }
        }
        if let b, let merged = mergeFields(base: b, ours: o, theirs: t) { return .take(merged) }
        return .conflict
    }

    /// The block's stamp when it was made for its content (its `hash` matches); nil otherwise.
    public static func valid(_ block: TextBlock) -> TextBlockSync? {
        guard let s = block.sync, let h = s.hash, h == contentHash(block) else { return nil }
        return s
    }

    /// 8 hex of the block's content (`sync` left out).
    public static func contentHash(_ block: TextBlock) -> String { hex8(canonical(content(block))) }

    /// Whether `theirs` was made from `base`: it includes the base's newest write (`writes`, entries `"<run>.<seq>"`: the
    /// same run with a seq at least as high). When not (iCloud put a version made from an older file in place), the base
    /// is not their common ancestor and must not be used: a three-way merge would read this device's last edits, added
    /// blocks included, as removed by the other. A base without writes (a file from before `writes` existed) is kept.
    public static func descends(_ theirs: TextDocument, from base: TextDocument) -> Bool {
        guard let newest = base.writes.first.flatMap(writeEntry) else { return true }
        return theirs.writes.contains { e in
            guard let (run, seq) = writeEntry(e) else { return false }
            return run == newest.run && seq >= newest.seq
        }
    }

    /// `"<run>.<seq>"`; an entry without a seq reads as seq 1.
    public static func writeEntry(_ s: String) -> (run: String, seq: Int)? {
        guard !s.isEmpty else { return nil }
        guard let dot = s.lastIndex(of: "."), let seq = Int(s[s.index(after: dot)...]) else { return (s, 1) }
        return (String(s[..<dot]), seq)
    }

    /// Both sides' write runs, each run once at its highest seq. When one side already includes every run of the other
    /// (at least as far), that side's list exactly: two devices that agree end with the same list. Otherwise both
    /// sides' newest runs first (ours, then theirs), then the rest of ours and of theirs, at most
    /// `TextDocument.writesLimit`: the cap drops the oldest entries, never either side's newest.
    public static func joinedWrites(_ a: [String], _ b: [String]) -> [String] {
        func runs(_ l: [String]) -> [String: Int] {
            var m: [String: Int] = [:]
            for e in l { if let (r, s) = writeEntry(e) { m[r] = max(m[r] ?? 0, s) } }
            return m
        }
        let ra = runs(a), rb = runs(b)
        func covers(_ x: [String: Int], _ y: [String: Int]) -> Bool { y.allSatisfy { (x[$0.key] ?? -1) >= $0.value } }
        if covers(rb, ra) { return b }
        if covers(ra, rb) { return a }
        var seen = Set<String>()
        var out: [String] = []
        let ordered = Array(a.prefix(1)) + Array(b.prefix(1)) + Array(a.dropFirst()) + Array(b.dropFirst())
        for e in ordered {
            guard let (r, _) = writeEntry(e), seen.insert(r).inserted else { continue }
            out.append("\(r).\(max(ra[r] ?? 0, rb[r] ?? 0))")
        }
        return Array(out.prefix(TextDocument.writesLimit))
    }

    /// Field-wise three-way merge of one block (text and runs count as one field). Nil when a field changed
    /// differently on both sides or the result does not decode.
    static func mergeFields(base: TextBlock, ours: TextBlock, theirs: TextBlock) -> TextBlock? {
        // On content: the three stamps always differ when both sides edited, and say nothing about the fields.
        func fields(_ block: TextBlock) -> JSONObject {
            guard case .object(let o) = content(block) else { return [:] }
            return grouped(o)
        }
        let b = fields(base), o = fields(ours), t = fields(theirs)
        var out: [String: JSONValue] = [:]
        for key in Set(o.keys).union(t.keys).union(b.keys) {
            let bv = b[key], ov = o[key], tv = t[key]
            let v: JSONValue?
            if ov == tv { v = ov } else if ov == bv { v = tv } else if tv == bv { v = ov } else { return nil }
            if let v { out[key] = v }
        }
        var flat: JSONObject = [:]
        for (k, v) in out {
            if k == textGroup, case .object(let parts) = v { for (pk, pv) in parts { flat[pk] = pv } } else { flat[k] = v }
        }
        guard var block = decode(TextBlock.self, flat) else { return nil }
        block.id = ours.id
        // Includes both sides' edits: one new step that descends from both.
        block.sync = joinedSync(valid(ours), valid(theirs), content: content(block))
        return block
    }

    static let textGroup = "text+runs"

    /// `text` and `runs` move together (runs are offsets into the text).
    static func grouped(_ o: JSONObject) -> JSONObject {
        var out = o
        var parts: JSONObject = [:]
        for k in ["text", "runs"] { if let v = out.removeValue(forKey: k) { parts[k] = v } }
        out[textGroup] = .object(parts)
        return out
    }

    public static func joinedSync(_ a: TextBlockSync?, _ b: TextBlockSync?, content: JSONValue) -> TextBlockSync {
        // Both steps first, so the joined stamp includes both even when the pasts are cut at the limit.
        let sides = [a, b].compactMap { $0 }.sorted { $0.step < $1.step }
        var past = sides.map(\.step)
        for s in sides { past.append(contentsOf: s.past) }
        var seen = Set<String>()
        past = past.filter { seen.insert($0).inserted }
        let text = canonical(content)
        return TextBlockSync(rev: hex8(text + "|" + past.joined(separator: ",")), seq: 1,
                             past: Array(past.prefix(TextBlockSync.pastLimit)), hash: hex8(text))
    }

    /// The other side's version of a block both sides edited, kept after it. Its id comes from the original id and
    /// the copy's content, so merging the same versions again makes the same copy (never a second one).
    static func conflictCopy(of block: TextBlock, original: String, device: String?) -> TextBlock {
        var copy = block
        // The id comes from the version's content and the original id only (not the device name, which live merges do
        // not know): the same version is one copy however it arrives.
        copy.id = "\(original).c\(hex8(canonical(content(block))))"
        if copy.type == .title { copy.type = .heading1 }
        copy.conflict = TextConflictMark(of: original, from: device)
        // The copy keeps the version's lineage, its hash taken again for the copy's own content (id, mark).
        copy.sync = valid(block).map { s in
            var c = s
            c.hash = contentHash(copy)
            return c
        }
        return copy
    }

    /// The block's content: its JSON without `sync` (the lineage is not content). Includes `id` and `conflict`.
    public static func content(_ block: TextBlock) -> JSONValue {
        var b = block
        b.sync = nil
        return .object(json(b))
    }

    /// Same content: equal but for `sync`.
    public static func same(_ a: TextBlock, _ b: TextBlock) -> Bool {
        var x = a, y = b
        x.sync = nil
        y.sync = nil
        return x == y
    }

    static func uniqueIDs(_ doc: TextDocument) -> TextDocument {
        var seen = Set<String>()
        var out = doc
        for i in out.blocks.indices {
            var id = out.blocks[i].id
            var n = 1
            while seen.contains(id) {
                id = "\(out.blocks[i].id).d\(n)"
                n += 1
            }
            out.blocks[i].id = id
            seen.insert(id)
        }
        return out
    }

    /// Whether `side` put the blocks it shares with `base` in another order.
    static func reordered(_ side: [TextBlock], against base: [TextBlock]) -> Bool {
        let sideIDs = Set(side.map(\.id)), baseIDs = Set(base.map(\.id))
        let a = side.map(\.id).filter { baseIDs.contains($0) }
        let b = base.map(\.id).filter { sideIDs.contains($0) }
        return a != b
    }

    static func index(_ blocks: [TextBlock]) -> [String: TextBlock] {
        Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Document fields

    /// Every field but `blocks`, merged per JSON key (objects key by key). Without a base, or when both sides changed
    /// a key differently, ours wins and the key is listed. The format version fields take the larger value.
    static func mergeFields(base: TextDocument?, ours: TextDocument, theirs: TextDocument,
                            conflicts: inout [String]) -> TextDocument {
        func fields(_ d: TextDocument) -> JSONObject {
            var e = d
            e.blocks = []
            e.writes = []
            var o = json(e)
            o.removeValue(forKey: "blocks")
            // A default page setup is not written (`page` absent). Merged as an empty object, so a side that went back
            // to the defaults (Pages again after Pageless) and a side that changed another page field both count.
            if o["page"] == nil { o["page"] = .object([:]) }
            return o
        }
        let o = fields(ours), t = fields(theirs)
        let b = base.map(fields)
        var merged = mergeObject(base: b, ours: o, theirs: t, path: "", conflicts: &conflicts)
        for key in ["formatVersion", "minReaderFormatVersion"] {
            if case .number(let x)? = o[key], case .number(let y)? = t[key] { merged[key] = .number(max(x, y)) }
        }
        merged["blocks"] = .array([])
        return decode(TextDocument.self, merged) ?? {
            var d = ours
            d.blocks = []
            return d
        }()
    }

    static func mergeObject(base: JSONObject?, ours: JSONObject, theirs: JSONObject, path: String,
                            conflicts: inout [String]) -> JSONObject {
        var out: JSONObject = [:]
        for key in Set(ours.keys).union(theirs.keys).union(base.map { Array($0.keys) } ?? []).sorted() {
            let bv = base?[key], ov = ours[key], tv = theirs[key]
            let name = path.isEmpty ? key : "\(path).\(key)"
            let v: JSONValue?
            if ov == tv {
                v = ov
            } else if base != nil, ov == bv {
                v = tv
            } else if base != nil, tv == bv {
                v = ov
            } else if case .object(let oo)? = ov, case .object(let to)? = tv {
                var bo: JSONObject?
                if case .object(let x)? = bv { bo = x } else if base != nil { bo = [:] }
                v = .object(mergeObject(base: bo, ours: oo, theirs: to, path: name, conflicts: &conflicts))
            } else if isRecordMap(name), let oo = records(ov), let to = records(tv) {
                // A map of records one side emptied is not written: merged record by record against an empty map.
                var bo: JSONObject?
                if case .object(let x)? = bv { bo = x } else if base != nil { bo = [:] }
                let m = mergeObject(base: bo, ours: oo, theirs: to, path: name, conflicts: &conflicts)
                v = m.isEmpty ? nil : .object(m)
            } else if base == nil, ov == nil {
                // Only theirs has it and there is no base to say ours removed it: keep it.
                v = tv
            } else if base == nil, tv == nil {
                v = ov
            } else if isRecordMap(path), ov == nil || tv == nil {
                // A comment, reply or suggestion one side removed and the other changed (a reply added to a comment
                // the other device deleted): the changed record stays, as edited text does (before,
                // the reply was dropped).
                v = ov ?? tv
            } else {
                conflicts.append(name)
                v = ov
            }
            if let v { out[key] = v }
        }
        return out
    }

    /// A record map's value: its records, none when absent; nil when it is not an object.
    static func records(_ value: JSONValue?) -> JSONObject? {
        guard let value else { return [:] }
        if case .object(let o) = value { return o }
        return nil
    }

    /// Document fields that are maps of records by id: comments, each comment's replies, suggestions.
    static func isRecordMap(_ path: String) -> Bool {
        if path == "comments" || path == "suggestions" { return true }
        return path.hasPrefix("comments.") && path.hasSuffix(".replies") && path.split(separator: ".").count == 3
    }

    // MARK: JSON

    static func json<T: Encodable>(_ value: T) -> JSONObject {
        guard let data = try? NibJSON.encode(value),
              case .object(let o)? = try? NibJSON.decode(JSONValue.self, from: data) else { return [:] }
        return o
    }

    static func decode<T: Decodable>(_ type: T.Type, _ object: JSONObject) -> T? {
        guard let data = try? NibJSON.encode(JSONValue.object(object)) else { return nil }
        return try? NibJSON.decode(type, from: data)
    }

    static func canonical(_ value: JSONValue) -> String {
        (try? NibJSON.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func hex8(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

/// Writes the blocks' `sync` stamps before a save (FORMAT.md section 11 "Merging").
public enum TextStamps {
    /// `next` with every block's stamp set against `previous` (the document this session last saved or took in): an
    /// unchanged block keeps its stamp; a changed one bumps `seq` when this session started its run (`minted`), else
    /// starts a new run whose past begins with the previous step. Blocks without a stamp get one. Nested blocks
    /// (`columns`) are not stamped.
    public static func stamp(_ next: TextDocument, previous: TextDocument, minted: inout Set<String>,
                             newRev: () -> String = { randomRev() }) -> TextDocument {
        let prev = TextMerge.index(previous.blocks)
        var out = next
        for i in out.blocks.indices {
            let block = out.blocks[i]
            let before = prev[block.id]
            if let before, let s = before.sync, TextMerge.same(before, block) {
                out.blocks[i].sync = s
                continue
            }
            let hash = TextMerge.contentHash(block)
            if let s = before?.sync, minted.contains(s.rev) {
                out.blocks[i].sync = TextBlockSync(rev: s.rev, seq: s.seq + 1, past: s.past, hash: hash)
                continue
            }
            let rev = newRev()
            minted.insert(rev)
            var past: [String] = []
            if let s = before?.sync { past = [s.step] + s.past }
            out.blocks[i].sync = TextBlockSync(rev: rev, seq: 1, past: Array(past.prefix(TextBlockSync.pastLimit)), hash: hash)
        }
        return out
    }

    /// `doc` with every stamp that does not match its block's content removed (written by a build that kept `sync` as an
    /// unknown field and changed the text). Run on documents read from disk before they serve as `previous`.
    public static func clearInvalid(_ doc: TextDocument) -> TextDocument {
        var out = doc
        for i in out.blocks.indices where out.blocks[i].sync != nil && TextMerge.valid(out.blocks[i]) == nil {
            out.blocks[i].sync = nil
        }
        return out
    }

    public static func randomRev() -> String {
        String(format: "%08x", UInt32.random(in: .min ... .max))
    }
}
