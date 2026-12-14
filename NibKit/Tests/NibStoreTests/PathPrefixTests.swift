import Foundation
import Testing
@testable import NibStore

@Suite struct PathPrefixTests {
    let docs = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/iCloud~x/Documents", isDirectory: true)

    @Test func matchesAcrossThePrivateLinkWithoutResolving() {
        let p = PathPrefix(docs)
        let item = URL(fileURLWithPath: "/var/mobile/Library/Mobile Documents/iCloud~x/Documents/F/A.nibnote", isDirectory: true)
        #expect(p.relativePath(of: item) == "F/A.nibnote")
        #expect(p.relativePath(of: docs.appending(path: "B.nibnote")) == "B.nibnote")
        #expect(p.relativePath(of: docs.appending(path: "F/./../B.nibnote")) == "B.nibnote")
        #expect(p.relativePath(of: docs) == nil)
        #expect(p.relativePath(of: URL(fileURLWithPath: "/var/mobile/Library/Mobile Documents/iCloud~x/Data/C.nibnote")) == nil)
    }

    @Test func agreesWithTheResolvingFormInATempFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pathprefix-\(UUID().uuidString)")
        let d = root.appending(path: "Documents/F")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appending(path: "Documents")
        let item = d.appending(path: "A.nibnote")
        #expect(PathPrefix(base).relativePath(of: item) == relativePath(of: item, in: base))
        #expect(PathPrefix(base).relativePath(of: item) == "F/A.nibnote")
    }

    @Test func listingFallsBackWhenNothingMatchesByPath() throws {
        // A base reached through a link other than /private: nothing matches by path, so each item is resolved.
        let real = FileManager.default.temporaryDirectory.appending(path: "pathprefix-real-\(UUID().uuidString)")
        let link = FileManager.default.temporaryDirectory.appending(path: "pathprefix-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: real.appending(path: "Documents/A.nibnote"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: link) }
        let items = [MetadataSnapshot(url: link.appending(path: "Documents/A.nibnote"), downloadingStatus: nil)]
        let entries = LibraryListing.entries(from: items, documents: real.appending(path: "Documents"))
        #expect(entries.map(\.relativePath) == ["A.nibnote"])
    }
}
