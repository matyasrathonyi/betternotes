import Foundation
import NibFormat
import Testing

/// Block merge of text documents (`TextMerge`, `TextStamps`; FORMAT.md section 11 "Merging").
@Suite struct TextMergeTests {
    private func p(_ id: String, _ text: String, _ type: TextBlockType = .paragraph) -> TextBlock {
        TextBlock(id: id, type: type, text: text)
    }

    private func doc(_ blocks: [TextBlock]) -> TextDocument { TextDocument(blocks: blocks) }

    private func texts(_ d: TextDocument) -> [String] { d.blocks.map(\.text) }

    /// A deterministic rev source for one "device".
    private final class Revs {
        var n = 0
        let prefix: String
        init(_ prefix: String) { self.prefix = prefix }
        func next() -> String { n += 1; return "\(prefix)\(String(format: "%07x", n))" }
    }

    private func stamp(_ next: TextDocument, _ previous: TextDocument, _ minted: inout Set<String>, _ revs: Revs) -> TextDocument {
        TextStamps.stamp(next, previous: previous, minted: &minted, newRev: revs.next)
    }

    // MARK: Rules

    @Test func differentBlocksEditedOnEachSideAreBothKept() {
        let base = doc([p("T", "Title", .title), p("A", "one"), p("B", "two")])
        var ours = base, theirs = base
        ours.blocks[1].text = "one, ours"
        theirs.blocks[2].text = "two, theirs"
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(texts(r.document) == ["Title", "one, ours", "two, theirs"])
        #expect(r.conflicts.isEmpty)
    }

