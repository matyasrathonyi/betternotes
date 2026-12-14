import Foundation
import CoreGraphics
import NibFormat
import Testing
@testable import NibStore

/// A PDF that needs `password` to open (CoreGraphics encryption).
func makeLockedPDF(pages: Int, password: String) -> Data {
    let data = NSMutableData()
    let info: [CFString: Any] = [kCGPDFContextUserPassword: password, kCGPDFContextOwnerPassword: password + "-owner"]
    var box = CGRect(x: 0, y: 0, width: 300, height: 400)
    guard let consumer = CGDataConsumer(data: data as CFMutableData),
          let ctx = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return Data() }
    for _ in 0..<pages {
        ctx.beginPage(mediaBox: &box)
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 20, y: 20, width: 50, height: 50))
        ctx.endPage()
    }
    ctx.closePDF()
    return data as Data
}

@Suite struct PDFPagesStoreTests {
    @Test func insertPDFBeforeTheFirstPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Before", root: lib.root)
        let first = await pkg.manifest.pages[0].id
        let pdf = makePDF([(CGSize(width: 200, height: 300), nil), (CGSize(width: 300, height: 200), nil)])
        let ids = try await pkg.insertPDF(pdf, at: 0)
        let pages = await pkg.manifest.pages
        #expect(pages.map(\.id) == ids + [first])
        #expect(pages[0].paper.pageIndex == 0 && pages[1].paper.pageIndex == 1)
        // In the middle and at the end.
        let mid = try await pkg.insertPDF(pdf, at: 1)
        #expect(await pkg.manifest.pages.map(\.id) == [ids[0]] + mid + [ids[1], first])
        let end = try await pkg.insertPDF(pdf, at: nil)
        #expect(Array(await pkg.manifest.pages.map(\.id).suffix(2)) == end)
        _ = try await pkg.close()
    }

    @Test func lockedPDFNeedsAPasswordAndTheCopyHasNone() throws {
        let locked = makeLockedPDF(pages: 3, password: "student")
        #expect(PDFInspector.needsPassword(locked))
        #expect(throws: StoreError.pdfLocked("PDF")) { _ = try PDFInspector.pages(of: locked) }
        #expect(throws: StoreError.pdfLocked("PDF")) { _ = try PDFInspector.unlockedCopy(of: locked, password: "wrong") }
        let open = try PDFInspector.unlockedCopy(of: locked, password: "student")
        #expect(!PDFInspector.needsPassword(open))
        let pages = try PDFInspector.pages(of: open)
        #expect(pages.count == 3)
        #expect(pages[0].size == Size(w: 300, h: 400))
    }

    @Test func rotationIsWrittenOnlyWhenTurnedAndSurvivesASave() async throws {
        #expect(PageRotation.normalized(-1) == 3)
        #expect(PageRotation.normalized(5) == 1)
        #expect(PageRotation.rotatedSize(Size(w: 1, h: 2), turns: 3) == Size(w: 2, h: 1))
        let plain = try NibJSON.encode(Page(id: PageID("P")))
        #expect(!String(decoding: plain, as: UTF8.self).contains("rotation"))

        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Turn", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.pages[0].id
        let size = await pkg.manifest.pages[0].size
        try await pkg.setGeometry(of: id, size: PageRotation.rotatedSize(size, turns: 1), rotation: 1)
        try await pkg.flush()
        _ = try await pkg.close()
        let m = try lib.manifestOnDisk(url)
        #expect(m.pages[0].rotation == 1)
        #expect(m.pages[0].size == Size(w: size.h, h: size.w))
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages[0].rotation == 1)
        _ = try await reopened.close()
    }

    /// Host numbers: import and open a 500-page PDF notebook. Printed, and held to a
    /// loose bound so a regression to quadratic work shows up.
    @Test func fiveHundredPagePDFOpensQuickly() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pdf = makePDF(Array(repeating: (CGSize(width: 595, height: 842), nil), count: 500))
        let clock = ContinuousClock()
        var pkg: NotebookPackage!
        let importTime = try await clock.measure {
            pkg = try await NotebookPackage.create(fromPDF: pdf, in: lib.root.documents, title: "Textbook", root: lib.root)
        }
        let url = await pkg.url
        _ = try await pkg.close()
        let small = try await NotebookPackage.create(in: lib.root.documents, title: "Warm", root: lib.root)
        let smallURL = await small.url
        _ = try await small.close()
        let warm = try await clock.measure { let p = try await NotebookPackage.open(smallURL, root: lib.root); _ = try await p.close() }
        var opened: NotebookPackage!
        let openTime = try await clock.measure {
            opened = try await NotebookPackage.open(url, root: lib.root)
        }
        #expect(await opened.manifest.pages.count == 500)
        _ = try await opened.close()
        let t2 = try await clock.measure { let p = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false); _ = try await p.close() }
        let t3 = try await clock.measure { let p = try await NotebookPackage.open(url, root: lib.root); _ = try await p.close() }
        print("PERF host: import 500-page PDF \(importTime), open \(openTime), no presenter+close \(t2), second open+close \(t3), first open of a 1-page notebook \(warm)")
        // Wall time, and the whole NibKit suite runs in parallel: on one Mac the import took 0.21 s alone and 1.3 to
        // 4.6 s beside the other tests, so the bound is loose and catches only gross regressions.
        #expect(importTime < .seconds(10))
        #expect(openTime < .seconds(1))
    }
}

@Suite struct SnapshotListingNumbers {
    /// Host numbers: listing 600 snapshots (100 notebooks x 6) of a 30-page package,
    /// walking every file (before: no stored sizes) and reading stored sizes (after).
    @Test func listing600Snapshots() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Snap")
        for i in 0..<30 { let id = try await pkg.addPage(); _ = try await pkg.stage(page: id, data: ink("p\(i)"), contentVersion: 1, editGeneration: UInt64(i + 1)) }
        _ = try await pkg.flush()
        let url = await pkg.url
        _ = try await pkg.close()
        let store = SnapshotStore(root: lib.root)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for n in 0..<100 {
            for k in 0..<6 {
                _ = try await store.take(url, notebookID: "N\(n)", reason: .manual, now: start.addingTimeInterval(Double(k * 3600)))
            }
        }
        let clock = ContinuousClock()
        let after = await clock.measure { _ = await store.listAll() }
        // Before: drop the stored sizes, so listing measures every snapshot again.
        for s in await store.listAll() { try? FileManager.default.removeItem(at: s.folder.appending(path: SnapshotStore.sizeFileName)) }
        let before = await clock.measure { _ = await store.listAll() }
        print("PERF host snapshots: list 600 before \(before), after \(after)")
        #expect(await store.listAll().count == 600)
    }
}
