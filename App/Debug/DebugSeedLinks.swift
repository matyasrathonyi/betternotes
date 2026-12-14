#if DEBUG
import UIKit
import NibFormat
import NibStore
import NibInk
import NibEditing
import NibStroke
import NibInkFile

/// DEBUG only: `-NibSeedLibrary phase4a` writes one notebook, "Linked Notes", that uses the three import
/// phase 4a features: a PDF cover (page 1), page labels (i, ii, A-1) and link areas (a web link and a link to
/// the last page) on the first paper page. For the UI tests and screenshots of phase 4a.
extension DebugSeed {
    static func seedLinkedNotes(_ root: StorageRoot) async {
        let fm = FileManager.default
        for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
        try? root.prepareLocalFolders()
        do {
            let package = try await NotebookPackage.create(
                in: root.documents, title: "Linked Notes", root: root,
                defaults: NotebookDefaults(pageSize: .letter, paper: .template(.lined, spacing: 25, margin: 72)),
                cover: nil, createdBy: LibraryStore.createdBy, attachPresenter: false)
            let asset = try await package.importAsset(coverPDF(), ext: "pdf")
            try await package.setCover(.pdf(asset: asset))
            var ids = await package.manifest.pages.filter { !$0.paper.isCover }.map(\.id)
            while ids.count < 3 { ids.append(try await package.addPage(after: ids.last)) }
            for (id, label) in zip(ids, ["i", "ii", "A-1"]) { try await package.setLabel(label, for: id) }

            var d: [EngineStroke] = []
            for (k, y) in [150.0, 200.0, 250.0].enumerated() {
                d.append(line(CGPoint(x: 80, y: y), CGPoint(x: 80 + 300 - Double(k) * 60, y: y), color: .black))
            }
            d.append(line(CGPoint(x: 80, y: 360), CGPoint(x: 330, y: 360), color: .systemBlue))
            d.append(line(CGPoint(x: 80, y: 460), CGPoint(x: 260, y: 460), color: .systemBlue))
            var objects = PageObjects.empty(pageId: ids[0])
            try LinkEditing.insert(LinkEditing.make(over: CGRect(x: 76, y: 340, width: 260, height: 32),
                                                    target: TextLink(kind: .url, url: "https://www.apple.com")),
                                   into: &objects)
            try LinkEditing.insert(LinkEditing.make(over: CGRect(x: 76, y: 440, width: 190, height: 32),
                                                    target: TextLink(kind: .page, pageId: ids[2])),
                                   into: &objects)
            try await package.stagePage(ids[0], ink: (PageInk.encode(DebugSeed.Ink.drawing(d)).data, PageInk.contentVersion),
                                        objects: objects, editGeneration: 1)
            _ = try await package.close()
            NSLog("[NibSeed] seeded phase4a library")
        } catch {
            NSLog("[NibSeed] seeding failed: \(error)")
        }
    }

    /// A straight Nib Ink ball pen stroke, 3 pt wide.
    private static func line(_ a: CGPoint, _ b: CGPoint, color: UIColor) -> EngineStroke {
        let n = 12
        return DebugSeed.Ink.stroke((0...n).map { i in
            let t = CGFloat(i) / CGFloat(n)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }, color: color, width: 3)
    }

    /// A one-page cover PDF: a deep teal face, a title band and a pattern of rings (vector, so it stays sharp).
    static func coverPDF() -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { c in
            c.beginPage()
            UIColor(red: 0.07, green: 0.33, blue: 0.36, alpha: 1).setFill()
            UIBezierPath(rect: bounds).fill()
            UIColor(white: 1, alpha: 0.12).setStroke()
            for k in 0..<9 {
                let r = CGFloat(60 + k * 36)
                let ring = UIBezierPath(ovalIn: CGRect(x: 520 - r, y: 680 - r, width: r * 2, height: r * 2))
                ring.lineWidth = 6
                ring.stroke()
            }
            UIColor(white: 0.97, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 72, y: 180, width: 468, height: 120), cornerRadius: 10).fill()
            ("PDF COVER" as NSString).draw(at: CGPoint(x: 100, y: 212), withAttributes: [
                .font: UIFont.systemFont(ofSize: 44, weight: .heavy),
                .foregroundColor: UIColor(red: 0.07, green: 0.33, blue: 0.36, alpha: 1)])
        }
    }
}
#endif
