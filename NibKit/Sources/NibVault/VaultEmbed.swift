import Foundation
import NibMarkdown

/// The part of a note an embed shows (`![[Note]]`, `![[Note#Heading]]`, `![[Note#^block]]`): the whole text below
/// the frontmatter; a heading with everything under it to the next heading of its level or higher; a block id's
/// paragraph, list item (with the items nested under it) or other block. Known gap: a `^id` on a line of its own after
/// a table or quote does not mark that table or quote yet; the parser makes no block id token there.
public enum VaultEmbed {
    /// The range of the embedded part in the note's text, nil when the heading or block is not in it. Trailing blank
    /// lines are left out.
    public static func section(_ doc: MarkdownDocument, subpath: String?) -> NSRange? {
        let blocks = doc.blocks
        let bodyStart = blocks.first?.kind == .frontmatter ? blocks[0].range.location + blocks[0].range.length : 0
        guard let sub = subpath?.trimmingCharacters(in: .whitespaces), !sub.isEmpty else {
            return trimmed(doc, bodyStart, doc.length)
        }
        let note = VaultNote(path: "", document: doc)
        if sub.hasPrefix("^") {
            let id = VaultPath.fold(String(sub.dropFirst()))
            guard let b = note.blockIDs.first(where: { VaultPath.fold($0.id) == id }),
                  let bi = doc.blockIndex(at: b.location) else { return nil }
            let start = blocks[bi].range.location
            var end = blocks[bi].range.location + blocks[bi].range.length
            if blocks[bi].kind == .listItem {
                let own = indent(doc, start)
                var k = bi + 1
                while k < blocks.count, blocks[k].kind == .listItem, indent(doc, blocks[k].range.location) > own {
                    end = blocks[k].range.location + blocks[k].range.length
                    k += 1
                }
            }
            return trimmed(doc, start, end)
        }
        guard let h = VaultIndex.heading(sub, in: note) else { return nil }
        let next = note.headings.first { $0.location > h.location && $0.level <= h.level }
        return trimmed(doc, h.location, next?.location ?? doc.length)
    }

    static func indent(_ doc: MarkdownDocument, _ start: Int) -> Int {
        var i = start, w = 0
        while i < doc.length, doc.units[i] == 32 || doc.units[i] == 9 { w += doc.units[i] == 9 ? 4 : 1; i += 1 }
        return w
    }

    static func trimmed(_ doc: MarkdownDocument, _ a: Int, _ b: Int) -> NSRange {
        var z = b
        while z > a, [9, 10, 13, 32].contains(doc.units[z - 1]) { z -= 1 }
        return NSRange(location: a, length: z - a)
    }
}
