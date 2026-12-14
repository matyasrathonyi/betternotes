import Testing
import UniformTypeIdentifiers
@testable import NibStore

@Suite struct FinderDropTests {
    @Test func whatEachDroppedFileBecomes() {
        func kind(_ name: String, dir: Bool = false, package: Bool = false) -> FinderDrop.Kind {
            FinderDrop.kind(fileName: name, isDirectory: dir, isPackage: package)
        }
        #expect(kind("Lecture.pdf") == .importable)
        #expect(kind("photo.JPG") == .importable)
        #expect(kind("scan.heic") == .importable)
        #expect(kind("Essay.docx") == .importable)
        #expect(kind("Old.goodnotes") == .importable)
        #expect(kind("Backup.zip") == .unsupported)
        #expect(kind("Math.nibnote", dir: true, package: true) == .importable)
        #expect(kind("Notes.md") == .markdownNote)
        #expect(kind("todo.TXT") == .markdownNote)
        #expect(kind("readme.markdown") == .markdownNote)
        #expect(kind("Course", dir: true) == .folder)
        #expect(kind("v1.2", dir: true) == .folder)
        #expect(kind("Report.pages", dir: true, package: true) == .unsupported)
        #expect(kind("Budget.xlsx") == .unsupported)
        #expect(kind("Slides.pptx") == .unsupported)
        #expect(kind("Book.epub") == .unsupported)
        #expect(kind("main.swift") == .unsupported)
        #expect(kind("noextension") == .unsupported)
    }

    @Test func aDragIsJudgedByTheTypesFinderLists() {
        let url = UTType.fileURL.identifier
        #expect(FinderDrop.accepts(typeIdentifiers: [url, UTType.pdf.identifier]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, UTType.png.identifier]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, UTType.folder.identifier]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "org.openxmlformats.wordprocessingml.document"]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "net.daringfireball.markdown"]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, UTType.plainText.identifier]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "com.matyasrathonyi.nib.notebook"]) == true)
        // Known types that do not import: the no-drop cursor.
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "org.openxmlformats.spreadsheetml.sheet"]) == false)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, UTType.swiftSource.identifier]) == false)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, UTType.mpeg4Movie.identifier]) == false)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, UTType.applicationBundle.identifier]) == false)
        // ZIPs (a backup imports from Settings) and ZIP-based formats are refused.
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "public.zip-archive"]) == false)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "org.idpf.epub-container"]) == false)
        // A Markdown file another app typed as its own: its name decides.
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "com.example.markdown"], fileName: "Notes.md") == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "org.openxmlformats.spreadsheetml.sheet"],
                                   fileName: "Budget.xlsx") == false)
        // Nothing but a file URL: the drop decides.
        #expect(FinderDrop.accepts(typeIdentifiers: [url]) == nil)
        #expect(FinderDrop.accepts(typeIdentifiers: [url, "dyn.ah62d4rv4ge80"]) == nil)
    }

    /// A real drag from Finder on the Mac lists the file's own type and Finder's node type, no file URL and no name
    /// (seen with real drags on macOS 27). The node type is unknown to UTType, so it says nothing.
    @Test func aRealFinderDragIsJudgedByTheFilesOwnType() {
        let node = "com.apple.finder.node"
        #expect(FinderDrop.accepts(typeIdentifiers: ["net.daringfireball.markdown", node]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [UTType.folder.identifier, node]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: [UTType.pdf.identifier, node]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: ["org.openxmlformats.wordprocessingml.document", node]) == true)
        #expect(FinderDrop.accepts(typeIdentifiers: ["public.zip-archive", node]) == false)
        #expect(FinderDrop.accepts(typeIdentifiers: [node]) == nil)
        #expect(FinderDrop.accepts(typeIdentifiers: ["dyn.ah62d4rv4ge80", node]) == nil)
        #expect(!FinderDrop.accepts(items: [["public.zip-archive", node]]))
    }

    @Test func aDragIsTakenUnlessNothingInItImports() {
        let url = UTType.fileURL.identifier
        let pdf = [url, UTType.pdf.identifier]
        let sheet = [url, "org.openxmlformats.spreadsheetml.sheet"]
        #expect(FinderDrop.accepts(items: [pdf, sheet]))
        #expect(!FinderDrop.accepts(items: [sheet, sheet]))
        #expect(FinderDrop.accepts(items: [[url]]))
        #expect(!FinderDrop.accepts(items: []))
    }
}
