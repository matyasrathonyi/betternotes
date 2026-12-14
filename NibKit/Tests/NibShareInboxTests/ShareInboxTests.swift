import Foundation
import NibFormat
import NibTextExchange
import Testing
import UniformTypeIdentifiers
@testable import NibShareInbox

/// The share extension's hand-off: what it copies, what it refuses, and what the app reads back.
@Suite struct ShareInboxTests {
    final class Scratch {
        let base: URL
        let inbox: ShareInbox
        init() throws {
            base = FileManager.default.temporaryDirectory.appending(path: "nib-share-\(UUID().uuidString)",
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

        /// A sparse file of `bytes` (no disk used), for the size caps.
        func bigFile(_ name: String, bytes: UInt64) throws -> URL {
            let url = try file(name, bytes: 0)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: bytes)
            try handle.close()
            return url
        }
    }

    // MARK: Limits

    @Test func limitsMatchTheTextImporter() {
        #expect(ShareLimits.maxTextBytes == TextImportLimits.maxMarkdownBytes)
        #expect(ShareLimits.maxImageBytes == TextImportLimits.maxImageBytes)
        #expect(ShareLimits.maxShareBytes == TextImportLimits.maxTotalImageBytes)
    }

    @Test func oversizedFilesAreRefusedAndNothingIsCopied() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let image = try s.bigFile("huge.jpg", bytes: ShareLimits.maxImageBytes + 1)
        #expect(throws: ShareError.tooLarge("huge.jpg")) { try draft.addFile(copying: image, name: "huge.jpg", kind: .image) }
        let markdown = try s.bigFile("long.md", bytes: UInt64(ShareLimits.maxTextBytes) + 1)
        #expect(throws: ShareError.tooLarge("long.md")) { try draft.addFile(copying: markdown, name: "long.md", kind: .markdown) }
        #expect(draft.files.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: draft.folder.path).isEmpty)
    }

