import Foundation
import NibFormat
@testable import NibTextExchange
import Testing

/// File > Convert Markdown to Word and Convert Word to Markdown (`TextConversion`). Every input is generated here.
@Suite struct TextConversionTests {
    static func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "convert-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func documentXML(_ docx: Data) throws -> String {
        String(decoding: try DocxExportTests.parts(docx)["word/document.xml"] ?? Data(), as: UTF8.self)
    }

    @Test func markdownToWordEmbedsImagesFromItsFolderOnly() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = root.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: notes.appending(path: "attachments"), withIntermediateDirectories: true)
        try DocxExportTests.png().write(to: notes.appending(path: "attachments/inside.png"))
        try DocxExportTests.png().write(to: root.appending(path: "outside.png"))
        let md = notes.appending(path: "Note.md")
        try Data("# Trip\n\nText **bold**.\n\n![in](attachments/inside.png)\n\n![out](../outside.png)\n".utf8).write(to: md)

        let out = try TextConversion.word(fromMarkdownAt: md)
        #expect(out.fileExtension == "docx")
        let parts = try DocxExportTests.parts(out.data)
        let media = parts.keys.filter { $0.hasPrefix("word/media/") }
        #expect(media.count == 1)
        let xml = try Self.documentXML(out.data)
        #expect(xml.contains("Trip"))
        #expect(xml.contains("w:val=\"\(WordML.StyleID.title)\""))
        // The image outside the note's folder stays a link with its alt text.
        #expect(xml.contains(">out<"))
    }

    @Test func markdownWithoutHeadingGetsNoTitle() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let md = root.appending(path: "Plain name.md")
        try Data("Just a paragraph.\n".utf8).write(to: md)
        let xml = try Self.documentXML(try TextConversion.word(fromMarkdownAt: md).data)
        #expect(!xml.contains("w:val=\"\(WordML.StyleID.title)\""))
        #expect(!xml.contains("Plain name"))
        #expect(xml.contains("Just a paragraph."))
    }

    @Test func tooLargeMarkdownIsRefused() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let md = root.appending(path: "big.md")
        try Data(repeating: UInt8(ascii: "a"), count: TextImportLimits.maxMarkdownBytes + 1).write(to: md)
        #expect(throws: MarkdownImport.Failure.tooLarge) { try TextConversion.word(fromMarkdownAt: md) }
    }

    @Test func wordToMarkdownWritesImagesBeside() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let docx = root.appending(path: "Report.docx")
        try DocxExportTests.sampleDocx().write(to: docx)
        let out = try TextConversion.markdown(fromWordAt: docx)
        #expect(out.fileExtension == "md")
        let text = String(decoding: out.data, as: UTF8.self)
        #expect(!out.images.isEmpty)
        for image in out.images { #expect(text.contains("](\(image.name))")) }
        #expect(!text.contains("asset-"))

        let staged = try TextConversion.stage(out, name: "Report", in: root)
        #expect(staged.item.lastPathComponent == "Report (Markdown)")
        let listed = try FileManager.default.contentsOfDirectory(atPath: staged.item.path).sorted()
        #expect(listed == (["Report.md"] + out.images.map(\.name)).sorted())
        #expect(staged.folder.lastPathComponent.hasPrefix("convert-"))
        #expect(staged.folder.deletingLastPathComponent() == root)
        #expect(staged.item.deletingLastPathComponent() == staged.folder)
    }

    @Test func notAWordFileIsRefused() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let docx = root.appending(path: "fake.docx")
        try Data("not a zip".utf8).write(to: docx)
        #expect(throws: DocxImport.Failure.notAWordDocument) { try TextConversion.markdown(fromWordAt: docx) }
    }

    @Test func stagingWritesOneFileAndCleansUpOnFailure() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = TextConversion.Output(fileExtension: "docx", data: Data("x".utf8), images: [])
        let staged = try TextConversion.stage(out, name: "../evil/na:me", in: root)
        #expect(staged.item.lastPathComponent == "-evil-na-me.docx")
        #expect(staged.folder.deletingLastPathComponent() == root)
        #expect(try Data(contentsOf: staged.item) == Data("x".utf8))
        // A source named like the staging folder still cleans up by its folder.
        let alike = try TextConversion.stage(out, name: "convert-notes", in: root)
        #expect(alike.folder != alike.item && alike.folder.lastPathComponent.hasPrefix("convert-"))

        // Image names never make folders or climb out.
        let odd = TextConversion.Output(fileExtension: "md", data: Data("t".utf8),
                                        images: [.init(name: "a.png", data: Data([1])), .init(name: "x/../../b.png", data: Data([2]))])
        let staged2 = try TextConversion.stage(odd, name: "N", in: root)
        #expect(try FileManager.default.contentsOfDirectory(atPath: staged2.item.path).sorted() == ["N.md", "a.png"])

        let fileNotFolder = root.appending(path: "plain-file")
        try Data().write(to: fileNotFolder)
        #expect(throws: (any Error).self) { try TextConversion.stage(out, name: "N", in: fileNotFolder) }
    }

    @Test func cleanNames() {
        #expect(TextConversion.cleanName("") == "Converted")
        #expect(TextConversion.cleanName("...") == "Converted")
        #expect(TextConversion.cleanName(".hidden") == "hidden")
        #expect(TextConversion.cleanName("a/b:c") == "a-b-c")
        #expect(TextConversion.cleanName(" ..") == "Converted")
        #expect(TextConversion.cleanName(". .") == "Converted")
        #expect(TextConversion.cleanName(String(repeating: "\u{00E9}", count: 150)).utf8.count <= 200)
    }

    @Test func folderAccessIsAskedOnlyForUnreadableImages() throws {
        let root = try Self.folder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: "locked").path)
            try? FileManager.default.removeItem(at: root)
        }
        try DocxExportTests.png().write(to: root.appending(path: "here.png"))
        let readable = root.appending(path: "a.md")
        try Data("![x](here.png) ![y](missing.png) ![z](https://example.com/z.png) ![w](../w.png)\n".utf8).write(to: readable)
        #expect(!TextConversion.imagesNeedFolderAccess(markdownAt: readable))

        let locked = root.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try DocxExportTests.png().write(to: locked.appending(path: "img.png"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let blocked = root.appending(path: "b.md")
        try Data("![x](locked/img.png)\n".utf8).write(to: blocked)
        #expect(TextConversion.imagesNeedFolderAccess(markdownAt: blocked))
    }
}
