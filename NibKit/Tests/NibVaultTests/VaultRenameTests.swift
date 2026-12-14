import Foundation
import Testing
@testable import NibVault

@Suite struct VaultRenameTests {
    private func rewriteAll(_ notes: [(path: String, text: String)], _ moves: [VaultRename.Move])
        -> (before: [String: String], after: [String: String], links: Int, plan: [String: Int]) {
        let before = VaultFixtures.index(notes)
        let (after, plan) = VaultRename.plan(before: before, moves: moves)
        var out: [String: String] = [:]
        var total = 0
        var old: [String: String] = [:]
        for n in notes {
            let p = VaultRename.map(n.path, moves)
            old[p] = n.text
            if let r = VaultRename.rewrite(n.text, sourceAfter: p, before: before, after: after, moves: moves) {
                out[p] = r.text
                total += r.links
            } else {
                out[p] = n.text
            }
        }
        return (old, out, total, plan)
    }

    @Test func renameKeepsAliasHeadingBlockAndEmbedForms() {
        let notes: [(path: String, text: String)] = [
            ("Second note.md", "# H\nitem ^abc\n"),
            ("Other.md", "[[Second note]] [[Second note|alias]] [[Second note#H]] [[Second note#^abc]] ![[Second note#H]]\n"
                + "`[[Second note]]` and\n```\n[[Second note]]\n```\n[x](Second%20note.md#H) [[second NOTE.md]]"),
        ]
        let r = rewriteAll(notes, [.init(from: "Second note.md", to: "Renamed note.md")])
        #expect(r.after["Other.md"] == "[[Renamed note]] [[Renamed note|alias]] [[Renamed note#H]] [[Renamed note#^abc]] ![[Renamed note#H]]\n"
            + "`[[Second note]]` and\n```\n[[Second note]]\n```\n[x](Renamed%20note.md#H) [[Renamed note.md]]")
        #expect(r.links == 7)
        #expect(r.plan == ["Other.md": 7])
        // The renamed note's own text is not touched.
        #expect(r.after["Renamed note.md"] == "# H\nitem ^abc\n")
    }

    @Test func frontmatterLinksStay() {
        let notes: [(path: String, text: String)] = [
            ("A.md", ""), ("B.md", "---\nrelated: \"[[A]]\"\n---\n[[A]]"),
        ]
        let r = rewriteAll(notes, [.init(from: "A.md", to: "Z.md")])
        #expect(r.after["B.md"] == "---\nrelated: \"[[A]]\"\n---\n[[Z]]")
    }

    @Test func moveIntoAClashUsesAPathAndKeepsOtherLinksPointingWhereTheyDid() {
        let notes: [(path: String, text: String)] = [
            ("Plan.md", ""), ("P/Plan2.md", ""), ("P/S.md", "[[Plan]] [[Plan2]]"), ("Q/T.md", "[[Plan2]]"),
        ]
        // Plan2 becomes P/Plan: S's [[Plan]] would now mean P/Plan (same folder), so it gets the path from the root.
        let r = rewriteAll(notes, [.init(from: "P/Plan2.md", to: "P/Plan.md")])
        #expect(r.after["P/S.md"] == "[[/Plan]] [[Plan]]")
        let after = VaultIndex(notes: r.after.map { VaultNote(path: $0.key, text: $0.value) })
        #expect(after.targets["P/S.md"] == ["Plan.md", "P/Plan.md"])
        #expect(after.targets["Q/T.md"] == ["P/Plan.md"])
    }

    @Test func movedNoteKeepsItsRelativeMarkdownLinks() {
        let notes: [(path: String, text: String)] = [
            ("A/Note.md", "[up](../Root.md) [side](Side.md)"), ("Root.md", ""), ("A/Side.md", ""),
        ]
        let r = rewriteAll(notes, [.init(from: "A/Note.md", to: "B/C/Note.md")])
        #expect(r.after["B/C/Note.md"] == "[up](../../Root.md) [side](../../A/Side.md)")
    }

    /// Edge cases from earlier bugs.
    @Test func reviewFindings() {
        // 1: a raw space in a Markdown destination is part of the path.
        var r = rewriteAll([("Old.md", ""), ("Old notes.md", ""), ("A.md", "[see](Old notes.md) [t](Old.md \"title\")")],
                           [.init(from: "Old.md", to: "Archive.md")])
        #expect(r.after["A.md"] == "[see](Old notes.md) [t](Archive.md \"title\")")
        // 2 and 6: a name a wikilink cannot hold is not written; the plan reports it as blocked.
        let before = VaultIndex(notes: [VaultNote(path: "Old.md", text: ""), VaultNote(path: "A.md", text: "[[Old]]")])
        let moves = [VaultRename.Move(from: "Old.md", to: "Note].md")]
        let (after, files) = VaultRename.plan(before: before, moves: moves)
        #expect(files.isEmpty)
        #expect(VaultRename.blocked(before: before, after: after, moves: moves) == 1)
        // 7 and 12: a table's `\|` alias and padding survive.
        r = rewriteAll([("Old.md", ""), ("T.md", "| [[Old\\|x]] | [[ Old ]] |")], [.init(from: "Old.md", to: "New.md")])
        #expect(r.after["T.md"] == "| [[New\\|x]] | [[ New ]] |")
        // 8: a note's relative image path follows a move.
        r = rewriteAll([("A/N.md", "![pic](img/a.png)"), ("A/img/a.png", "")], [.init(from: "A/N.md", to: "B/N.md")])
        #expect(r.after["B/N.md"] == "![pic](../A/img/a.png)")
        // 11: a colon is encoded, so the link stays local.
        r = rewriteAll([("x.md", ""), ("L.md", "[l](x.md)")], [.init(from: "x.md", to: "a:b.md")])
        #expect(r.after["L.md"] == "[l](a%3Ab.md)")
    }

    @Test func relativePaths() {
        #expect(VaultRename.relativePath(from: "", to: "A/B.md") == "A/B.md")
        #expect(VaultRename.relativePath(from: "A", to: "A/B.md") == "B.md")
        #expect(VaultRename.relativePath(from: "A/X", to: "B.md") == "../../B.md")
        #expect(VaultRename.relativePath(from: "A/X", to: "A/Y/B.md") == "../Y/B.md")
    }

    /// A generated 500 note vault: every byte that changed is inside a link's target, every link that resolved
    /// before resolves to the same (moved) file after, and files without such a link are untouched.
    @Test func everyChangedByteIsALinkTarget() {
        let notes = VaultFixtures.vault(count: 500, seed: 11)
        let before = VaultFixtures.index(notes)
        // The note with the most backlinks, and a folder change for a clashing name.
        let busiest = before.incoming.max { $0.value.count < $1.value.count }!.key
        let moves = [VaultRename.Move(from: busiest, to: VaultPath.join("Archive/Moved", VaultPath.name(of: busiest)))]
        let r = rewriteAll(notes, moves)
        let planned = VaultRename.plan(before: before, moves: moves).after
        #expect(r.links > 0)
        #expect(r.plan.values.reduce(0, +) == r.links)
        let after = VaultIndex(notes: r.after.map { VaultNote(path: $0.key, text: $0.value) })
        for (path, newText) in r.after {
            let oldText = r.before[path]!
            if r.plan[path] == nil {
                #expect(Array(newText.utf8) == Array(oldText.utf8), "\(path) changed without a planned link")
                continue
            }
            // Changed ranges, compared in UTF-16, are exactly link targets of the old text.
            let old = VaultNote(path: path, text: oldText)
            let a = Array(oldText.utf16), b = Array(newText.utf16)
            var i = 0
            while i < min(a.count, b.count), a[i] == b[i] { i += 1 }
            var j = 0
            while j < min(a.count, b.count) - i, a[a.count - 1 - j] == b[b.count - 1 - j] { j += 1 }
            let firstChange = i, lastChange = a.count - j
            #expect(old.links.contains { $0.targetRange.location <= firstChange && firstChange <= $0.targetRange.end },
                    "\(path): first change at \(firstChange) is not in a link target")
            #expect(old.links.contains { $0.targetRange.location <= lastChange && lastChange <= $0.targetRange.end },
                    "\(path): last change at \(lastChange) is not in a link target")
            // Outside link targets nothing differs: strip every target and compare.
            func strip(_ n: VaultNote, _ t: String) -> String {
                let m = NSMutableString(string: t)
                for l in n.links.sorted(by: { $0.targetRange.location > $1.targetRange.location }) {
                    m.replaceCharacters(in: l.targetRange.ns, with: "\u{1}")
                }
                return m as String
            }
            // Bytes, not Swift string equality (which takes differently composed accents as equal).
            #expect(Array(strip(old, oldText).utf8) == Array(strip(VaultNote(path: path, text: newText), newText).utf8),
                    "\(path) changed outside links")
            // The edits an open editor applies one by one give the same text, and none holds a line break (a CRLF
            // note's editor would turn one into its own ending).
            let edits = VaultRename.edits(in: oldText, sourceAfter: path, before: before, after: planned, moves: moves)
            #expect(!edits.contains { $0.text.contains(where: \.isNewline) })
            let applied = NSMutableString(string: oldText)
            for e in edits { applied.replaceCharacters(in: e.range, with: e.text) }
            #expect(Array((applied as String).utf8) == Array(newText.utf8), "\(path): edits differ from the rewrite")
        }
        // Every link that resolved before resolves to the same file, moved, after.
        for (path, ts) in before.targets {
            let p = VaultRename.map(path, moves)
            let now = after.targets[p] ?? []
            #expect(ts.count == now.count)
            for (k, t) in ts.enumerated() where t != nil {
                #expect(now[k] == VaultRename.map(t!, moves), "\(p) link \(k) moved from \(t!) to \(now[k] ?? "nowhere")")
            }
        }
    }
}

