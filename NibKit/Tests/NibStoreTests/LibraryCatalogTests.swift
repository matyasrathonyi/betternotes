import Foundation
import NibFormat
import Testing
@testable import NibStore

@Suite struct LibraryCatalogTests {
    func summary(_ title: String) -> NotebookSummary {
        NotebookSummary(id: UUID().uuidString, title: title, createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000.123),
                        modifiedAt: Date(timeIntervalSinceReferenceDate: 815_000_000.456789), cover: .color(RGBA(hex: "#F07167FF")!),
                        firstPaper: .template(.lined, spacing: 25, margin: 72), firstPageSize: .letter,
                        firstPageID: PageID(rawValue: "p1"),
                        bookmarks: [.init(id: PageID(rawValue: "p3"), number: 3, paper: .blank, size: .letter)])
    }

    @Test func roundTripsExactly() throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let date = Date(timeIntervalSinceReferenceDate: 815_000_000.456789)
        let catalog = LibraryCatalog(documents: lib.root.documents, items: [
            .init(relativePath: "School", isFolder: true, displayName: "School", modified: date, checkedDate: nil,
                  remote: false, notebook: nil, folderRGBA: RGBA(hex: "#F7964AFF")),
            .init(relativePath: "School/Biology.nibnote", isFolder: false, displayName: "Biology", modified: date,
                  checkedDate: date, remote: false, notebook: summary("Biology"), folderRGBA: nil),
        ])
        let url = lib.root.support.appending(path: LibraryCatalog.fileName)
        try catalog.save(to: url)
        let loaded = try #require(LibraryCatalog.load(from: url, documents: lib.root.documents))
        #expect(loaded == catalog)
        // Dates survive exactly, so the date check after launch finds nothing changed.
        #expect(loaded.items[1].checkedDate == date)
        let entries = loaded.entries(documents: lib.root.documents)
        #expect(entries.map(\.parentPath) == ["", "School"])
        #expect(entries[1].kind == .notebook)
        #expect(entries[1].displayName == "Biology")
    }

    @Test func otherRootDamagedOrOldCatalogsAreIgnored() throws {
        let lib = try TempLibrary()
        let other = try TempLibrary()
        defer { lib.cleanup(); other.cleanup() }
        let url = lib.root.support.appending(path: LibraryCatalog.fileName)
        try LibraryCatalog(documents: other.root.documents, items: []).save(to: url)
        #expect(LibraryCatalog.load(from: url, documents: lib.root.documents) == nil)

        try Data("{not json".utf8).write(to: url)
        #expect(LibraryCatalog.load(from: url, documents: lib.root.documents) == nil)

        var old = LibraryCatalog(documents: lib.root.documents, items: [])
        old.version = 0
        try old.save(to: url)
        #expect(LibraryCatalog.load(from: url, documents: lib.root.documents) == nil)

        try FileManager.default.removeItem(at: url)
        #expect(LibraryCatalog.load(from: url, documents: lib.root.documents) == nil)
    }

    @Test func summaryReadsTheManifest() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let package = try await NotebookPackage.create(in: lib.root.documents, title: "Physics", root: lib.root)
        let url = await package.url
        let id = await package.manifest.id
        let first = await package.manifest.pages[0].id
        try await package.setBookmark(true, for: first)
        try await package.close()
        let s = try #require(NotebookSummary.read(package: url))
        #expect(s.id == id)
        #expect(s.title == "Physics")
        #expect(s.firstPageID == first)
        #expect(s.bookmarks.map(\.number) == [1])
        #expect(NotebookSummary.sameDate(s.modifiedAt, NotebookSummary.newestDate(in: url)))
    }

    /// On the host: 500 notebooks. Reading every manifest (what each launch did before)
    /// against decoding the saved catalog plus the date check (what a launch does now).
    @Test func catalogBeatsReadingEveryManifest() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let count = 500
        var urls: [URL] = []
        for i in 0..<count {
            let package = try await NotebookPackage.create(in: lib.root.documents, title: "Notebook \(i)", root: lib.root,
                                                           attachPresenter: false)
            urls.append(await package.url)
            try await package.close()
        }
        let io = PackageIO(label: "bench")
        let clock = ContinuousClock()

        // Before: one coordinated manifest read per notebook.
        var summaries: [NotebookSummary] = []
        let coordinated = try await clock.measure {
            summaries = []
            for url in urls {
                if let s = try await io.read(url, { u in NotebookSummary.read(package: u) }) { summaries.append(s) }
            }
        }
        #expect(summaries.count == count)

        // After, step 1: the saved catalog, decoded (what the grid shows on the first frame).
        let catalogURL = lib.root.support.appending(path: LibraryCatalog.fileName)
        try LibraryCatalog(documents: lib.root.documents, items: zip(urls, summaries).map { url, s in
            .init(relativePath: url.lastPathComponent, isFolder: false, displayName: s.title, modified: nil,
                  checkedDate: s.modifiedAt, remote: false, notebook: s, folderRGBA: nil)
        }).save(to: catalogURL)
        var loaded: LibraryCatalog?
        let decode = clock.measure { loaded = LibraryCatalog.load(from: catalogURL, documents: lib.root.documents) }
        #expect(loaded?.items.count == count)

        // After, step 2 (background): the date check, nothing changed so no manifest is read.
        var unchanged = 0
        let check = clock.measure {
            for (url, item) in zip(urls, loaded?.items ?? []) {
                if NotebookSummary.sameDate(NotebookSummary.newestDate(in: url), item.checkedDate) { unchanged += 1 }
            }
        }
        #expect(unchanged == count)

        // Batched: the changed manifests inside one coordinated read of the library folder.
        let batched = try await clock.measure {
            let targets = urls
            let n = try await io.read(lib.root.documents) { _ in targets.compactMap { NotebookSummary.read(package: $0) }.count }
            #expect(n == count)
        }
        print("[NibPerf] host 500 notebooks: per-notebook coordinated reads \(coordinated), batched one coordination \(batched), catalog decode \(decode), date check \(check)")
        #expect(decode < coordinated)
    }
}
