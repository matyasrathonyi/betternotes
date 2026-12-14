import Foundation
import UniformTypeIdentifiers
import NibMarkdown
import Testing
@testable import NibVault

@Suite struct VaultAttachmentSettingsTests {
    @Test func missingOrBrokenAppJSONGivesObsidianDefaults() {
        #expect(VaultAttachmentSettings.read(json: nil) == .obsidianDefault)
        #expect(VaultAttachmentSettings.read(json: Data("not json".utf8)) == .obsidianDefault)
        #expect(VaultAttachmentSettings.read(json: Data("{}".utf8)) == .obsidianDefault)
        let d = VaultAttachmentSettings.obsidianDefault
        #expect(d.location == .vaultRoot && !d.useMarkdownLinks && d.linkFormat == .shortest)
    }

    @Test func appJSONValuesAreRead() {
        let json = #"{"attachmentFolderPath":"./assets","useMarkdownLinks":true,"newLinkFormat":"relative"}"#
        let s = VaultAttachmentSettings.read(json: Data(json.utf8))
        #expect(s.location == .subfolder("assets") && s.useMarkdownLinks && s.linkFormat == .relative)
    }

    @Test func locationsAsObsidianNamesThem() {
        #expect(VaultAttachmentSettings.location("/") == .vaultRoot)
        #expect(VaultAttachmentSettings.location("") == .vaultRoot)
        #expect(VaultAttachmentSettings.location("./") == .besideNote)
        #expect(VaultAttachmentSettings.location("./attachments") == .subfolder("attachments"))
        #expect(VaultAttachmentSettings.location("Attachments") == .folder("Attachments"))
        #expect(VaultAttachmentSettings.location("/Files/Pics/") == .folder("Files/Pics"))
        // A path that climbs out of the vault is never used.
        #expect(VaultAttachmentSettings.location("../outside") == .vaultRoot)
    }

    @Test func folderForEachLocation() {
        let note = "Sub/Deeper/Note.md"
        #expect(VaultAttachmentSettings(location: .vaultRoot).folder(forNote: note) == "")
        #expect(VaultAttachmentSettings(location: .folder("Attachments")).folder(forNote: note) == "Attachments")
        #expect(VaultAttachmentSettings(location: .besideNote).folder(forNote: note) == "Sub/Deeper")
        #expect(VaultAttachmentSettings(location: .subfolder("attachments")).folder(forNote: note) == "Sub/Deeper/attachments")
        #expect(VaultAttachmentSettings(location: .besideNote).folder(forNote: "Root.md") == "")
    }
}

