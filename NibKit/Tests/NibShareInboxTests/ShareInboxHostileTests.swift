import Foundation
import Testing
import UniformTypeIdentifiers
@testable import NibShareInbox

/// Adversarial cases for the share hand-off: names from other apps, links and files the sheet must
/// not take, and shares the app must keep until they are in the library.
@Suite struct ShareInboxHostileTests {
    final class Scratch {
        let base: URL
        let inbox: ShareInbox
        init() throws {
            base = FileManager.default.temporaryDirectory.appending(path: "nib-share-hostile-\(UUID().uuidString)",
                                                                    directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            inbox = ShareInbox(groupContainer: base.appending(path: "group", directoryHint: .isDirectory))
        }
        deinit { try? FileManager.default.removeItem(at: base) }

        func file(_ name: String, bytes: Int = 16) throws -> URL {
            let url = base.appending(path: "src-\(UUID().uuidString)", directoryHint: .isDirectory).appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: bytes).write(to: url)
            return url
        }

        /// A committed share with one file, as the extension leaves it.
        func committedShare() throws -> PendingShare {
            let draft = try inbox.begin()
            try draft.addFile(copying: try file("a.pdf"), name: "a.pdf", kind: .pdf)
            try draft.commit(ShareRecord())
            return try #require(inbox.pending().first)
        }
    }

    // MARK: Names from other apps

    /// APFS takes 255 UTF-16 units of the decomposed name: a Korean syllable is three, a family emoji eight.
    @Test func longNamesInWideScriptsAreStillCopied() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        for (long, ext) in [(String(repeating: "\u{D55C}\u{AD6D}", count: 60), "pdf"),
                            (String(repeating: "\u{65E5}\u{672C}", count: 70), "pdf"),
                            (String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", count: 40), "jpg")] {
            let name = try draft.addFile(copying: try s.file("x.\(ext)"), name: "\(long).\(ext)", kind: ext == "pdf" ? .pdf : .image)
            #expect(ShareNames.diskLength(name) <= 255)
            #expect(name.hasSuffix(".\(ext)"))
            // Joined emoji lose their joiners (U+200D is a control character to Foundation); other names keep their start.
            if ext == "pdf" { #expect(name.hasPrefix(String(long.prefix(2)))) }
        }
    }

    @Test func aLongTitleInAWideScriptRenamesTheFirstFile() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        try draft.addFile(copying: try s.file("a.pdf"), name: "a.pdf", kind: .pdf)
        try draft.nameFirstFile(String(repeating: "\u{D55C}", count: 110))
        #expect(ShareNames.diskLength(draft.files.first ?? "") <= 255)
        #expect(draft.files.first?.hasSuffix(".pdf") == true)
    }