    @Test func theSameBlockEditedOnBothSidesKeepsBothWithTheirsMarked() {
        let base = doc([p("T", "Title", .title), p("A", "one"), p("B", "two")])
        var ours = base, theirs = base
        ours.blocks[1].text = "one, ours"
        theirs.blocks[1].text = "one, theirs"
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs, theirDevice: "iPhone")
        #expect(texts(r.document) == ["Title", "one, ours", "one, theirs", "two"])
        let copy = r.document.blocks[2]
        #expect(copy.conflict == TextConflictMark(of: "A", from: "iPhone"))
        #expect(copy.id.hasPrefix("A.c"))
        #expect(r.conflicts == [copy.id])
        // Merging the same versions again adds no second copy.
        let again = TextMerge.merge(base: base, ours: r.document, theirs: theirs, theirDevice: "iPhone")
        #expect(texts(again.document) == texts(r.document))
        #expect(again.conflicts.isEmpty)
    }

    @Test func differentFieldsOfOneBlockMergeWithoutAConflict() {
        let base = doc([p("T", "Title", .title), p("A", "one")])
        var ours = base, theirs = base
        ours.blocks[1].text = "one edited"
        theirs.blocks[1].indent = 2
        theirs.blocks[1].paragraphFormat.align = .center
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.conflicts.isEmpty)
        #expect(r.document.blocks[1].text == "one edited")
        #expect(r.document.blocks[1].indent == 2)
        #expect(r.document.blocks[1].paragraphFormat.align == .center)
    }

    @Test func differentFieldsOfAStampedBlockMergeWithoutAConflict() {
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let base = stamp(doc([p("T", "Title", .title), p("A", "one")]), doc([]), &mintedA, a)
        var ours = base, theirs = base
        ours.blocks[1].text = "one edited"
        ours = stamp(ours, base, &mintedA, a)
        theirs.blocks[1].indent = 2
        theirs = stamp(theirs, base, &mintedB, b)
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.conflicts.isEmpty)
        #expect(r.document.blocks.count == 2)
        let merged = r.document.blocks[1]
        #expect(merged.text == "one edited" && merged.indent == 2)
        // The merged block's stamp is valid and includes both sides' steps.
        let s = try! #require(TextMerge.valid(merged))
        #expect(s.descends(from: ours.blocks[1].sync!) && s.descends(from: theirs.blocks[1].sync!))
    }

    @Test func joinedWritesKeepBothNewestRunsAtTheCap() {
        let ours = (0..<TextDocument.writesLimit).map { "o\($0).1" }
        let theirs = ["new.1"] + (0..<TextDocument.writesLimit - 1).map { "t\($0).1" }
        let joined = TextMerge.joinedWrites(ours, theirs)
        #expect(joined.count == TextDocument.writesLimit)
        #expect(joined.prefix(2) == ["o0.1", "new.1"])
        var a = TextDocument(blocks: []), b = TextDocument(blocks: [])
        a.writes = joined
        b.writes = theirs
        #expect(TextMerge.descends(a, from: b))
    }

    @Test func textAndRunsMoveTogether() {
        let base = doc([p("T", "Title", .title), p("A", "hello")])
        var ours = base, theirs = base
        ours.blocks[1].text = "hello world"
        theirs.blocks[1].runs = [TextRun(start: 0, length: 5, bold: true)]
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.conflicts.count == 1)
    }

    @Test func insertionsOnBothSidesAreKeptInAStableOrder() {
        let base = doc([p("T", "Title", .title), p("A", "one"), p("B", "two")])
        var ours = base, theirs = base
        ours.blocks.insert(p("O", "ours new"), at: 2)
        theirs.blocks.insert(p("H", "theirs new"), at: 2)
        let r1 = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        let r2 = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r1 == r2)
        #expect(Set(texts(r1.document)) == ["Title", "one", "ours new", "theirs new", "two"])
        #expect(texts(r1.document).first == "Title")
        #expect(texts(r1.document).last == "two")
    }

    @Test func deletedOnOneSideAndUnchangedOnTheOtherGoes() {
        let base = doc([p("T", "Title", .title), p("A", "one"), p("B", "two")])
        var ours = base
        ours.blocks.remove(at: 1)
        let r = TextMerge.merge(base: base, ours: ours, theirs: base)
        #expect(texts(r.document) == ["Title", "two"])
        let s = TextMerge.merge(base: base, ours: base, theirs: ours)
        #expect(texts(s.document) == ["Title", "two"])
    }

    @Test func deletedOnOneSideAndEditedOnTheOtherStays() {
        let base = doc([p("T", "Title", .title), p("A", "one"), p("B", "two")])
        var ours = base, theirs = base
        ours.blocks.remove(at: 1)
        theirs.blocks[1].text = "one, edited"
        #expect(texts(TextMerge.merge(base: base, ours: ours, theirs: theirs).document) == ["Title", "one, edited", "two"])
        #expect(texts(TextMerge.merge(base: base, ours: theirs, theirs: ours).document) == ["Title", "one, edited", "two"])
    }

    @Test func aMoveOnOneSideIsKept() {
        let base = doc([p("T", "Title", .title), p("A", "one"), p("B", "two"), p("C", "three")])
        var theirs = base
        theirs.blocks.swapAt(1, 3)
        var ours = base
        ours.blocks[2].text = "two, ours"
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(texts(r.document) == ["Title", "three", "two, ours", "one"])
    }

    @Test func aTableIsOneBlock() {
        let table = TextBlock(id: "X", type: .table, rows: [["a", "b"], ["c", "d"]])
        let base = doc([p("T", "Title", .title), table])
        var ours = base, theirs = base
        ours.blocks[1].rows = [["a2", "b"], ["c", "d"]]
        theirs.blocks[1].rows = [["a", "b"], ["c", "d2"]]
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.blocks.map(\.rows) == [nil, [["a2", "b"], ["c", "d"]], [["a", "b"], ["c", "d2"]]])
        #expect(r.document.blocks[2].conflict?.of == "X")
    }

    @Test func aTitleConflictCopyIsAHeading() {
        let base = doc([p("T", "Title", .title), p("A", "one")])
        var ours = base, theirs = base
        ours.blocks[0].text = "Ours"
        theirs.blocks[0].text = "Theirs"
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.blocks.map(\.type) == [.title, .heading1, .paragraph])
        #expect(texts(r.document) == ["Ours", "Theirs", "one"])
    }

    @Test func documentFieldsMergeKeyByKey() {
        var base = doc([p("T", "Title", .title)])
        base.extra = ["headers": .object(["left": .string("L"), "right": .string("R")])]
        var ours = base, theirs = base
        ours.page = TextPageFormat(paper: .letter)
        theirs.page = TextPageFormat(orientation: .landscape)
        ours.extra = ["headers": .object(["left": .string("L2"), "right": .string("R")])]
        theirs.extra = ["headers": .object(["left": .string("L"), "right": .string("R2")]), "styles": .array([.string("s")])]
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.page.paper == .letter)
        #expect(r.document.page.orientation == .landscape)
        #expect(r.document.extra["headers"] == .object(["left": .string("L2"), "right": .string("R2")]))
        #expect(r.document.extra["styles"] == .array([.string("s")]))
        #expect(r.fieldConflicts.isEmpty)
    }

    @Test func documentFieldsBothChangedKeepOursAndSaySo() {
        let base = doc([p("T", "Title", .title)])
        var ours = base, theirs = base
        ours.page = TextPageFormat(paper: .letter)
        theirs.page = TextPageFormat(paper: .a5)
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.page.paper == .letter)
        #expect(r.fieldConflicts == ["page.paper"])
        #expect(TextMerge.fieldConflictNote(r.fieldConflicts) == "The page setup differed between the devices; one version was kept.")
    }

    /// The merge notice names what was changed differently on both devices, once per kind, and nothing when nothing was.
    @Test func fieldConflictNoteNamesEachKindOnce() {
        #expect(TextMerge.fieldConflictNote([]) == nil)
        #expect(TextMerge.fieldConflictNote(["comments.C1.replies", "page.paper", "page.margins.top", "comments.C2.text"])
            == "Comments and the page setup differed between the devices; one version was kept.")
        #expect(TextMerge.fieldConflictNote(["page.paper", "suggestions.S1", "extraKey"])
            == "The page setup, suggestions and document settings differed between the devices; one version was kept.")
        // Format versions take the larger value; nothing to tell.
        #expect(TextMerge.fieldConflictNote(["formatVersion", "minReaderFormatVersion"]) == nil)
    }

    @Test func pagelessMergesLikeTheOtherPageFields() {
        // One side turns the document pageless, the other changes the paper: both stay.
        let base = doc([p("T", "Title", .title)])
        var ours = base, theirs = base
        ours.page.pageless = true
        theirs.page.paper = .letter
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.page.pageless == true)
        #expect(r.document.page.paper == .letter)
        #expect(r.fieldConflicts.isEmpty)
    }

    @Test func backToPagesFromOnlyPagelessKeepsTheOtherSidesPageChange() {
        // The page setup was only `pageless`; going back to Pages leaves no `page` key on that side. A margin the
        // other side changed meanwhile is kept and Pages wins, with no conflict.
        var base = doc([p("T", "Title", .title)])
        base.page.pageless = true
        var ours = base, theirs = base
        ours.page.pageless = nil
        theirs.page.margins = TextPageMargins(all: 36)
        for (a, b) in [(ours, theirs), (theirs, ours)] {
            let r = TextMerge.merge(base: base, ours: a, theirs: b)
            #expect(r.document.page.pageless == nil)
            #expect(r.document.page.margins == TextPageMargins(all: 36))
            #expect(r.fieldConflicts.isEmpty)
        }
    }

    @Test func pagelessSetOnBothSidesIsNoConflict() {
        let base = doc([p("T", "Title", .title)])
        var ours = base, theirs = base
        ours.page.pageless = true
        theirs.page.pageless = true
        theirs.page.orientation = .landscape
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.page == TextPageFormat(orientation: .landscape, pageless: true))
        #expect(r.fieldConflicts.isEmpty)
    }

    // MARK: Lineage (no base: iCloud losers)

    @Test func withoutABaseLineageTellsAOneSidedEdit() {
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let start = stamp(doc([p("T", "Title", .title), p("A", "one"), p("B", "two")]), doc([]), &mintedA, a)
        var ours = start
        ours.blocks[1].text = "one, A"
        ours = stamp(ours, start, &mintedA, a)
        var theirs = start
        theirs.blocks[2].text = "two, B"
        theirs = stamp(theirs, start, &mintedB, b)
        let r = TextMerge.merge(base: nil, ours: ours, theirs: theirs)
        #expect(texts(r.document) == ["Title", "one, A", "two, B"])
        #expect(r.conflicts.isEmpty)
        let s = TextMerge.merge(base: nil, ours: theirs, theirs: ours)
        #expect(texts(s.document) == ["Title", "one, A", "two, B"])
    }

    @Test func withoutABaseBothEditedIsAConflict() {
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let start = stamp(doc([p("T", "Title", .title), p("A", "one")]), doc([]), &mintedA, a)
        var ours = start, theirs = start
        ours.blocks[1].text = "one, A"
        ours = stamp(ours, start, &mintedA, a)
        theirs.blocks[1].text = "one, B"
        theirs = stamp(theirs, start, &mintedB, b)
        let r = TextMerge.merge(base: nil, ours: ours, theirs: theirs)
        #expect(texts(r.document) == ["Title", "one, A", "one, B"])
    }

    /// Two devices that typed in one paragraph and each got the other's file without a usable base end with the same
    /// blocks after one round, so neither writes again.
    @Test func withoutABaseCrossedEditsAgreeAfterOneRound() {
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let start = stamp(doc([p("T", "Title", .title), p("W", "word"), p("X", "other")]), doc([]), &mintedA, a)
        var onA = start, onB = start
        onA.blocks[1].text = "word on A"
        onA = stamp(onA, start, &mintedA, a)
        onB.blocks[1].text = "word on B"
        onB.blocks.append(p("Y", "added on B"))
        onB = stamp(onB, start, &mintedB, b)
        let ra = TextMerge.merge(base: nil, ours: onA, theirs: onB).document
        let rb = TextMerge.merge(base: nil, ours: onB, theirs: onA).document
        #expect(ra.blocks == rb.blocks)
        #expect(Set(texts(ra)) == ["Title", "word on A", "word on B", "other", "added on B"])
        #expect(TextMerge.merge(base: nil, ours: ra, theirs: rb).document.blocks == ra.blocks)
    }

    /// Two versions that differ only in order, or only in a document field, each "hold" the other: the content ranking
    /// decides, so both orders of merging give the same document.
    @Test func withoutABaseAnOrderOrFieldOnlyDifferenceGivesOneResult() {
        var minted = Set<String>()
        let start = stamp(doc([p("T", "Title", .title), p("A", "one"), p("B", "two")]), doc([]), &minted, Revs("a"))
        var moved = start
        moved.blocks.swapAt(1, 2)
        var paper = start
        paper.page.orientation = .landscape
        for (x, y) in [(start, moved), (start, paper)] {
            let r = TextMerge.merge(base: nil, ours: x, theirs: y).document
            let s = TextMerge.merge(base: nil, ours: y, theirs: x).document
            #expect(r.blocks == s.blocks && r.page == s.page)
            #expect(r.blocks == x.blocks || r.blocks == y.blocks)
        }
    }

    /// A file that already took in a version is left as it is when that version is merged again.
    @Test func withoutABaseAVersionAlreadyHeldChangesNothing() {
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let start = stamp(doc([p("T", "Title", .title), p("A", "one")]), doc([]), &mintedA, a)
        var onA = start, onB = start
        onA.blocks[1].text = "one, A"
        onA = stamp(onA, start, &mintedA, a)
        onB.blocks[1].text = "one, B"
        onB = stamp(onB, start, &mintedB, b)
        let merged = TextMerge.merge(base: nil, ours: onA, theirs: onB).document
        #expect(TextMerge.merge(base: nil, ours: merged, theirs: onB).document.blocks == merged.blocks)
        #expect(TextMerge.merge(base: nil, ours: merged, theirs: onA).document.blocks == merged.blocks)
        #expect(TextMerge.merge(base: nil, ours: onB, theirs: merged).document.blocks == merged.blocks)
    }

    /// A copy an editor-side merge made (the other device's version t, typing having landed during the remote read)
    /// keeps t's stamp, and its block is stamped over the version the typing was made on, not over t
    /// (`TextDocumentPackage.adoptEditorCopies`). So the block does not claim t and the copy survives merges with t,
    /// and t edited further replaces the copy as it does a copy a package merge made (the copy used to get a new
    /// run and never dropped).
    @Test func aCopyAnEditorMergeMadeKeepsItsStampAndDropsWhenItsVersionMovesOn() {
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let start = stamp(doc([p("T", "Title", .title), p("X", "c0")]), doc([]), &mintedA, a)
        var onB = start
        onB.blocks[1].text = "t"
        onB = stamp(onB, start, &mintedB, b)
        // Device A took in t, but the user had typed meanwhile: the editor's merge shows its text and t as a copy.
        var typing = start
        typing.blocks[1].text = "c0 typed"
        let shown = TextMerge.merge(base: start, ours: typing, theirs: onB)
        #expect(shown.conflicts.count == 1)
        // What the package stamps the editor's document over: the file it took in, with the block as the typing found
        // it and the copy.
        var previous = onB
        previous.blocks[1] = start.blocks[1]
        previous.blocks.append(contentsOf: shown.document.blocks.filter { $0.conflict != nil })
        let onA = stamp(shown.document, previous, &mintedA, a)
        let x = onA.blocks.first { $0.id == "X" }, copy = onA.blocks.first { $0.conflict?.of == "X" }
        let t = onB.blocks[1].sync!
        #expect(copy?.sync?.rev == t.rev && copy?.sync?.seq == t.seq && copy.flatMap(TextMerge.valid) != nil)
        #expect(x.flatMap(TextMerge.valid).map { !$0.descends(from: t) } == true)
        #expect(x.flatMap(TextMerge.valid).map { $0.descends(from: start.blocks[1].sync!) } == true)
        let r = TextMerge.merge(base: nil, ours: onA, theirs: onB).document
        #expect(Set(texts(r)) == ["Title", "t", "c0 typed"])
        var further = onB
        further.blocks[1].text = "t2"
        further = stamp(further, onB, &mintedB, b)
        let s = TextMerge.merge(base: nil, ours: onA, theirs: further).document
        #expect(Set(texts(s)) == ["Title", "t2", "c0 typed"] && s.blocks.count == 3)
        let u = TextMerge.merge(base: onB, ours: onA, theirs: further).document
        #expect(Set(texts(u)) == ["Title", "t2", "c0 typed"] && u.blocks.count == 3)
    }

    /// Comments, their replies and suggestions are records by id: a merge keeps every record either side added, once,
    /// and a record one side removed (resolved and deleted) goes when the other did not change it.
    @Test func commentsRepliesAndSuggestionsMergeByID() {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        func marked(_ id: String, _ text: String, _ comment: String) -> TextBlock {
            var run = TextRun(start: 0, length: text.count)
            run.commentIDs = [comment]
            return TextBlock(id: id, type: .paragraph, text: text, runs: [run])
        }
        var base = doc([p("T", "Title", .title), marked("A", "one", "c1"), p("B", "two"), p("C", "three")])
        base.comments = ["c1": TextComment(text: "first", created: when), "gone": TextComment(text: "old", created: when)]
        base.blocks[3] = marked("C", "three", "gone")
        var ours = base, theirs = base
        ours.comments["c1"]?.replies["r1"] = TextCommentReply(text: "ours", created: when)
        ours.comments["c2"] = TextComment(text: "ours new", created: when)
        ours.blocks[2] = marked("B", "two", "c2")
        ours.suggestions["s1"] = TextSuggestion(created: when)
        theirs.comments["c1"]?.replies["r2"] = TextCommentReply(text: "theirs", created: when)
        theirs.comments["c3"] = TextComment(text: "theirs new", created: when)
        theirs.comments["gone"] = nil
        theirs.blocks[3] = p("C", "three")
        theirs.suggestions["s2"] = TextSuggestion(created: when)
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs).document
        #expect(Set(r.comments.keys) == ["c1", "c2", "c3"])
        #expect(Set(r.comments["c1"].map { Array($0.replies.keys) } ?? []) == ["r1", "r2"])
        #expect(Set(r.suggestions.keys) == ["s1", "s2"])
        #expect(r.blocks.count == 4 && r.blocks[2].runs.first?.commentIDs == ["c2"] && r.blocks[3].runs.isEmpty)
        // Without a base nothing either side has is dropped, and both orders agree.
        let n = TextMerge.merge(base: nil, ours: ours, theirs: theirs).document
        let m = TextMerge.merge(base: nil, ours: theirs, theirs: ours).document
        #expect(Set(n.comments.keys) == ["c1", "c2", "c3", "gone"])
        #expect(Set(n.comments["c1"].map { Array($0.replies.keys) } ?? []) == ["r1", "r2"])
        #expect(Set(n.suggestions.keys) == ["s1", "s2"])
        #expect(n.comments == m.comments && n.suggestions == m.suggestions)
        // Merging again changes nothing.
        #expect(TextMerge.merge(base: nil, ours: n, theirs: ours).document.comments == n.comments)
    }

    @Test func withoutABaseOrStampsEveryDifferenceIsKept() {
        let ours = doc([p("T", "Title", .title), p("A", "one"), p("C", "only ours")])
        let theirs = doc([p("T", "Title", .title), p("A", "one!"), p("D", "only theirs")])
        let r = TextMerge.merge(base: nil, ours: ours, theirs: theirs)
        #expect(Set(texts(r.document)) == ["Title", "one", "one!", "only ours", "only theirs"])
    }

    @Test func stampsBumpWithinASessionAndStartANewRunAcrossSessions() {
        var minted = Set<String>()
        let a = Revs("a")
        let d0 = stamp(doc([p("T", "Title", .title), p("A", "one")]), doc([]), &minted, a)
        let rev = d0.blocks[1].sync!.rev
        var d1 = d0
        d1.blocks[1].text = "one!"
        d1 = stamp(d1, d0, &minted, a)
        #expect(d1.blocks[1].sync?.rev == rev && d1.blocks[1].sync?.seq == 2 && d1.blocks[1].sync?.past == [])
        #expect(TextMerge.valid(d1.blocks[1]) != nil)
        #expect(d1.blocks[0].sync == d0.blocks[0].sync)
        var other = Set<String>()
        var d2 = d1
        d2.blocks[1].text = "one!!"
        d2 = stamp(d2, d1, &other, Revs("b"))
        #expect(d2.blocks[1].sync?.past == ["\(rev).2"])
        #expect(d2.blocks[1].sync!.descends(from: d1.blocks[1].sync!))
        #expect(!d1.blocks[1].sync!.descends(from: d2.blocks[1].sync!))
        #expect(!d2.blocks[1].sync!.descends(from: TextBlockSync(rev: rev, seq: 3)))
    }

    @Test func aCopyItsBlockMovedPastIsDropped() {
        // Two devices typing in one block: the second round must not keep the first round's copy.
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let start = stamp(doc([p("T", "Title", .title), p("A", "x")]), doc([]), &mintedA, a)
        var oursA = start
        oursA.blocks[1].text = "x A1"
        oursA = stamp(oursA, start, &mintedA, a)
        var oursB = start
        oursB.blocks[1].text = "x B1"
        oursB = stamp(oursB, start, &mintedB, b)
        // A merges B's file.
        let onA = TextMerge.merge(base: start, ours: oursA, theirs: oursB).document
        #expect(texts(onA) == ["Title", "x A1", "x B1"])
        // B typed on meanwhile, then merges A's file (base: B's own last save).
        var nextB = oursB
        nextB.blocks[1].text = "x B2"
        nextB = stamp(nextB, oursB, &mintedB, b)
        let onB = TextMerge.merge(base: oursB, ours: nextB, theirs: onA).document
        #expect(texts(onB) == ["Title", "x B2", "x A1"])
    }

    @Test func aStampLeftOnEditedTextByAnOlderBuildSaysNothing() {
        // An older build keeps `sync` as an unknown field and edits the text: the stamp no longer fits.
        var minted = Set<String>()
        let start = stamp(doc([p("T", "Title", .title), p("A", "one")]), doc([]), &minted, Revs("a"))
        var older = start
        older.blocks[1].text = "one, older build"
        #expect(TextMerge.valid(older.blocks[1]) == nil)
        #expect(TextStamps.clearInvalid(older).blocks[1].sync == nil)
        // Without a base it is a conflict (both kept), not "theirs is older".
        let r = TextMerge.merge(base: nil, ours: start, theirs: older)
        #expect(texts(r.document) == ["Title", "one", "one, older build"])
    }

    @Test func aFileNotMadeFromTheBaseIsNotMergedAgainstIt() {
        var base = doc([p("T", "Title", .title), p("A", "one")])
        base.writes = ["w.5", "v.2"]
        var stale = base
        stale.writes = ["w.4", "v.2"]
        #expect(!TextMerge.descends(stale, from: base))
        var made = base
        made.writes = ["v.3", "w.5"]
        #expect(TextMerge.descends(made, from: base))
        var later = base
        later.writes = ["w.7", "v.2"]
        #expect(TextMerge.descends(later, from: base))
        // A file from before `writes` says nothing: the base is kept.
        #expect(TextMerge.descends(stale, from: doc([])))
        // A merge keeps both sides' runs at their highest seq; a side that covers the other is taken as it is.
        let r = TextMerge.merge(base: nil, ours: base, theirs: made)
        #expect(r.document.writes == ["v.3", "w.5"])
        #expect(Set(TextMerge.joinedWrites(["w.5", "x.1"], ["v.3", "w.4"])) == ["w.5", "x.1", "v.3"])
    }

    @Test func aJoinedStampIncludesBothSidesEvenWithLongPasts() {
        let long = (0..<40).map { "x\($0).1" }
        let a = TextBlockSync(rev: "aaaaaaaa", seq: 3, past: long)
        let b = TextBlockSync(rev: "bbbbbbbb", seq: 2, past: long.reversed())
        let j = TextMerge.joinedSync(a, b, content: .string("c"))
        #expect(j.descends(from: a) && j.descends(from: b))
        #expect(j.past.count <= TextBlockSync.pastLimit)
    }

    @Test func anOlderCopyOfABlockIsDroppedForANewerCopy() {
        var ma = Set<String>(), mb = Set<String>()
        let a = Revs("a"), b = Revs("b")
        let start = stamp(doc([p("T", "Title", .title), p("X", "x")]), doc([]), &ma, a)
        var mine = start
        mine.blocks[1].text = "x mine"
        mine = stamp(mine, start, &ma, a)
        var b1 = start
        b1.blocks[1].text = "x b1"
        b1 = stamp(b1, start, &mb, b)
        let first = TextMerge.merge(base: nil, ours: mine, theirs: b1).document
        var b2 = b1
        b2.blocks[1].text = "x b2"
        b2 = stamp(b2, b1, &mb, b)
        let second = TextMerge.merge(base: nil, ours: first, theirs: b2).document
        // Without a base the two copies' order follows the content digest (it moved when `formatVersion` went to 1).
        #expect(texts(second).first == "Title")
        #expect(texts(second).sorted() == ["Title", "x b2", "x mine"])
    }

    @Test func sameContentWithUnrelatedStampsGetsAStampIncludingBoth() {
        var ma = Set<String>(), mb = Set<String>()
        let ours = stamp(doc([p("A", "x")]), doc([]), &ma, Revs("a"))
        let theirs = stamp(doc([p("A", "x")]), doc([]), &mb, Revs("b"))
        let r = TextMerge.merge(base: nil, ours: ours, theirs: theirs)
        let s = r.document.blocks[0].sync!
        #expect(s.descends(from: ours.blocks[0].sync!) && s.descends(from: theirs.blocks[0].sync!))
        #expect(r == TextMerge.merge(base: nil, ours: theirs, theirs: ours) || texts(r.document) == ["x"])
    }

    // MARK: Properties

    private struct RNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private func edit(_ d: TextDocument, _ rng: inout RNG, tag: String, ops: Int) -> TextDocument {
        var out = d
        var n = 0
        for _ in 0..<ops {
            n += 1
            let body = out.blocks.count > 1 ? Int.random(in: 1..<out.blocks.count, using: &rng) : 1
            switch Int.random(in: 0..<6, using: &rng) {
            case 0...1 where out.blocks.count > 1:
                out.blocks[body].text += " \(tag)\(n)"
            case 2:
                out.blocks.insert(p("\(tag)-\(n)", "new \(tag)\(n)"), at: min(body, out.blocks.count))
            case 3 where out.blocks.count > 2:
                out.blocks.remove(at: body)
            case 4 where out.blocks.count > 2:
                let b = out.blocks.remove(at: body)
                out.blocks.insert(b, at: Int.random(in: 1...out.blocks.count, using: &rng))
            case 5 where out.blocks.count > 1:
                out.blocks[body].indent = Int.random(in: 0...3, using: &rng)
            default:
                break
            }
        }
        return out
    }

    private func scenario(seed: UInt64) -> (base: TextDocument, ours: TextDocument, theirs: TextDocument) {
        var rng = RNG(state: seed)
        var mintedA = Set<String>(), mintedB = Set<String>()
        let a = Revs("a\(seed)-"), b = Revs("b\(seed)-")
        var blocks = [p("T", "Title", .title)]
        for i in 0..<Int.random(in: 2...12, using: &rng) { blocks.append(p("P\(i)", "para \(i)")) }
        let base = stamp(doc(blocks), doc([]), &mintedA, a)
        mintedA.removeAll()
        let ours = stamp(edit(base, &rng, tag: "o", ops: Int.random(in: 0...6, using: &rng)), base, &mintedA, a)
        let theirs = stamp(edit(base, &rng, tag: "t", ops: Int.random(in: 0...6, using: &rng)), base, &mintedB, b)
        return (base, ours, theirs)
    }

    /// Text that may vanish: unchanged since the base on its side (the other side deleted or replaced it), or
    /// replaced by a version whose lineage includes it.
    private func mayVanish(_ x: TextBlock, other: TextDocument, base: TextDocument?) -> Bool {
        if let base, let b = base.blocks.first(where: { $0.id == x.id }), TextMerge.same(b, x) { return true }
        // Its side changed other fields only (indent): the text is the base's, merged field by field with the other
        // side's new text.
        if let base, let b = base.blocks.first(where: { $0.id == x.id }), b.text == x.text,
           let o = other.blocks.first(where: { $0.id == x.id }), o.text != x.text { return true }
        if let o = other.blocks.first(where: { $0.id == x.id }), let so = o.sync, let sx = x.sync, so.descends(from: sx) { return true }
        return false
    }

    @Test(arguments: 0..<300)
    func mergingHoldsItsProperties(seed: Int) {
        let (base, ours, theirs) = scenario(seed: UInt64(seed))
        for b in [Optional(base), nil] {
            let r = TextMerge.merge(base: b, ours: ours, theirs: theirs)
            // Deterministic.
            #expect(r == TextMerge.merge(base: b, ours: ours, theirs: theirs))
            // Commutative in content.
            let s = TextMerge.merge(base: b, ours: theirs, theirs: ours)
            #expect(texts(r.document).sorted() == texts(s.document).sorted(), "seed \(seed) base \(b != nil)")
            // Without a base the side that leads comes from the content, not from which one is ours: both orders give
            // the same blocks and fields (two devices that merge crossed files agree after one round).
            if b == nil {
                var x = r.document, y = s.document
                x.writes = []
                y.writes = []
                #expect(x == y, "seed \(seed) no-base merge depends on the side")
            }
            // Nothing either side still has is lost.
            let out = Set(texts(r.document))
            for (side, other) in [(ours, theirs), (theirs, ours)] {
                for x in side.blocks where !out.contains(x.text) {
                    #expect(mayVanish(x, other: other, base: b), "seed \(seed) lost \(x.text)")
                }
            }
            // Ids stay unique, the title stays first and alone.
            #expect(Set(r.document.blocks.map(\.id)).count == r.document.blocks.count)
            #expect(r.document.blocks.first?.type == .title)
            #expect(r.document.blocks.dropFirst().allSatisfy { $0.type != .title })
            // Merging the result with either side again adds no block (without a base, deletions come back, so only
            // the stamped no-base case is checked for blocks the result already holds).
            if b == nil {
                for side in [ours, theirs] {
                    let again = TextMerge.merge(base: nil, ours: r.document, theirs: side)
                    #expect(again.document.blocks.count == r.document.blocks.count, "seed \(seed) remerge grew")
                }
            } else {
                #expect(TextMerge.merge(base: ours, ours: r.document, theirs: ours).document == r.document)
            }
        }
    }

    @Test(arguments: 0..<50)
    func identicalInputsGiveTheIdenticalDocument(seed: Int) {
        let (_, ours, _) = scenario(seed: UInt64(seed))
        #expect(TextMerge.merge(base: ours, ours: ours, theirs: ours).document == ours)
        #expect(TextMerge.merge(base: nil, ours: ours, theirs: ours).document == ours)
    }

    @Test func aRepeatedIDKeepsBothBlocks() {
        let ours = doc([p("T", "Title", .title), p("A", "one"), p("A", "dup")])
        let r = TextMerge.merge(base: nil, ours: ours, theirs: ours)
        #expect(texts(r.document) == ["Title", "one", "dup"])
    }

    @Test func syncAndConflictRoundTripAndBadShapesReadAsAbsent() throws {
        var b = p("A", "x")
        b.sync = TextBlockSync(rev: "abcd0123", seq: 3, past: ["ffff0000.2"])
        b.conflict = TextConflictMark(of: "Z", from: "iPad")
        let d = doc([b])
        let back = try NibJSON.decode(TextDocument.self, from: NibJSON.encode(d))
        #expect(back == d)
        let bad = #"{"format":"nib.text","blocks":[{"id":"A","type":"paragraph","text":"x","sync":5,"conflict":"no"}]}"#
        let read = try NibJSON.decode(TextDocument.self, from: Data(bad.utf8))
        #expect(read.blocks[0].sync == nil && read.blocks[0].conflict == nil)
    }

    /// A reply added to a comment the other device deleted, or a comment edited there, stays (with the comment) in
    /// either order of merging, and no field conflict is reported; a comment one side deleted and the other left
    /// alone still goes (the reply used to be dropped).
    @Test func aChangedCommentOrReplyOutlivesItsDeletionOnTheOtherSide() {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        func marked(_ id: String, _ text: String, _ comment: String) -> TextBlock {
            var run = TextRun(start: 0, length: text.count)
            run.commentIDs = [comment]
            return TextBlock(id: id, type: .paragraph, text: text, runs: [run])
        }
        var base = doc([p("T", "Title", .title), marked("A", "one", "c1"), marked("B", "two", "c2"), marked("C", "three", "c3")])
        base.comments = ["c1": TextComment(text: "first", created: when), "c2": TextComment(text: "second", created: when),
                         "c3": TextComment(text: "third", created: when,
                                           replies: ["r0": TextCommentReply(text: "old reply", created: when)])]
        var ours = base, theirs = base
        // Ours: a reply on c1, c2 reworded, c3's reply edited.
        ours.comments["c1"]?.replies["r1"] = TextCommentReply(text: "a reply", created: when)
        ours.comments["c2"]?.text = "second, reworded"
        ours.comments["c3"]?.replies["r0"]?.text = "old reply, edited"
        // Theirs: c1 and c2 deleted with their marks, c3's reply deleted.
        theirs.comments["c1"] = nil
        theirs.comments["c2"] = nil
        theirs.blocks[1] = p("A", "one")
        theirs.blocks[2] = p("B", "two")
        theirs.comments["c3"]?.replies["r0"] = nil
        for (x, y) in [(ours, theirs), (theirs, ours)] {
            let r = TextMerge.merge(base: base, ours: x, theirs: y)
            #expect(r.document.comments["c1"]?.replies["r1"]?.text == "a reply")
            #expect(r.document.comments["c2"]?.text == "second, reworded")
            #expect(r.document.comments["c3"]?.replies["r0"]?.text == "old reply, edited")
            #expect(r.fieldConflicts.isEmpty, "\(r.fieldConflicts)")
        }
        // The only comment deleted (the file then has no comments field) while the other side replied: kept.
        var lone = base
        lone.comments = ["c1": TextComment(text: "first", created: when)]
        var replied = lone, emptied = lone
        replied.comments["c1"]?.replies["r1"] = TextCommentReply(text: "a reply", created: when)
        emptied.comments = [:]
        emptied.blocks[1] = p("A", "one")
        for (x, y) in [(replied, emptied), (emptied, replied)] {
            let r = TextMerge.merge(base: lone, ours: x, theirs: y)
            #expect(r.document.comments["c1"]?.replies["r1"]?.text == "a reply")
            #expect(r.fieldConflicts.isEmpty, "\(r.fieldConflicts)")
        }
        // Deleted on one side, untouched on the other: gone.
        var deleted = base
        deleted.comments["c1"] = nil
        deleted.blocks[1] = p("A", "one")
        #expect(TextMerge.merge(base: base, ours: base, theirs: deleted).document.comments["c1"] == nil)
        #expect(TextMerge.merge(base: base, ours: deleted, theirs: base).document.comments["c1"] == nil)
    }
}
