import Foundation
@testable import NibFormat
import Testing

/// `ContainedPath`: paths read from files stay inside their folder, symlinks and `..` included, while legal names
/// (spaces, Unicode, leading dots, deep folders) keep working.
@Suite struct ContainedPathTests {
    /// A fresh folder `Library/A.nib` beside `Library/B.nib`, under the temporary folder.
    private func makeLibrary() throws -> (library: URL, a: URL, b: URL) {
        let library = FileManager.default.temporaryDirectory.appending(path: "nib-contained-\(UUID().uuidString)",
                                                                       directoryHint: .isDirectory)
        let a = library.appending(path: "A.nib", directoryHint: .isDirectory)
        let b = library.appending(path: "B.nib", directoryHint: .isDirectory)
        for folder in [a.appending(path: "ink"), b.appending(path: "ink")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("b".utf8).write(to: b.appending(path: "ink/page.nibink"))
        return (library, a, b)
    }

    @Test func shapes() {
        for good in ["ink/A.nibink", "objects/x.json", "a", ".hidden", "ink/.x.nibink", "a..b", "Über Straße/ü.png",
                     "deep/er/and/deeper/still/file", "with space/file name.png", "ink//double.nibink", "./ink/x"] {
            #expect(ContainedPath.isRelative(good), "\(good)")
        }
        for bad in ["", "/etc/passwd", "../B.nib", "ink/../../B.nib", "..", "ink/..", "a\0b"] {
            #expect(!ContainedPath.isRelative(bad), "\(bad)")
        }
        #expect(ContainedPath.isName("F00D-1"))
        #expect(ContainedPath.isName(".hidden"))
        #expect(!ContainedPath.isName("a/b"))
        #expect(!ContainedPath.isName("."))
        #expect(!ContainedPath.isName(".."))
    }

    @Test func pathsInsideResolve() throws {
        let (library, a, _) = try makeLibrary(); defer { try? FileManager.default.removeItem(at: library) }
        for path in ["ink/new.nibink", "ink/.hidden.nibink", "thumbs/not/yet/made.png", "assets/Ünïcödé name.png",
                     "ink"] {
            #expect(ContainedPath.url(path, in: a) != nil, "\(path)")
        }
        // The folder itself is not inside itself.
        #expect(!ContainedPath.isInside(a, a))
        #expect(ContainedPath.url(".", in: a) == nil)
    }

    @Test func dotDotAndAbsolutePathsAreRefused() throws {
        let (library, a, _) = try makeLibrary(); defer { try? FileManager.default.removeItem(at: library) }
        for path in ["../B.nib", "ink/../../B.nib", "../B.nib/ink/page.nibink", "/etc/hosts", "..", "../A.nib/ink"] {
            #expect(ContainedPath.url(path, in: a) == nil, "\(path)")
        }
        // A URL built elsewhere with `..` in it is judged by where it leads.
        #expect(!ContainedPath.isInside(a.appending(path: "ink/../../B.nib"), a))
        #expect(ContainedPath.isInside(a.appending(path: "ink/../thumbs/x.png"), a))
    }

    @Test func symlinksOutAreRefused() throws {
        let (library, a, b) = try makeLibrary(); defer { try? FileManager.default.removeItem(at: library) }
        let fm = FileManager.default
        // A folder link: `A.nib/objects -> ../B.nib/ink`.
        try fm.createSymbolicLink(atPath: a.appending(path: "objects").path, withDestinationPath: "../B.nib/ink")
        #expect(ContainedPath.url("objects/page.nibink", in: a) == nil)
        #expect(ContainedPath.url("objects/not-yet.json", in: a) == nil)
        #expect(ContainedPath.url("objects", in: a) == nil)
        // A file link to an absolute path.
        try fm.createSymbolicLink(atPath: a.appending(path: "ink/linked.nibink").path,
                                  withDestinationPath: b.appending(path: "ink/page.nibink").path)
        #expect(ContainedPath.url("ink/linked.nibink", in: a) == nil)
        // A link that leads nowhere.
        try fm.createSymbolicLink(atPath: a.appending(path: "ink/dangling.nibink").path, withDestinationPath: "/no/such")
        #expect(ContainedPath.url("ink/dangling.nibink", in: a) == nil)
        // A link that stays inside is fine.
        try fm.createDirectory(at: a.appending(path: "real"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: a.appending(path: "alias").path, withDestinationPath: "real")
        #expect(ContainedPath.url("alias/x.png", in: a) != nil)
    }

    /// The folder may itself be reached through a symlink (`/var` is `/private/var` on Apple systems), with either
    /// spelling on either side.
    @Test func theFolderThroughASymlink() throws {
        let (library, a, _) = try makeLibrary(); defer { try? FileManager.default.removeItem(at: library) }
        let link = library.appending(path: "Link.nib")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: a.path)
        #expect(ContainedPath.url("ink/x.nibink", in: link) != nil)
        #expect(ContainedPath.isInside(a.appending(path: "ink/x"), link))
        #expect(ContainedPath.isInside(link.appending(path: "ink/x"), a))
        let real = URL(filePath: a.resolvingSymlinksInPath().path)
        let privatePath = URL(filePath: a.path.hasPrefix("/private") ? a.path : "/private" + a.path)
        #expect(ContainedPath.isInside(privatePath.appending(path: "ink/x"), real))
    }

    /// A folder whose name starts the same way is not inside (`A.nib` against `A.nibx`).
    @Test func lookalikeSiblingIsOutside() throws {
        let (library, a, _) = try makeLibrary(); defer { try? FileManager.default.removeItem(at: library) }
        let sibling = library.appending(path: "A.nibx/ink/x")
        #expect(!ContainedPath.isInside(sibling, a))
    }
}