    @Test func titlesAndNamesNeverLeaveTheShareFolder() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        for hostile in ["../../escape.pdf", "/etc/passwd.pdf", "..", ".", "", ".hidden.pdf", "a\u{0}b.pdf", "a:b\\c.pdf"] {
            let name = try draft.addFile(copying: try s.file("x.pdf"), name: hostile, kind: .pdf)
            #expect(ShareRecord.isSafeFileName(name), "\(hostile) -> \(name)")
        }
        try draft.nameFirstFile("../../../Documents/x")
        #expect(ShareRecord.isSafeFileName(draft.files[0]))
        let inside = try FileManager.default.contentsOfDirectory(atPath: draft.folder.path)
        #expect(Set(inside) == Set(draft.files))
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.base.path).sorted().allSatisfy { $0 == "group" || $0.hasPrefix("src-") })
    }

    // MARK: What the sheet must not take

    /// A symbolic link handed over (as a file representation or as a file URL) is refused, never copied as a link.
    @MainActor @Test func aSymbolicLinkIsRefused() async throws {
        let s = try Scratch()
        let target = try s.file("secret.pdf")
        let link = s.base.appending(path: "link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let draft = try s.inbox.begin()
        #expect(throws: ShareError.unsupported("link.pdf")) { try draft.addFile(copying: link, name: "link.pdf", kind: .pdf) }
        let provider = NSItemProvider(object: link as NSURL)
        let result = await ShareItemLoader(draft: draft).load([item(provider)])
        #expect(result.files.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: draft.folder.path).isEmpty)
    }

    @MainActor @Test func linksWithOtherSchemesAreRefused() async throws {
        let s = try Scratch()
        for raw in ["javascript:alert(1)", "data:text/html,<b>x</b>", "file:///etc/hosts", "nib://open/x", "mailto:a@b.c"] {
            let url = try #require(URL(string: raw))
            let draft = try s.inbox.begin()
            let asURL = await ShareItemLoader(draft: draft).load([item(NSItemProvider(object: url as NSURL))])
            #expect(asURL.url == nil, "\(raw)")
            let asText = await ShareItemLoader(draft: draft).load([item(NSItemProvider(object: raw as NSString))])
            #expect(asText.url == nil, "\(raw)")
            #expect(ShareRecord(url: raw).webURL == nil, "\(raw)")
        }
    }

    // MARK: Text beside files

    /// An app that shares an image together with text or a link (a post with its caption and address): the sheet
    /// says the text is left out instead of taking it silently and dropping it in the app.
    @MainActor @Test func textBesideFilesIsNamedAsLeftOut() async throws {
        let s = try Scratch()
        let source = try s.file("photo.jpg")
        let image = NSItemProvider()
        image.registerFileRepresentation(for: .jpeg) { done in done(source, false, nil); return nil }
        let link = NSItemProvider(object: try #require(URL(string: "https://example.com/post")) as NSURL)
        let caption = NSItemProvider(object: "A caption" as NSString)
        let result = await ShareItemLoader(draft: try s.inbox.begin()).load([item(image, link, caption)])
        #expect(result.files.count == 1)
        // The app imports only the files of a share with files (ShareRecord.isText is false).
        #expect(!ShareRecord(text: result.text, url: result.url, files: ["photo.jpg"]).isText)
        #expect(result.leftOut != nil)
        let plain = await ShareItemLoader(draft: try s.inbox.begin()).load([item(caption)])
        #expect(plain.leftOut == nil)
    }

    // MARK: Keeping shares until they are in the library

    @Test func aShareWithNothingLeftGoes() throws {
        let s = try Scratch()
        let share = try s.committedShare()
        #expect(s.inbox.finish(share, done: true) == .removed)
        #expect(s.inbox.pending().isEmpty)
    }

    /// A share with something left to import (a full disk, a library that refused the write) stays for the next
    /// activation, and goes after `ShareInbox.maxAttempts` tries so a share that can never import does not stay.
    @Test func aFailedShareStaysForTheNextTriesThenGoes() throws {
        let s = try Scratch()
        _ = try s.committedShare()
        for attempt in 1..<ShareInbox.maxAttempts {
            let share = try #require(s.inbox.pending().first)
            #expect(s.inbox.finish(share, done: false) == .kept(attempt: attempt))
            #expect(share.files.count == 1)
        }
        let last = try #require(s.inbox.pending().first)
        #expect(s.inbox.finish(last, done: false) == .removed)
        #expect(s.inbox.pending().isEmpty)
    }

    /// One failed file in a multi-file share. The files that made their items come off the share at
    /// once; only the failed one stays for the next try, so the next pass does not import the others again.
    @Test func importedFilesComeOffTheShareAndOnlyTheFailedOneStays() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        for name in ["a.pdf", "b.pdf", "c.md"] {
            try draft.addFile(copying: try s.file(name), name: name, kind: name.hasSuffix("md") ? .markdown : .pdf)
        }
        try draft.commit(ShareRecord(title: "Trip"))
        var share = try #require(s.inbox.pending().first)
        share = s.inbox.markImported(["a.pdf"], in: share)
        share = s.inbox.markImported(["c.md"], in: share)
        #expect(s.inbox.finish(share, done: false) == .kept(attempt: 1))
        let next = try #require(s.inbox.pending().first)
        #expect(next.record?.files == ["b.pdf"])
        #expect(next.files.map(\.lastPathComponent) == ["b.pdf"])
        #expect(next.record?.title == "Trip")
        let left = try FileManager.default.contentsOfDirectory(atPath: next.folder.path).sorted()
        #expect(left == ["attempts", "b.pdf", "share.json"])
    }

    /// Betternotes killed in the middle of a share. What was imported before the kill is already off
    /// the share on disk (no `finish` ran), so the next launch imports only the rest.
    @Test func aShareCutShortByAKillResumesWithTheRest() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        for name in ["a.pdf", "b.pdf", "p1.jpg", "p2.jpg"] {
            try draft.addFile(copying: try s.file(name), name: name, kind: name.hasSuffix("jpg") ? .image : .pdf)
        }
        try draft.commit(ShareRecord())
        let first = try #require(s.inbox.pending().first)
        s.inbox.markImported(["a.pdf"], in: first)
        // Killed here. The next launch reads the inbox from disk again.
        let relaunched = try #require(s.inbox.pending().first)
        #expect(relaunched.record?.files == ["b.pdf", "p1.jpg", "p2.jpg"])
        let afterImages = s.inbox.markImported(["p1.jpg", "p2.jpg"], in: s.inbox.markImported(["b.pdf"], in: relaunched))
        #expect(afterImages.record?.files == [])
        #expect(afterImages.files.isEmpty)
        #expect(s.inbox.finish(afterImages, done: true) == .removed)
        #expect(s.inbox.pending().isEmpty)
    }

    /// The unit driver the app runs: each PDF, Markdown or Word file alone in order, then the images as one unit; a
    /// unit that failed stays, the rest come off at once, and the next pass imports only what is left.
    @Test func filesImportOneUnitAtATimeAndOnlyAFailedUnitStays() async throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        for name in ["p1.jpg", "a.pdf", "b.pdf", "p2.jpg", "c.md"] {
            let kind: ShareFileKind = name.hasSuffix("jpg") ? .image : name.hasSuffix("md") ? .markdown : .pdf
            try draft.addFile(copying: try s.file(name), name: name, kind: kind)
        }
        try draft.commit(ShareRecord())
        let isImage: (URL) -> Bool = { $0.pathExtension == "jpg" }
        var seen: [[String]] = []
        let first = try #require(s.inbox.pending().first)
        let pass1 = await s.inbox.importFiles(of: first, isImage: isImage) { unit -> [String] in
            let names = unit.map(\.lastPathComponent)
            seen.append(names)
            return names == ["b.pdf"] ? [] : names
        }
        #expect(seen == [["a.pdf"], ["b.pdf"], ["c.md"], ["p1.jpg", "p2.jpg"]])
        #expect(pass1.made == ["a.pdf", "c.md", "p1.jpg", "p2.jpg"])
        #expect(!pass1.done)
        #expect(s.inbox.finish(first, done: pass1.done) == .kept(attempt: 1))

        seen = []
        let second = try #require(s.inbox.pending().first)
        let pass2 = await s.inbox.importFiles(of: second, isImage: isImage) { unit -> [String] in
            seen.append(unit.map(\.lastPathComponent))
            return unit.map(\.lastPathComponent)
        }
        #expect(seen == [["b.pdf"]])
        #expect(pass2.done)
        #expect(s.inbox.finish(second, done: pass2.done) == .removed)
        #expect(s.inbox.pending().isEmpty)
    }

    /// With share.json not writable (a full disk), the imported files still go, so the next
    /// pass does not import them again.
    @Test func importedFilesGoEvenWhenTheRecordCannotBeRewritten() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        for name in ["a.pdf", "b.pdf"] { try draft.addFile(copying: try s.file(name), name: name, kind: .pdf) }
        try draft.commit(ShareRecord())
        let share = try #require(s.inbox.pending().first)
        // An atomic write cannot replace a folder: the rewrite fails as on a full disk.
        let record = share.folder.appending(path: "share.json")
        let saved = try Data(contentsOf: record)
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
        let after = s.inbox.markImported(["a.pdf"], in: share)
        #expect(after.record?.files == ["b.pdf"])
        #expect(!FileManager.default.fileExists(atPath: share.folder.appending(path: "a.pdf").path))
        // With the old record back (what is on disk after the failed write), only b.pdf is there to import.
        try FileManager.default.removeItem(at: record)
        try saved.write(to: record)
        let next = try #require(s.inbox.pending().first)
        #expect(next.record?.files == ["a.pdf", "b.pdf"])
        #expect(next.files.map(\.lastPathComponent) == ["b.pdf"])
    }

    /// A link shared beside a file is left out (the sheet says so). Once the file is in, the
    /// share must not read as a link share, or a kill before `finish` would add the link as a document next time.
    @Test func textBesideFilesNeverBecomesADocument() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        try draft.addFile(copying: try s.file("a.pdf"), name: "a.pdf", kind: .pdf)
        try draft.commit(ShareRecord(text: "caption", url: "https://example.com", urlTitle: "Example"))
        let share = try #require(s.inbox.pending().first)
        s.inbox.markImported(["a.pdf"], in: share)
        let next = try #require(s.inbox.pending().first)
        #expect(next.record?.isText == false)
        #expect(next.record?.url == nil)
        #expect(next.record?.text == nil)
    }

    @Test func markingNothingChangesNothing() throws {
        let s = try Scratch()
        let share = try s.committedShare()
        let same = s.inbox.markImported([], in: share)
        #expect(same.record == share.record)
        #expect(s.inbox.pending().first?.files.count == 1)
    }

    /// A share with something left whose attempt counter cannot be written (a full disk; here a folder in its place)
    /// stays: it is never dropped on a failed write.
    @Test func aShareWhoseCounterCannotBeWrittenStays() throws {
        let s = try Scratch()
        let share = try s.committedShare()
        try FileManager.default.createDirectory(at: share.folder.appending(path: "attempts"), withIntermediateDirectories: false)
        #expect(s.inbox.finish(share, done: false) == .kept(attempt: 1))
        #expect(s.inbox.finish(share, done: false) == .kept(attempt: 1))
        #expect(s.inbox.pending().count == 1)
        #expect(s.inbox.finish(share, done: true) == .removed)
    }

    @Test func anUnreadableShareGoesAtOnce() throws {
        let s = try Scratch()
        let folder = s.inbox.root.appending(path: "\(UUID().uuidString).share", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.appending(path: "share.json"))
        let share = try #require(s.inbox.pending().first)
        #expect(share.record == nil)
        #expect(s.inbox.finish(share, done: false) == .removed)
        #expect(s.inbox.pending().isEmpty)
    }

    private func item(_ providers: NSItemProvider...) -> NSExtensionItem {
        let item = NSExtensionItem()
        item.attachments = providers
        return item
    }
}
