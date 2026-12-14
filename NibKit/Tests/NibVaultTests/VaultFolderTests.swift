import Foundation
import Testing
@testable import NibVault

struct VaultFolderTests {
    @Test func tabPathsRoundTripAndNeverMatchLibraryPaths() {
        let p = VaultFolder.tabPath(id: "A1", path: "Ünnepek/With Space/Note.md")
        #expect(p == "vault://A1/Ünnepek/With Space/Note.md")
        #expect(VaultFolder.parse(tabPath: p)?.id == "A1")
        #expect(VaultFolder.parse(tabPath: p)?.path == "Ünnepek/With Space/Note.md")
        for library in ["Note.md", "School/Bio.nibnote", "vault/Note.md", "vault:/x.md"] {
            #expect(VaultFolder.parse(tabPath: library) == nil)
        }
        #expect(VaultFolder.parse(tabPath: "vault://A1/") == nil)
        #expect(VaultFolder.parse(tabPath: "vault:///x.md") == nil)
    }

    @Test func trashOptionFromTheVaultsSettings() {
        #expect(VaultFolder.trash(appJSON: nil) == .system)
        #expect(VaultFolder.trash(appJSON: Data("{}".utf8)) == .system)
        #expect(VaultFolder.trash(appJSON: Data("not json".utf8)) == .system)
        #expect(VaultFolder.trash(appJSON: Data(#"{"trashOption":"local","x":1}"#.utf8)) == .local)
        #expect(VaultFolder.trash(appJSON: Data(#"{"trashOption":"none"}"#.utf8)) == .none)
        #expect(VaultFolder.trash(appJSON: Data(#"{"trashOption":"system"}"#.utf8)) == .system)
        #expect(VaultFolder.trash(appJSON: Data(#"{"trashOption":"other"}"#.utf8)) == .system)
    }

    @Test func trashPathsNeverOverwrite() {
        var taken: Set<String> = []
        #expect(VaultFolder.trashPath(for: "A/Note.md") { taken.contains($0) } == ".trash/Note.md")
        taken = [".trash/Note.md", ".trash/Note 2.md"]
        #expect(VaultFolder.trashPath(for: "B/Note.md") { taken.contains($0) } == ".trash/Note 3.md")
        taken = [".trash/Folder"]
        #expect(VaultFolder.trashPath(for: "Folder", isFolder: true) { taken.contains($0) } == ".trash/Folder 2")
        // A folder's dot is part of its name, not an extension.
        taken = [".trash/Notes.2024"]
        #expect(VaultFolder.trashPath(for: "A/Notes.2024", isFolder: true) { taken.contains($0) } == ".trash/Notes.2024 2")
    }

    @Test func treeSkipsDotFoldersAndKeepsEmptyFolders() throws {
        let root = try VaultFixtures.write([
            (path: "Zeta.md", text: "z"), (path: "alpha.md", text: "a"), (path: "Note 10.md", text: ""),
            (path: "Note 9.md", text: ""), (path: "Projects/Plan.md", text: "p"),
            (path: ".obsidian/app.json", text: "{}"), (path: ".trash/Old.md", text: "o"),
        ], attachments: ["Projects/pic.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "Empty"), withIntermediateDirectories: true)
        let tree = VaultFolder.tree(root: root)
        #expect(tree.map(\.title) == ["Empty", "Projects", "alpha", "Note 9", "Note 10", "Zeta"])
        #expect(tree[0].children == [])
        #expect(tree[1].children?.map(\.title) == ["pic.png", "Plan"])
        #expect(tree[1].children?.first?.isNote == false)
        #expect(!tree.contains { $0.path.hasPrefix(".") })
    }
}