@Suite struct VaultAttachmentNamingTests {
    @Test func pastedImageNameIsObsidians() {
        let utc = TimeZone(identifier: "UTC")!
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute, c.second) = (2026, 12, 10, 9, 5, 7)
        let date = Calendar(identifier: .gregorian).date(from: { var x = c; x.timeZone = utc; return x }())!
        #expect(VaultAttachments.pastedImageBase(date, timeZone: utc) == "Pasted image 20261210090507")
    }

    @Test func collisionsNumberFromOne() {
        var taken: Set<String> = []
        func next() -> String {
            let n = VaultAttachments.availableName(base: "photo", ext: "jpg") { taken.contains(VaultPath.fold($0)) }
            taken.insert(VaultPath.fold(n))
            return n
        }
        #expect(next() == "photo.jpg")
        #expect(next() == "photo 1.jpg")
        #expect(next() == "photo 2.jpg")
        // Case-only differences collide, as on the Mac's file system.
        #expect(VaultAttachments.availableName(base: "PHOTO", ext: "JPG") { taken.contains(VaultPath.fold($0)) } == "PHOTO 3.JPG")
    }

    @Test func namesAreCleanedForTheFileSystemAndForLinks() {
        #expect(VaultAttachments.cleanName("Report final.pdf") == ("Report final", "pdf"))
        // Obsidian: `#`, `^` and `|` become spaces; brackets, parentheses and `%` stay.
        #expect(VaultAttachments.cleanName("a#b^c|d [1] (2) 5%.png") == ("a b c d [1] (2) 5%", "png"))
        #expect(VaultAttachments.cleanName("a/b:c.png") == ("a b c", "png"))
        #expect(VaultAttachments.cleanName(".hidden.png") == ("hidden", "png"))
        #expect(VaultAttachments.cleanName("...").base == "Attachment")
        #expect(VaultAttachments.cleanName("noext") == ("noext", ""))
        #expect(VaultAttachments.cleanName("Ünnep 東京.heic") == ("Ünnep 東京", "heic"))
    }

    @Test func embeddableFiles() {
        for n in ["a.png", "b.JPG", "c.pdf", "d.mp4", "e.m4a", "f.heic"] { #expect(VaultAttachments.isEmbeddable(n)) }
        for n in ["a.zip", "b.docx", "c", "d.md"] { #expect(!VaultAttachments.isEmbeddable(n)) }
    }
}

@Suite struct VaultAttachmentLinkTests {
    func index(_ paths: [String]) -> VaultIndex {
        VaultIndex(notes: paths.filter(VaultPath.isNote).map { VaultNote(path: $0, text: "") },
                   attachments: paths.filter { !VaultPath.isNote($0) })
    }

    @Test func defaultIsAWikilinkEmbedByName() {
        let idx = index(["Note.md", "Pasted image 20261210090507.png"])
        #expect(VaultAttachments.linkText(to: "Pasted image 20261210090507.png", from: "Note.md", index: idx,
                                          settings: .obsidianDefault) == "![[Pasted image 20261210090507.png]]")
    }

    @Test func sameNameElsewhereWritesThePath() {
        let idx = index(["A/Note.md", "pic.png", "B/pic.png"])
        // From A, the name alone finds the shortest path (root pic.png); B's needs its path.
        #expect(VaultAttachments.linkText(to: "B/pic.png", from: "A/Note.md", index: idx, settings: .obsidianDefault)
                == "![[B/pic.png]]")
        #expect(VaultAttachments.linkText(to: "pic.png", from: "A/Note.md", index: idx, settings: .obsidianDefault)
                == "![[pic.png]]")
    }

    /// Obsidian embeds every dropped or pasted file, a zip too.
    @Test func everyFileTypeGetsTheEmbedForm() {
        let idx = index(["Note.md", "data.zip", "doc.pdf"])
        #expect(VaultAttachments.linkText(to: "data.zip", from: "Note.md", index: idx, settings: .obsidianDefault) == "![[data.zip]]")
        #expect(VaultAttachments.linkText(to: "doc.pdf", from: "Note.md", index: idx, settings: .obsidianDefault) == "![[doc.pdf]]")
        #expect(VaultAttachments.linkText(to: "data.zip", from: "Note.md", index: idx, settings: .obsidianDefault, embed: false) == "[[data.zip]]")
    }

    /// Obsidian's Markdown links: only spaces encoded; shortest and absolute both write the vault path when the name
    /// alone is not enough, without a leading slash.
    @Test func markdownLinksEncodeSpaces() {
        let idx = index(["Sub/Note.md", "Sub/assets/My pic (1).png"])
        let md = VaultAttachmentSettings(useMarkdownLinks: true)
        #expect(VaultAttachments.linkText(to: "Sub/assets/My pic (1).png", from: "Sub/Note.md", index: idx, settings: md)
                == "![](My%20pic%20(1).png)")
        var rel = md
        rel.linkFormat = .relative
        #expect(VaultAttachments.linkText(to: "Sub/assets/My pic (1).png", from: "Sub/Note.md", index: idx, settings: rel)
                == "![](assets/My%20pic%20(1).png)")
        var abs = md
        abs.linkFormat = .absolute
        #expect(VaultAttachments.linkText(to: "Sub/assets/My pic (1).png", from: "Sub/Note.md", index: idx, settings: abs)
                == "![](Sub/assets/My%20pic%20(1).png)")
    }

    @Test func relativePaths() {
        #expect(VaultAttachments.relativePath(from: "A/B", to: "C/d.png") == "../../C/d.png")
        #expect(VaultAttachments.relativePath(from: "A", to: "A/x/d.png") == "x/d.png")
        #expect(VaultAttachments.relativePath(from: "", to: "d.png") == "d.png")
        #expect(VaultAttachments.relativePath(from: "A", to: "d.png") == "../d.png")
        #expect(VaultAttachments.relativePath(from: "Sub/Deeper", to: "pic.png") == "../../pic.png")
    }

    @Test func shortestMarkdownLinkFromADeepNoteIsTheName() {
        let idx = index(["Sub/Deeper/n.md", "Pasted image 1.png"])
        #expect(VaultAttachments.linkText(to: "Pasted image 1.png", from: "Sub/Deeper/n.md", index: idx,
                                          settings: VaultAttachmentSettings(useMarkdownLinks: true)) == "![](Pasted%20image%201.png)")
    }

    /// What the note's text gets must parse back as the image the editor draws, and resolve to the stored file.
    @Test func writtenEmbedsReadBackAsTheStoredImage() {
        let path = "Sub/assets/My pic (1).png"
        let idx = index(["Sub/Note.md", path])
        for settings in [VaultAttachmentSettings.obsidianDefault, VaultAttachmentSettings(useMarkdownLinks: true),
                         VaultAttachmentSettings(useMarkdownLinks: true, linkFormat: .relative),
                         VaultAttachmentSettings(linkFormat: .absolute)] {
            let text = VaultAttachments.linkText(to: path, from: "Sub/Note.md", index: idx, settings: settings)
            let ref = MDImageRef.parse(text)
            guard case .file(let p) = ref?.source else {
                Issue.record("\(text) is not an image")
                continue
            }
            #expect(idx.resolvePath(p, kind: ref!.embed ? .embed : .markdown, from: "Sub/Note.md") == path, "\(text)")
        }
    }
}

