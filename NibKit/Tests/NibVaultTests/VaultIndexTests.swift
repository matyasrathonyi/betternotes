import Foundation
import Testing
@testable import NibVault

@Suite struct VaultNoteTests {
    @Test func linksAreSplitWithExactTargetRanges() {
        let text = "A [[Note#Head ing|shown]] and ![[pic.png]] and [[#Local]] and [[Folder/Deep^x]] and [t](Other%20one.md#Sec)."
        let n = VaultNote(path: "a.md", text: text)
        let ns = text as NSString
        #expect(n.links.count == 5)
        let l0 = n.links[0]
        #expect(l0.kind == .wikilink && l0.target == "Note" && l0.subpath == "Head ing" && l0.alias == "shown")
        #expect(ns.substring(with: l0.targetRange.ns) == "Note")
        #expect(ns.substring(with: l0.range.ns) == "[[Note#Head ing|shown]]")
        #expect(n.links[1].kind == .embed && n.links[1].target == "pic.png")
        #expect(n.links[2].target == "" && n.links[2].subpath == "Local")
        // `[[Note^id]]` without `#` names a note called `Note^id`, as in Obsidian.
        #expect(n.links[3].target == "Folder/Deep^x" && n.links[3].subpath == nil)
        let md = n.links[4]
        #expect(md.kind == .markdown && md.target == "Other one.md" && md.subpath == "Sec" && md.alias == "t")
        #expect(ns.substring(with: md.targetRange.ns) == "Other%20one.md")
    }

    @Test func codeCommentsMathAndFrontmatterHoldNoLinks() {
        let text = """
        ---
        related: "[[In frontmatter]]"
        aliases:
          - First alias
          - "Second, alias"
        tags: [a, "b/c"]
        ---
        Text `[[code span]]` and %% [[comment]] %% and $[[math]]$ end.

        ```
        [[fenced]] #fencedtag
        ```

        Real [[Link]] #real ^block-1
        """
        let n = VaultNote(path: "x.md", text: text)
        #expect(n.links.map(\.target) == ["Link"])
        #expect(n.aliases == ["First alias", "Second, alias"])
        #expect(n.tags.map(\.name) == ["a", "b/c", "real"])
        #expect(n.blockIDs.map(\.id) == ["block-1"])
    }

    @Test func headings() {
        let text = "# One #\n\n## Two: what? ##\n\nSetext\n===\n\n### \n"
        let n = VaultNote(path: "h.md", text: text)
        #expect(n.headings.map(\.text) == ["One", "Two: what?", "Setext", ""])
        #expect(n.headings.map(\.level) == [1, 2, 1, 3])
        #expect(n.headings.map(\.line) == [0, 2, 4, 7])
    }

    @Test func markdownLinksToWebAreNotNoteLinks() {
        let n = VaultNote(path: "w.md", text: "[a](https://x.org/a.md) [b](mailto:x@y) [c](#frag) [d](<With Space.md>)")
        #expect(n.links.map(\.target) == ["With Space.md"])
    }
}

@Suite struct VaultResolutionTests {
    let index = VaultIndex(notes: [
        VaultNote(path: "Plan.md", text: "# Top\n## Sub: a|b\nline ^blk\n# Other\n## Sub: a|b\n"),
        VaultNote(path: "Projects/Plan.md", text: ""),
        VaultNote(path: "Projects/Alpha/Plan.md", text: ""),
        VaultNote(path: "Archive/Old/Meeting.md", text: ""),
        VaultNote(path: "Daily/Meeting.md", text: ""),
        VaultNote(path: "日本語/東京.md", text: "---\naliases: [Tokyo]\n---\n"),
        VaultNote(path: "Café.md", text: ""),
        VaultNote(path: "With Space/Reading list.md", text: ""),
        VaultNote(path: "Note.v2.md", text: ""),
    ], attachments: ["Assets/image.png", "Projects/image.png"])

