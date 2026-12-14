import Foundation
import Testing
@testable import NibShareInbox

/// Text and links from the share sheet as Markdown: what goes into the note, where it goes, and the
/// sheet's list of notes.
@Suite struct ShareMarkdownTests {
    @Test func aPageLinkIsAMarkdownLink() {
        let r = ShareRecord(url: "https://example.com/a", urlTitle: "Example Domain")
        #expect(r.markdown == "[Example Domain](https://example.com/a)")
        #expect(r.isText && r.resolvedTitle == "Example Domain")
    }

    @Test func aLinkWithoutATitleIsAnAutolink() {
        #expect(ShareRecord(url: "https://example.com/").markdown == "<https://example.com/>")
    }

    @Test func typedLineThenTextThenLink() {
        let r = ShareRecord(text: "Selected words\r\nsecond line\n\n", url: "https://example.com/", urlTitle: "Page",
                            line: "  read later \n now ")
        #expect(r.markdown == "read later now\n\nSelected words\nsecond line\n\n[Page](https://example.com/)")
    }

    @Test func linkTextAndAddressAreEscaped() {
        let r = ShareRecord(url: "https://en.wikipedia.org/wiki/Nib_(pen)", urlTitle: "Nib [pen] \\ wiki")
        #expect(r.markdown == "[Nib \\[pen\\] \\\\ wiki](<https://en.wikipedia.org/wiki/Nib_(pen)>)")
    }

    @Test func aLinkAlreadyInTheTextIsNotRepeated() {
        let r = ShareRecord(text: "Look at this https://example.com/x", url: "https://example.com/x", urlTitle: "X")
        #expect(r.markdown == "Look at this https://example.com/x")
    }

    @Test func onlyWebLinksBecomeLinks() {
        let r = ShareRecord(text: "hi", url: "javascript:alert(1)")
        #expect(r.markdown == "hi")
        #expect(ShareRecord(url: "file:///etc/passwd").markdown == "")
    }

    @Test func nulsAreDropped() {
        #expect(ShareRecord(text: "a\u{0}b", url: "https://example.com/", urlTitle: "T\u{0}").markdown
            == "ab\n\n[T](https://example.com/)")
    }

    /// Lists (the sheet's "Add to", the Shortcuts note picker) offer only notes that then resolve.
    @Test func onlyResolvableNotesArePickable() {
        #expect(ShareNoteChoice(path: "Reading/Links.md", title: "Links").isPickable)
        #expect(ShareNoteChoice(path: "Note with spaces.MD", title: "x").isPickable)
        #expect(!ShareNoteChoice(path: ".obsidian/x.md", title: "x").isPickable)
        #expect(!ShareNoteChoice(path: "Reading/.hidden.md", title: "x").isPickable)
        #expect(!ShareNoteChoice(path: "../outside.md", title: "x").isPickable)
        #expect(!ShareNoteChoice(path: "/abs/x.md", title: "x").isPickable)
        #expect(!ShareNoteChoice(path: "a//b.md", title: "x").isPickable)
        #expect(!ShareNoteChoice(path: "Book.nibnote", title: "x").isPickable)
        let long = String(repeating: "d/", count: 520) + "x.md"
        #expect(!ShareNoteChoice(path: long, title: "x").isPickable)
    }

    @Test func appendTargetsAreSafeMarkdownPaths() {
        #expect(ShareRecord(appendTo: "Reading/Links.md").appendTarget == "Reading/Links.md")
        #expect(ShareRecord(appendTo: "Links.MD").appendTarget == "Links.MD")
        #expect(ShareRecord(appendTo: nil).appendTarget == nil)
        #expect(ShareRecord(appendTo: "").appendTarget == nil)
        #expect(ShareRecord(appendTo: "../outside.md").appendTarget == nil)
        #expect(ShareRecord(appendTo: "/etc/x.md").appendTarget == nil)
        #expect(ShareRecord(appendTo: "Reading/.hidden.md").appendTarget == nil)
        #expect(ShareRecord(appendTo: "Book.nibnote").appendTarget == nil)
    }

    /// An older share (no `appendTo`, no `line`) still reads, as a new note.
    @Test func olderRecordsStillRead() throws {
        let json = #"{"version":1,"created":"2026-12-08T10:00:00Z","title":"","text":"hello","files":[],"folder":"Reading"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let r = try decoder.decode(ShareRecord.self, from: Data(json.utf8))
        #expect(r.appendTo == nil && r.line == nil && r.appendTarget == nil && r.markdown == "hello")
    }

    @Test func notesAndLastNoteRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "share-notes-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = ShareInbox(root: root)
        #expect(inbox.notes().isEmpty && inbox.lastNote == nil)
        try inbox.writeNotes([ShareNoteChoice(path: "Reading/Links.md", title: "Links"),
                              ShareNoteChoice(path: "../x.md", title: "Bad"),
                              ShareNoteChoice(path: "Plans.md", title: "Plans")])
        #expect(inbox.notes().map(\.path) == ["Reading/Links.md", "Plans.md"])
        #expect(inbox.notes().first?.folder == "Reading" && inbox.notes().last?.folder == "")
        inbox.setLastNote("Plans.md")
        #expect(inbox.lastNote == "Plans.md")
        inbox.setLastNote(nil)
        #expect(inbox.lastNote == nil)
        let many = (0..<300).map { ShareNoteChoice(path: "n\($0).md", title: "n\($0)") }
        try inbox.writeNotes(many)
        #expect(inbox.notes().count == ShareInbox.maxNoteChoices)
    }

    @Test func aCommittedTextShareKeepsItsTargetAndLine() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "share-commit-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = ShareInbox(root: root)
        let draft = try inbox.begin()
        try draft.commit(ShareRecord(url: "https://example.com/", urlTitle: "E", appendTo: "Links.md", line: "why"))
        let pending = inbox.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.record?.appendTarget == "Links.md" && pending.first?.record?.line == "why")
    }
}