@Suite struct VaultAttachmentStoreTests {
    func tempVault() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "nib-attach-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @Test func storesAtTheRootAndNumbersCollisions() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data([1, 2, 3])
        let a = try VaultAttachments.store(fileName: "photo.jpg", forNote: "Sub/Note.md", settings: .obsidianDefault, root: root) {
            try data.write(to: $0)
        }
        let b = try VaultAttachments.store(fileName: "photo.jpg", forNote: "Sub/Note.md", settings: .obsidianDefault, root: root) {
            try Data([9]).write(to: $0)
        }
        #expect(a == "photo.jpg" && b == "photo 1.jpg")
        // The first file is never replaced.
        #expect(try Data(contentsOf: root.appending(path: a)) == data)
        #expect(try Data(contentsOf: root.appending(path: b)) == Data([9]))
        // Nothing else is left in the vault (no scratch files).
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(names == ["photo 1.jpg", "photo.jpg"])
    }

    @Test func createsTheSubfolderBesideTheNote() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let s = VaultAttachmentSettings(location: .subfolder("attachments"))
        let p = try VaultAttachments.store(fileName: "x.png", forNote: "A/B/n.md", settings: s, root: root) { try Data([0]).write(to: $0) }
        #expect(p == "A/B/attachments/x.png")
        #expect(FileManager.default.fileExists(atPath: root.appending(path: p).path))
    }

    @Test func aFileWhereTheFolderShouldBeIsRefused() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appending(path: "Attachments"))
        let s = VaultAttachmentSettings(location: .folder("Attachments"))
        #expect(throws: VaultAttachments.StoreError.badFolder("Attachments")) {
            try VaultAttachments.store(fileName: "x.png", forNote: "n.md", settings: s, root: root) { try Data([0]).write(to: $0) }
        }
    }

    @Test func aFailedWriteLeavesNothing() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try VaultAttachments.store(fileName: "x.png", forNote: "n.md", settings: .obsidianDefault, root: root) { u in
                try Data([1]).write(to: u)
                throw Boom()
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func iCloudPlaceholdersCountAsTaken() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appending(path: ".photo.jpg.icloud"))
        let p = VaultAttachments.newPath(fileName: "photo.jpg", forNote: "n.md", settings: .obsidianDefault, root: root)
        #expect(p == "photo 1.jpg")
    }

    /// A note moved or renamed keeps its pictures: embeds by name resolve from anywhere, and a moved note's own
    /// `./` folder embeds move with the note only when the files move too (Obsidian moves neither).
    @Test func movedNoteStillFindsRootAttachments() {
        var idx = VaultIndex(notes: [VaultNote(path: "Note.md", text: "![[Pasted image 1.png]]")],
                             attachments: ["Pasted image 1.png"])
        #expect(idx.resolvePath("Pasted image 1.png", kind: .embed, from: "Note.md") == "Pasted image 1.png")
        idx.move("Note.md", to: "Deep/Er/Renamed.md")
        #expect(idx.resolvePath("Pasted image 1.png", kind: .embed, from: "Deep/Er/Renamed.md") == "Pasted image 1.png")
    }

    @Test func aMissingAttachmentResolvesToNothing() {
        let idx = VaultIndex(notes: [VaultNote(path: "Note.md", text: "![[gone.png]]")])
        #expect(idx.resolvePath("gone.png", kind: .embed, from: "Note.md") == nil)
    }
}