    @Test func sameFolderWins() {
        #expect(index.resolvePath("Plan", from: "Projects/Alpha/Other.md") == "Projects/Alpha/Plan.md")
        #expect(index.resolvePath("Plan", from: "Projects/Other.md") == "Projects/Plan.md")
    }

    @Test func otherwiseShortestPath() {
        #expect(index.resolvePath("Plan", from: "Daily/x.md") == "Plan.md")
        #expect(index.resolvePath("Meeting", from: "x.md") == "Daily/Meeting.md")
        #expect(index.resolvePath("image.png", from: "x.md") == "Assets/image.png")
        #expect(index.resolvePath("image.png", from: "Projects/x.md") == "Projects/image.png")
    }

    @Test func caseIsIgnoredAndUnicodeFormsMatch() {
        #expect(index.resolvePath("plan", from: "Daily/x.md") == "Plan.md")
        #expect(index.resolvePath("PROJECTS/ALPHA/plan", from: "x.md") == "Projects/Alpha/Plan.md")
        let nfd = "Cafe\u{301}"
        #expect(index.resolvePath(nfd, from: "x.md") == "Café.md")
        #expect(index.resolvePath("東京", from: "x.md") == "日本語/東京.md")
        // Diacritics stay significant.
        #expect(index.resolvePath("Cafe", from: "x.md") == nil)
    }

    @Test func pathsFromRootThenRelative() {
        #expect(index.resolvePath("Projects/Plan", from: "Daily/x.md") == "Projects/Plan.md")
        #expect(index.resolvePath("Alpha/Plan", from: "Projects/x.md") == "Projects/Alpha/Plan.md")
        #expect(index.resolvePath("Old/Meeting", from: "x.md") == "Archive/Old/Meeting.md")
        #expect(index.resolvePath("../Plan", from: "Projects/Alpha/x.md") == "Projects/Plan.md")
        #expect(index.resolvePath("With Space/Reading list.md", from: "x.md") == "With Space/Reading list.md")
        #expect(index.resolvePath("Note.v2", from: "x.md") == "Note.v2.md")
    }

    @Test func aliasesDoNotResolveAndMissingIsNil() {
        #expect(index.resolvePath("Tokyo", from: "x.md") == nil)
        #expect(index.resolvePath("Nowhere", from: "x.md") == nil)
        #expect(index.notes["日本語/東京.md"]?.aliases == ["Tokyo"])
    }

    @Test func headingsAndBlocks() {
        let n = VaultNote(path: "s.md", text: "[[Plan#sub  a b]] [[Plan#Other#Sub a b]] [[Plan#^BLK]] [[#Nothing]]")
        let t0 = index.resolve(n.links[0], from: "Daily/s.md")
        #expect(t0?.path == "Plan.md" && t0?.heading?.line == 1)
        // Nested: the `Sub` under `Other`, not the first one.
        let t1 = index.resolve(n.links[1], from: "Daily/s.md")
        #expect(t1?.heading?.line == 4)
        #expect(index.resolve(n.links[2], from: "Daily/s.md")?.block?.id == "blk")
        // `[[#Nothing]]` from a note not in the index: unresolved.
        #expect(index.resolve(n.links[3], from: "Daily/s.md") == nil)
    }

    @Test func linkTextIsTheTitleWhenThatResolvesElseThePath() {
        #expect(index.linkText(to: "Projects/Plan.md", from: "Projects/x.md") == "Plan")
        #expect(index.linkText(to: "Projects/Plan.md", from: "Daily/x.md") == "Projects/Plan")
        #expect(index.linkText(to: "Café.md", from: "x.md") == "Café")
        #expect(index.linkText(to: "Assets/image.png", from: "x.md") == "image.png")
    }
}