struct VaultSelectionTests {
    // "Intro\n[[Plan]] x [[Plan#H]]\n": targets at 8..<12 and 20..<24 ("Plan"), renamed to "Roadmap" (+3 each).
    let edits = [VaultRename.Edit(range: NSRange(location: 20, length: 4), text: "Roadmap"),
                 VaultRename.Edit(range: NSRange(location: 8, length: 4), text: "Roadmap")]

    @Test func caretBeforeBetweenAfterAndInsideTargets() {
        #expect(VaultRename.selection(NSRange(location: 3, length: 0), after: edits) == NSRange(location: 3, length: 0))
        #expect(VaultRename.selection(NSRange(location: 14, length: 0), after: edits) == NSRange(location: 17, length: 0))
        #expect(VaultRename.selection(NSRange(location: 27, length: 0), after: edits) == NSRange(location: 33, length: 0))
        // Inside the first target ("Pl|an"): to its end, never into the new name.
        #expect(VaultRename.selection(NSRange(location: 10, length: 0), after: edits) == NSRange(location: 15, length: 0))
        // Right after a target ("Plan|]]"): stays after it.
        #expect(VaultRename.selection(NSRange(location: 12, length: 0), after: edits) == NSRange(location: 15, length: 0))
    }

    @Test func selectionsGrowWithTheTargetsTheyCover() {
        // "Intro" selected: untouched.
        #expect(VaultRename.selection(NSRange(location: 0, length: 5), after: edits) == NSRange(location: 0, length: 5))
        // From "x" to the end: covers the second target, which grows by 3.
        #expect(VaultRename.selection(NSRange(location: 15, length: 12), after: edits) == NSRange(location: 18, length: 15))
        // Half of the first target and the space after: spans the whole new target.
        #expect(VaultRename.selection(NSRange(location: 10, length: 4), after: edits) == NSRange(location: 8, length: 9))
    }
}
