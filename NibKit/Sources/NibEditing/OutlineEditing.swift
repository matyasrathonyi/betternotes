import Foundation
import NibFormat

/// One visible row of the sidebar Outline tab: an item at its nesting level (0 is the top level).
public struct OutlineRow: Sendable, Equatable {
    public var id: String
    public var title: String
    public var pageId: PageID
    public var level: Int
    public var hasChildren: Bool
}

/// Pure outline edits for the sidebar. Every edit returns the new tree, or nil when it is not allowed
/// (unknown id, no previous sibling to indent under, or the result would be deeper than
/// `OutlineEntry.maxDepth` levels). Trees deeper than that from other writers are kept; only edits
/// that would make a branch deeper are refused.
public enum OutlineEditing {
    public static func rows(_ tree: [OutlineEntry]) -> [OutlineRow] {
        var out: [OutlineRow] = []
        func walk(_ entries: [OutlineEntry], _ level: Int) {
            for e in entries {
                out.append(OutlineRow(id: e.id, title: e.title, pageId: e.pageId, level: level,
                                      hasChildren: !e.children.isEmpty))
                walk(e.children, level + 1)
            }
        }
        walk(tree, 0)
        return out
    }

    public static func find(_ id: String, in tree: [OutlineEntry]) -> OutlineEntry? {
        for e in tree {
            if e.id == id { return e }
            if let hit = find(id, in: e.children) { return hit }
        }
        return nil
    }

    /// Titles of the items that lead to `page`, in outline order.
    public static func titles(for page: PageID, in tree: [OutlineEntry]) -> [String] {
        rows(tree).filter { $0.pageId == page }.map(\.title)
    }

    /// Adds an item at the end of the top level.
    public static func appending(_ entry: OutlineEntry, to tree: [OutlineEntry]) -> [OutlineEntry] {
        tree + [entry]
    }

    public static func renaming(_ id: String, to title: String, in tree: [OutlineEntry]) -> [OutlineEntry]? {
        var tree = tree
        guard let path = path(to: id, in: tree) else { return nil }
        update(&tree, at: path) { $0.title = title }
        return tree
    }

    /// Removes an item. Its children take its place, as when its page is deleted.
    public static func deleting(_ id: String, in tree: [OutlineEntry]) -> [OutlineEntry]? {
        guard let path = path(to: id, in: tree) else { return nil }
        var tree = tree
        let removed = remove(&tree, at: path)
        insert(removed.children, into: &tree, parent: Array(path.dropLast()), at: path.last!)
        return tree
    }

    /// Select Outlines > Delete: removes every item in `ids`; children of a
    /// removed item that is not itself removed take its place. Nil when none of the ids exist.
    public static func deleting(ids: Set<String>, in tree: [OutlineEntry]) -> [OutlineEntry]? {
        var tree = tree
        var removedAny = false
        for id in rows(tree).map(\.id) where ids.contains(id) {
            if let next = deleting(id, in: tree) {
                tree = next
                removedAny = true
            }
        }
        return removedAny ? tree : nil
    }

    /// Makes the item the last child of the sibling above it.
    public static func indenting(_ id: String, in tree: [OutlineEntry]) -> [OutlineEntry]? {
        guard let path = path(to: id, in: tree), let i = path.last, i > 0 else { return nil }
        let entry = entry(at: path, in: tree)
        guard path.count + entry.depth <= OutlineEntry.maxDepth else { return nil }
        var tree = tree
        let moved = remove(&tree, at: path)
        let previous = Array(path.dropLast()) + [i - 1]
        update(&tree, at: previous) { $0.children.append(moved) }
        return tree
    }

    /// Moves the item out of its parent, right after the parent. Later siblings stay where they are.
    public static func outdenting(_ id: String, in tree: [OutlineEntry]) -> [OutlineEntry]? {
        guard let path = path(to: id, in: tree), path.count > 1 else { return nil }
        var tree = tree
        let moved = remove(&tree, at: path)
        let parent = Array(path.dropLast())
        insert([moved], into: &tree, parent: Array(parent.dropLast()), at: parent.last! + 1)
        return tree
    }

    /// Moves the item (with its children) to sit just before `target`, as its sibling, or to the end
    /// of the top level when `target` is nil. Moving an item before itself or one of its own
    /// descendants changes nothing and returns nil.
    public static func moving(_ id: String, before target: String?, in tree: [OutlineEntry]) -> [OutlineEntry]? {
        guard let source = path(to: id, in: tree) else { return nil }
        let entry = entry(at: source, in: tree)
        if let target, target == id || find(target, in: entry.children) != nil { return nil }
        var tree = tree
        let moved = remove(&tree, at: source)
        guard let target else {
            tree.append(moved)
            return tree
        }
        guard let dest = path(to: target, in: tree) else { return nil }
        guard dest.count - 1 + moved.depth <= OutlineEntry.maxDepth else { return nil }
        insert([moved], into: &tree, parent: Array(dest.dropLast()), at: dest.last!)
        return tree
    }

    public static func canIndent(_ id: String, in tree: [OutlineEntry]) -> Bool { indenting(id, in: tree) != nil }
    public static func canOutdent(_ id: String, in tree: [OutlineEntry]) -> Bool { outdenting(id, in: tree) != nil }

    // MARK: Paths

    /// Child indexes from the top level down to the item.
    static func path(to id: String, in tree: [OutlineEntry]) -> [Int]? {
        for (i, e) in tree.enumerated() {
            if e.id == id { return [i] }
            if let sub = path(to: id, in: e.children) { return [i] + sub }
        }
        return nil
    }

    static func entry(at path: [Int], in tree: [OutlineEntry]) -> OutlineEntry {
        var e = tree[path[0]]
        for i in path.dropFirst() { e = e.children[i] }
        return e
    }

    static func update(_ tree: inout [OutlineEntry], at path: [Int], _ change: (inout OutlineEntry) -> Void) {
        if path.count == 1 { change(&tree[path[0]]); return }
        update(&tree[path[0]].children, at: Array(path.dropFirst()), change)
    }

    static func remove(_ tree: inout [OutlineEntry], at path: [Int]) -> OutlineEntry {
        if path.count == 1 { return tree.remove(at: path[0]) }
        return remove(&tree[path[0]].children, at: Array(path.dropFirst()))
    }

    static func insert(_ entries: [OutlineEntry], into tree: inout [OutlineEntry], parent: [Int], at index: Int) {
        if parent.isEmpty {
            tree.insert(contentsOf: entries, at: min(index, tree.count))
            return
        }
        update(&tree, at: parent) { $0.children.insert(contentsOf: entries, at: min(index, $0.children.count)) }
    }
}