@Suite struct VaultIndexTests {
    @Test func backlinksAndUnresolved() {
        var idx = VaultIndex(notes: [
            VaultNote(path: "A.md", text: "[[B]] and [[B#H|x]] and [[C]]"),
            VaultNote(path: "F/B.md", text: "# H\n[[A]]"),
        ])
        #expect(idx.backlinks(to: "F/B.md").map(\.source) == ["A.md", "A.md"])
        #expect(idx.unresolved(in: "A.md").map(\.target) == ["C"])
        // Creating C resolves the link that named it; removing B unresolves its links.
        idx.upsert(VaultNote(path: "C.md", text: ""))
        #expect(idx.backlinks(to: "C.md").count == 1)
        idx.remove("F/B.md")
        #expect(idx.unresolved(in: "A.md").map(\.target) == ["B", "B"])
        #expect(idx.backlinks(to: "A.md").isEmpty)
    }

    @Test func aNewNoteInTheSourceFolderTakesOverTheName() {
        var idx = VaultIndex(notes: [VaultNote(path: "P/S.md", text: "[[Plan]]"), VaultNote(path: "Plan.md", text: "")])
        #expect(idx.targets["P/S.md"] == ["Plan.md"])
        idx.upsert(VaultNote(path: "P/Plan.md", text: ""))
        #expect(idx.targets["P/S.md"] == ["P/Plan.md"])
        #expect(idx.backlinks(to: "Plan.md").isEmpty)
        idx.move("P/Plan.md", to: "Q/Plan.md")
        #expect(idx.targets["P/S.md"] == ["Plan.md"])
    }

    @Test func tagsCountNotesPerLevelCaseFolded() {
        let idx = VaultIndex(notes: [
            VaultNote(path: "a.md", text: "#Project/alpha #project"),
            VaultNote(path: "b.md", text: "#project/beta"),
            VaultNote(path: "c.md", text: "---\ntags: [solo]\n---\n"),
        ])
        let counts = Dictionary(uniqueKeysWithValues: idx.tagCounts().map { ($0.name, $0.count) })
        #expect(counts == ["Project": 2, "Project/alpha": 1, "project/beta": 1, "solo": 1])
        #expect(idx.notes(tagged: "#project") == ["a.md", "b.md"])
    }

    /// After every random change, the incrementally kept index equals one built from scratch.
    @Test func incrementalEqualsFull() {
        var notes = VaultFixtures.vault(count: 300)
        var idx = VaultFixtures.index(notes)
        var rng = VaultFixtures.RNG(state: 99)
        for step in 0..<400 {
            let i = rng.int(notes.count)
            switch rng.int(4) {
            case 0: // edit: add a link to another note
                let other = VaultPath.title(of: notes[rng.int(notes.count)].path)
                notes[i].text += "\nmore [[\(other)]] #t\(step)\n"
                idx.upsert(VaultNote(path: notes[i].path, text: notes[i].text))
            case 1: // move into another folder
                let folder = VaultFixtures.folders[rng.int(VaultFixtures.folders.count)]
                let to = VaultPath.join(folder, VaultPath.name(of: notes[i].path))
                guard !notes.contains(where: { VaultPath.fold($0.path) == VaultPath.fold(to) }) else { continue }
                idx.move(notes[i].path, to: to)
                notes[i].path = to
            case 2: // remove
                guard notes.count > 50 else { continue }
                idx.remove(notes[i].path)
                notes.remove(at: i)
            default: // create a note named like an unresolved link
                let path = VaultPath.join(VaultFixtures.folders[rng.int(3)], "Missing \(rng.int(300)).md")
                guard !notes.contains(where: { VaultPath.fold($0.path) == VaultPath.fold(path) }) else { continue }
                notes.append((path, "new [[Plan]]"))
                idx.upsert(VaultNote(path: path, text: "new [[Plan]]"))
            }
        }
        let full = VaultFixtures.index(notes)
        #expect(idx.targets == full.targets)
        #expect(idx.incoming == full.incoming)
    }
}