    @Test func theShareTotalIsCapped() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let half = ShareLimits.maxShareBytes / 2 + 1
        try draft.addFile(copying: try s.bigFile("a.pdf", bytes: half), name: "a.pdf", kind: .pdf)
        #expect(throws: ShareError.tooLarge("b.pdf")) {
            try draft.addFile(copying: try s.bigFile("b.pdf", bytes: half), name: "b.pdf", kind: .pdf)
        }
        #expect(draft.files == ["a.pdf"])
    }

    @Test func tooMuchTextIsRefusedAtCommit() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let text = String(repeating: "a", count: ShareLimits.maxTextBytes + 1)
        #expect(throws: ShareError.tooLarge("text")) { try draft.commit(ShareRecord(text: text)) }
        #expect(s.inbox.pending().isEmpty)
    }

    // MARK: Hand-off

    @Test func onlyFinishedSharesArePending() throws {
        let s = try Scratch()
        let open = try s.inbox.begin()
        try open.addFile(copying: try s.file("Scan.pdf"), name: "Scan.pdf", kind: .pdf)
        #expect(s.inbox.pending().isEmpty, "a share being written is never read")
        let done = try s.inbox.begin()
        try done.addFile(copying: try s.file("One.jpg"), name: "One.jpg", kind: .image)
        try done.addFile(copying: try s.file("One.jpg"), name: "One.jpg", kind: .image)
        try done.nameFirstFile("Trip: day 1/2")
        try done.commit(ShareRecord(title: "Trip: day 1/2", folder: "School/Maths"))
        let pending = s.inbox.pending()
        #expect(pending.count == 1)
        let share = try #require(pending.first)
        #expect(share.record?.files == ["Trip- day 1-2.jpg", "One 2.jpg"])
        #expect(share.files.map(\.lastPathComponent) == ["Trip- day 1-2.jpg", "One 2.jpg"])
        #expect(share.record?.folder == "School/Maths")
        s.inbox.remove(share)
        #expect(s.inbox.pending().isEmpty)
        open.discard()
    }

    @Test func abandonedDraftsGoAfterADay() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        s.inbox.removeAbandonedDrafts(now: Date())
        #expect(FileManager.default.fileExists(atPath: draft.folder.path))
        s.inbox.removeAbandonedDrafts(now: Date().addingTimeInterval(25 * 3600))
        #expect(!FileManager.default.fileExists(atPath: draft.folder.path))
    }

    /// A record that names files outside its folder, or links, gets none of them.
    @Test func recordsNeverReachOutsideTheirFolder() throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let secret = try s.file("secret.pdf")
        try FileManager.default.createSymbolicLink(at: draft.folder.appending(path: "link.pdf"), withDestinationURL: secret)
        try draft.commit(ShareRecord())
        let share = try #require(s.inbox.pending().first)
        var record = try #require(share.record)
        record.files = ["../../src/secret.pdf", "/etc/hosts", ".hidden", "link.pdf"]
        try JSONEncoder.share.encode(record).write(to: share.folder.appending(path: "share.json"))
        let reread = try #require(s.inbox.pending().first)
        #expect(reread.files.isEmpty)
    }

    @Test func unsafeFoldersFallBackToTheTop() throws {
        #expect(ShareRecord.isSafeFolder(""))
        #expect(ShareRecord.isSafeFolder("School/Maths"))
        for bad in ["/School", "../x", "a/../b", "a//b", ".hidden", "a/"] { #expect(!ShareRecord.isSafeFolder(bad), "\(bad)") }
        let s = try Scratch()
        let draft = try s.inbox.begin()
        try draft.commit(ShareRecord(text: "hi", folder: "../../elsewhere"))
        #expect(s.inbox.pending().first?.record?.folder == "")
    }

    @Test func foldersAndLastFolderRoundTrip() throws {
        let s = try Scratch()
        #expect(s.inbox.folders().isEmpty)
        #expect(s.inbox.lastFolder == nil)
        try s.inbox.writeFolders(["b", "A/c", "a", "../bad"])
        #expect(s.inbox.folders() == ["a", "A/c", "b"])
        s.inbox.setLastFolder("A/c")
        #expect(s.inbox.lastFolder == "A/c")
        s.inbox.setLastFolder("")
        #expect(s.inbox.lastFolder == "")
    }

    // MARK: Titles and text

    @Test func titlesPreferTypedThenPageThenFirstLine() {
        #expect(ShareRecord(title: "Mine", url: "https://example.com/x", urlTitle: "Page").resolvedTitle == "Mine")
        #expect(ShareRecord(url: "https://example.com/x", urlTitle: "Page\ntitle").resolvedTitle == "Page title")
        #expect(ShareRecord(text: "\n\n  First line  \nsecond").resolvedTitle == "First line")
        #expect(ShareRecord(url: "https://example.com/x").resolvedTitle == "example.com")
        #expect(ShareRecord().resolvedTitle == "Shared Note")
        let long = String(repeating: "word ", count: 40)
        let cut = ShareRecord(text: long).resolvedTitle
        #expect(cut.count <= ShareLimits.maxSuggestedTitle + 1 && cut.hasSuffix("\u{2026}"))
        #expect(ShareRecord(url: "javascript:alert(1)").webURL == nil)
        #expect(ShareRecord(url: "file:///etc/hosts").webURL == nil)
    }

    // MARK: The loader (what the extension does with the share sheet's items)

    @MainActor @Test func photosBecomeImageFilesCopiedAsFiles() async throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let item = NSExtensionItem()
        item.attachments = try (1...3).map { i in
            let source = try s.file("IMG_\(i).jpg")
            let provider = NSItemProvider()
            provider.suggestedName = "IMG_\(i)"
            provider.registerFileRepresentation(for: .jpeg) { done in done(source, false, nil); return nil }
            return provider
        }
        let result = await ShareItemLoader(draft: draft).load([item])
        #expect(result.files.map(\.kind) == [.image, .image, .image])
        // The system hands over its own copy; its extension (jpg or jpeg) is kept.
        #expect(result.files.map { ($0.name as NSString).deletingPathExtension } == ["IMG_1", "IMG_2", "IMG_3"])
        #expect(result.summary == "3 images, one notebook")
        #expect(result.suggestedTitle == "IMG_1")
        #expect(result.refused.isEmpty)
    }

    /// Photos gives no suggested name: the handed-over file's own name is used.
    @MainActor @Test func aPhotoWithoutASuggestedNameKeepsItsFileName() async throws {
        let s = try Scratch()
        let source = try s.file("IMG_0042.HEIC")
        let provider = NSItemProvider()
        provider.registerFileRepresentation(for: .heic) { done in done(source, false, nil); return nil }
        let result = await ShareItemLoader(draft: try s.inbox.begin()).load([item(provider)])
        #expect(result.files.map(\.kind) == [.image])
        #expect(result.suggestedTitle == "IMG_0042")
    }

    @MainActor @Test func aPageLinkWithItsTitleAndSelectedText() async throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "A page")
        item.attachments = [NSItemProvider(object: try #require(URL(string: "https://example.com/p")) as NSURL),
                            NSItemProvider(object: "Selected words\nand more" as NSString)]
        let result = await ShareItemLoader(draft: draft).load([item])
        #expect(result.url == "https://example.com/p")
        #expect(result.urlTitle == "A page")
        #expect(result.text == "Selected words\nand more")
        #expect(result.files.isEmpty)
        #expect(result.summary == "Link")
        #expect(result.suggestedTitle == "A page")
    }

    @MainActor @Test func aLinkSharedAsTextIsALink() async throws {
        let s = try Scratch()
        let result = await ShareItemLoader(draft: try s.inbox.begin())
            .load([item(NSItemProvider(object: "https://example.com/x" as NSString))])
        #expect(result.url == "https://example.com/x")
        #expect(result.text == nil)
    }

    @MainActor @Test func filesOfOtherKindsAreRefused() async throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let zip = try s.file("archive.zip")
        let provider = NSItemProvider()
        provider.suggestedName = "archive.zip"
        provider.registerFileRepresentation(for: .zip) { done in done(zip, false, nil); return nil }
        let result = await ShareItemLoader(draft: draft).load([item(provider)])
        #expect(result.isEmpty)
        #expect(result.refused == [.unsupported("archive.zip")])
        let other = NSItemProvider(object: try #require(URL(string: "ftp://example.com/x")) as NSURL)
        #expect(await ShareItemLoader(draft: draft).load([item(other)]).refused == [.nothingToAdd])
    }

    @MainActor @Test func pdfMarkdownAndWordAreFiles() async throws {
        let s = try Scratch()
        let draft = try s.inbox.begin()
        let providers = try [("Report.pdf", UTType.pdf), ("Notes.md", UTType("net.daringfireball.markdown")),
                             ("Letter.docx", UTType("org.openxmlformats.wordprocessingml.document"))]
            .compactMap { name, type -> NSItemProvider? in
                guard let type else { return nil }
                let source = try s.file(name)
                let provider = NSItemProvider()
                provider.suggestedName = name
                provider.registerFileRepresentation(for: type) { done in done(source, false, nil); return nil }
                return provider
            }
        let result = await ShareItemLoader(draft: draft).load([item(providers)])
        #expect(result.files.first?.kind == .pdf)
        #expect(result.files.count == providers.count)
        #expect(result.files.map(\.name).first == "Report.pdf")
        #expect(result.summary == "\(providers.count) files")
    }

    private func item(_ providers: NSItemProvider...) -> NSExtensionItem { item(providers) }
    private func item(_ providers: [NSItemProvider]) -> NSExtensionItem {
        let item = NSExtensionItem()
        item.attachments = providers
        return item
    }
}