@Suite struct VaultAttachmentRaceTests {
    func tempVault() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "nib-attach-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Another app (one that does not coordinate) writes the chosen name between the choice and the move: its file
    /// stays as it wrote it, and the attachment takes the next number.
    @Test func aWriterTakingTheNameMeanwhileIsNeverReplaced() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        var raced = false
        let p = try VaultAttachments.store(fileName: "photo.jpg", forNote: "n.md", settings: .obsidianDefault, root: root,
                                           write: { try Data([1]).write(to: $0) },
                                           beforeMove: { u in
                                               guard !raced else { return }
                                               raced = true
                                               try? Data([7, 7]).write(to: u)
                                           })
        #expect(p == "photo 1.jpg")
        #expect(try Data(contentsOf: root.appending(path: "photo.jpg")) == Data([7, 7]))
        #expect(try Data(contentsOf: root.appending(path: "photo 1.jpg")) == Data([1]))
    }

    @Test func namesThatDifferOnlyInCaseOrCompositionCollide() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root.appending(path: "Photo.JPG"))
        #expect(VaultAttachments.newPath(fileName: "photo.jpg", forNote: "n.md", settings: .obsidianDefault, root: root) == "photo 1.jpg")
        // "Café" typed decomposed elsewhere, stored precomposed here.
        try Data([1]).write(to: root.appending(path: "Caf\u{E9}.png"))
        #expect(VaultAttachments.newPath(fileName: "Cafe\u{301}.png", forNote: "n.md", settings: .obsidianDefault, root: root)
                == "Cafe\u{301} 1.png")
    }

    /// `app.json` values that climb out of the vault or name an absolute path keep the files inside it.
    @Test func climbingOrAbsoluteFoldersStayInsideTheVault() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        for raw in ["../x", "./../..", "/abs/x", "Attachments/"] {
            let s = VaultAttachmentSettings(location: VaultAttachmentSettings.location(raw))
            let p = try VaultAttachments.store(fileName: "a.png", forNote: "Sub/n.md", settings: s, root: root) { try Data([0]).write(to: $0) }
            let url = root.appending(path: p).standardizedFileURL
            #expect(url.path.hasPrefix(root.standardizedFileURL.path + "/"), "\(raw) -> \(p)")
            #expect(!p.contains(".."), "\(raw) -> \(p)")
        }
    }

    @Test func aParentFolderThatIsAFileIsRefused() throws {
        let root = try tempVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appending(path: "Files"))
        let s = VaultAttachmentSettings(location: .folder("Files/Pics"))
        #expect(throws: (any Error).self) {
            try VaultAttachments.store(fileName: "x.png", forNote: "n.md", settings: s, root: root) { try Data([0]).write(to: $0) }
        }
        #expect(try Data(contentsOf: root.appending(path: "Files")) == Data())
    }

    /// `./` and `./assets`: Obsidian moves neither the note's attachments nor its links when the note moves; an
    /// embed by name still finds its file from the new place (the name is unique).
    @Test func movedNoteWithBesideNoteAttachments() {
        for folder in ["Sub", "Sub/assets"] {
            var idx = VaultIndex(notes: [VaultNote(path: "Sub/Note.md", text: "")], attachments: ["\(folder)/pic.png"])
            let s = VaultAttachmentSettings(location: folder == "Sub" ? .besideNote : .subfolder("assets"))
            let text = VaultAttachments.linkText(to: "\(folder)/pic.png", from: "Sub/Note.md", index: idx, settings: s)
            #expect(text == "![[pic.png]]")
            idx.move("Sub/Note.md", to: "Other/Renamed.md")
            #expect(idx.resolvePath("pic.png", kind: .embed, from: "Other/Renamed.md") == "\(folder)/pic.png")
        }
    }
}

