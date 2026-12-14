import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Titles from other apps (a shared page's title, a typed title in the share sheet)
/// can be long in scripts that take several units a character on disk. APFS takes 255 UTF-16 units of the
/// decomposed name.
@Suite struct LongTitleNameTests {
    @Test func sanitizedNamesFitTheFileSystem() {
        for title in [String(repeating: "\u{D55C}", count: 150), String(repeating: "\u{1F600}", count: 150),
                      String(repeating: "a", count: 300)] {
            let name = NameRules.notebookPackageName(title: title, notebookID: "ABCD1234", existing: ["\(NameRules.sanitize(title)) (abcd).nibnote"], gather: .timedOut)
            #expect(NameRules.diskLength(name) <= 255, "\(NameRules.diskLength(name))")
        }
        // Chinese and Japanese keep their 200 characters.
        #expect(NameRules.sanitize(String(repeating: "\u{65E5}", count: 250)).count == 200)
        // Short titles are kept as they are.
        #expect(NameRules.sanitize("Meeting notes") == "Meeting notes")
        #expect(NameRules.sanitize(String(repeating: "\u{E1}", count: 100)) == String(repeating: "\u{E1}", count: 100))
    }

    @Test func aTextDocumentWithALongWideTitleIsCreated() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nib-longtitle-\(UUID().uuidString)",
                                                                      directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Hangul syllables are stored decomposed (three letters each): 150 of them are 450 on disk.
        let title = String(repeating: "\u{D55C}\u{AD6D}", count: 75)
        let pkg = try await TextDocumentPackage.create(in: folder, title: title)
        #expect(await pkg.manifest.title == title)
        #expect(FileManager.default.fileExists(atPath: await pkg.url.path))
    }
}
