#if DEBUG
import UIKit
import NibFormat
import NibStore
import NibInk
import NibInkFile
import NibRender

/// DEBUG only: `-NibSeedLibrary perf-pages` (with `-NibStorageRoot`) writes the speed fixtures:
/// "Perf 300 Inked" (300 pages of 455 x 588 pt, each with about 12 lines of handwriting-like
/// strokes) and "Perf 500 PDF" (a 500-page A4 PDF import). Numbers go to `PerfLog`.
@MainActor
enum PerfFixtures {
    static func write(_ root: StorageRoot) async {
        let fm = FileManager.default
        for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
        try? root.prepareLocalFolders()
        let clock = ContinuousClock()
        do {
            let inked = try await clock.measure { try await inkedNotebook(root, pages: 300) }
            let pdf = try await clock.measure {
                let package = try await NotebookPackage.create(fromPDF: Self.pdf(pages: 500), in: root.documents,
                                                               title: "Perf 500 PDF", root: root)
                _ = try await package.close()
            }
            PagePerfLog.event("fixtures", "300 inked pages \(inked), 500-page PDF import \(pdf)")
        } catch {
            NSLog("[NibPerf] fixtures failed: \(error)")
        }
    }

    private static func inkedNotebook(_ root: StorageRoot, pages: Int) async throws {
        let size = Size(w: 455, h: 588)
        let paper = PaperCatalog.paper(PaperCatalog.grid, color: PaperCatalog.yellow)
        let package = try await NotebookPackage.create(in: root.documents, title: "Perf 300 Inked", root: root,
                                                       defaults: NotebookDefaults(pageSize: size, paper: paper))
        var ids = await package.manifest.pages.map(\.id)
        while ids.count < pages { ids.append(try await package.addPage()) }
        for (i, id) in ids.enumerated() {
            let d = DebugSeed.Ink.drawing(DebugSeed.Ink.words(origin: CGPoint(x: 30, y: 60), width: 395, lines: 12,
                                                    lineHeight: 40, color: i % 3 == 0 ? .systemBlue : .black,
                                                    seed: UInt64(i + 1)))
            try await package.stage(page: id, data: PageInk.encode(d).data,
                                    contentVersion: PageInk.contentVersion, editGeneration: UInt64(i + 1))
            if i % 50 == 49 { _ = try await package.flush() }
        }
        _ = try await package.close()
    }

    /// A text-heavy-ish vector PDF: every page has a heading bar and 30 lines of small boxes.
    static func pdf(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for p in 0..<pages {
            ctx.beginPage(mediaBox: &box)
            ctx.setFillColor(UIColor(white: 0.2, alpha: 1).cgColor)
            ctx.fill(CGRect(x: 50, y: 770, width: 300 + CGFloat(p % 7) * 20, height: 24))
            ctx.setFillColor(UIColor(white: 0.45, alpha: 1).cgColor)
            for line in 0..<30 {
                var x: CGFloat = 50
                while x < 540 {
                    let w = CGFloat(8 + (line * 7 + Int(x)) % 40)
                    ctx.fill(CGRect(x: x, y: 730 - CGFloat(line) * 22, width: w, height: 9))
                    x += w + 6
                }
            }
            ctx.endPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
#endif