@Suite struct AttachmentTypeTests {
    @Test func finderCopyIsAFileNotItsNameAsText() {
        #expect(AttachmentTypes.isAttachment(types: [.fileURL, .utf8PlainText, .tiff], suggestedName: nil))
    }

    @Test func copiedTextStaysText() {
        #expect(!AttachmentTypes.isAttachment(types: [.html, .rtf, .utf8PlainText, .png], suggestedName: nil))
        #expect(!AttachmentTypes.isAttachment(types: [.utf8PlainText], suggestedName: nil))
        #expect(!AttachmentTypes.isAttachment(types: [.url, .utf8PlainText], suggestedName: nil))
    }

    @Test func screenshotDataIsAPicture() {
        #expect(AttachmentTypes.isAttachment(types: [.png, .tiff], suggestedName: nil))
    }

    /// A dropped text-like file (SVG, Markdown, CSV) is a file to copy, not text to type in.
    @Test func namedTextLikeFilesAreFiles() {
        let svg = UTType(filenameExtension: "svg")!
        #expect(AttachmentTypes.isAttachment(types: [svg, .utf8PlainText], suggestedName: "logo.svg"))
        let md = UTType(filenameExtension: "md") ?? .plainText
        #expect(AttachmentTypes.isAttachment(types: [md], suggestedName: "Other note.md"))
        #expect(AttachmentTypes.isAttachment(types: [.commaSeparatedText], suggestedName: "data.csv"))
    }

    @Test func namedFileReadsTheTypeItsNameSays() {
        #expect(AttachmentTypes.fileType(types: [.png, .heic], name: "IMG_1.HEIC") == .heic)
        #expect(AttachmentTypes.fileType(types: [.jpeg, .png], name: "photo.jpg") == .jpeg)
        #expect(AttachmentTypes.fileType(types: [.pdf], name: "Report final.pdf") == .pdf)
        #expect(AttachmentTypes.fileType(types: [.heic, .jpeg], name: "IMG_2") == .heic)
    }

    @Test func pictureDataKeepsTheFirstKeptType() {
        #expect(AttachmentTypes.pictureType(types: [.jpeg, .png]) == .jpeg)
        #expect(AttachmentTypes.pictureType(types: [.tiff, .png]) == .png)
        #expect(AttachmentTypes.pictureType(types: [.tiff]) == .tiff)
        #expect(AttachmentTypes.keptImageExtension(.tiff) == nil)
        #expect(AttachmentTypes.keptImageExtension(.heic) == nil)
    }
}

@Suite struct VaultAttachedFilesTests {
    @Test func embedsAndLinksToFilesInOrderOnce() {
        let text = "![[b.png]] and ![](sub/a%20b.jpg) and [[data.zip]] and [[Other]] and ![[b.png]] and ![[gone.png]]"
        let note = VaultNote(path: "n.md", text: text)
        let idx = VaultIndex(notes: [note, VaultNote(path: "Other.md", text: "")],
                             attachments: ["b.png", "sub/a b.jpg", "data.zip"])
        #expect(VaultAttachments.attachedFiles(of: note, index: idx) == ["b.png", "sub/a b.jpg", "data.zip"])
    }
}