@Suite struct VaultScanTests {
    @Test func scanSkipsDotFoldersSymlinksAndPackagesAndUsesTheCache() throws {
        let notes = VaultFixtures.vault(count: 40)
        let root = try VaultFixtures.write(notes, attachments: ["image 0.png", "Daily/image 1.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: ".obsidian"), withIntermediateDirectories: true)
        try Data("[[x]]".utf8).write(to: root.appending(path: ".obsidian/workspace.md"))
        try fm.createDirectory(at: root.appending(path: "Book.nibnote"), withIntermediateDirectories: true)
        try Data("".utf8).write(to: root.appending(path: "Book.nibnote/inner.md"))
        let outside = fm.temporaryDirectory.appending(path: "nib-vault-outside-\(UUID().uuidString)")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outside) }
        try Data("".utf8).write(to: outside.appending(path: "Escaped.md"))
        try fm.createSymbolicLink(at: root.appending(path: "Linked"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appending(path: "Alias.md"), withDestinationURL: outside.appending(path: "Escaped.md"))
        try Data().write(to: root.appending(path: ".Cloud only.md.icloud"))

        let (idx, read) = VaultScanner.build(root: root)
        #expect(read == 40)
        #expect(idx.notes.count == 41)
        #expect(idx.notes["Cloud only.md"]?.unread == true)
        #expect(idx.attachments == ["image 0.png", "Daily/image 1.png"])
        #expect(!idx.allPaths.contains { $0.contains("Escaped") || $0.hasPrefix(".") || $0.contains("nibnote") || $0 == "Alias.md" })

        let support = fm.temporaryDirectory.appending(path: "nib-vault-support-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: support) }
        let cache = VaultCache(support: support, key: "library")
        cache.store(idx)
        let (warm, read2) = VaultScanner.build(root: root, cached: cache.load())
        #expect(read2 == 0)
        #expect(warm.targets == idx.targets)
        // One edited note is read again.
        let edited = root.appending(path: notes[3].path)
        try Data((notes[3].text + "\n[[Plan]]").utf8).write(to: edited)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: edited.path)
        let (_, read3) = VaultScanner.build(root: root, cached: cache.load())
        #expect(read3 == 1)
    }

    /// The cost on a generated 5,000 note vault, in thread CPU time. The bounds hold on a loaded Mac in a parallel run;
    /// the numbers are printed.
    @Test func costOnFiveThousandNotes() throws {
        let notes = VaultFixtures.vault(count: 5000)
        let root = try VaultFixtures.write(notes)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = FileManager.default.temporaryDirectory.appending(path: "nib-vault-support-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }

        var t = VaultFixtures.threadCPU()
        let (idx, read) = VaultScanner.build(root: root)
        let cold = VaultFixtures.threadCPU() - t
        #expect(read == 5000)

        let cache = VaultCache(support: support, key: "bench")
        t = VaultFixtures.threadCPU()
        cache.store(idx)
        let store = VaultFixtures.threadCPU() - t

        t = VaultFixtures.threadCPU()
        let (warmIdx, read2) = VaultScanner.build(root: root, cached: cache.load())
        let warm = VaultFixtures.threadCPU() - t
        #expect(read2 == 0)
        #expect(warmIdx.notes.count == 5000)

        var inc = idx
        t = VaultFixtures.threadCPU()
        for k in 0..<100 {
            let n = notes[k * 37]
            inc.upsert(VaultNote(path: n.path, text: n.text + "\n[[Plan]] #x\(k)"))
        }
        let update = (VaultFixtures.threadCPU() - t) / 100

        t = VaultFixtures.threadCPU()
        _ = idx.tagCounts()
        let tags = VaultFixtures.threadCPU() - t

        print(String(format: "vault-cost 5000 notes: cold build %.0f ms, cache store %.0f ms, warm build %.0f ms, one note update %.2f ms, tag counts %.1f ms",
                     cold, store, warm, update, tags))
        #expect(cold < 30_000)
        #expect(warm < cold)
        #expect(update < 50)
    }
}
