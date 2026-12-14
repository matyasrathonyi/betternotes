import UIKit
import NibFormat
import NibStore

/// Study sets in the library: + New > Study Set, the list of sets for Create Card, the cover,
/// and Export (CSV or the Nib package).
extension LibraryStore {
    /// `+ New > Study Set`: an `Untitled Study Set` in `folder`, with its cover; opened in a tab unless
    /// `open` is false (Create Card's New Study Set). Returns its URL.
    @discardableResult
    func createStudySet(in folder: String, title: String = "Untitled Study Set", set: StudySet = StudySet(),
                        files: [String: Data] = [:], seam: EditorSeam?, open: Bool = true) async -> URL? {
        do {
            let gather = await gathered()
            let pkg = try await StudySetPackage.create(in: folderURL(folder), title: title, set: set, files: files, root: root,
                                                       gather: gather, knownNames: knownNames(in: folder), createdBy: Self.createdBy)
            try? await pkg.writeThumbnail(StudySetCover.png(title: title, set: set, pictures: [:]))
            let url = await pkg.url
            await reload()
            if open, let seam { self.open(url: url, in: seam) }
            return url
        } catch {
            report(error)
            return nil
        }
    }

    /// Every study set in the library (Create Card's list), by title. Locked sets are found by their
    /// `cards` folder.
    var studySets: [LibraryItem] {
        items.filter { $0.isNotebook && DocumentKind.of(package: $0.url) == .studySet }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

/// The library cover of a study set (Nib's own art): a
/// deep teal cover with three stacked cards, the first card's front on the top card, the title and
/// the card count.
@MainActor
enum StudySetCover {
    static let size = CGSize(width: 612, height: 792)

    static func png(title: String, set: StudySet, pictures: [String: UIImage]) -> Data {
        image(title: title, set: set, pictures: pictures).pngData() ?? Data()
    }

    static func image(title: String, set: StudySet, pictures: [String: UIImage]) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let colors = [UIColor(red: 0.13, green: 0.33, blue: 0.36, alpha: 1).cgColor,
                          UIColor(red: 0.09, green: 0.22, blue: 0.27, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            // Three cards, the back two turned a little.
            let cardSize = CGSize(width: 432, height: 288)
            // Cards, title and count sit in the upper two thirds, so the library's select
            // circle (at the lower centre of every cover) lands on plain teal.
            let center = CGPoint(x: size.width / 2, y: 236)
            for (angle, alpha) in [(-0.10, 0.55), (0.07, 0.75), (0.0, 1.0)] as [(CGFloat, CGFloat)] {
                cg.saveGState()
                cg.translateBy(x: center.x, y: center.y)
                cg.rotate(by: angle)
                let r = CGRect(x: -cardSize.width / 2, y: -cardSize.height / 2, width: cardSize.width, height: cardSize.height)
                cg.setShadow(offset: CGSize(width: 0, height: 6), blur: 14, color: UIColor.black.withAlphaComponent(0.3).cgColor)
                UIColor(white: 1, alpha: alpha).setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 18).fill()
                cg.restoreGState()
            }
            // The top card shows the first card's front.
            let top = CGRect(x: center.x - cardSize.width / 2, y: center.y - cardSize.height / 2,
                             width: cardSize.width, height: cardSize.height)
            if let front = set.cards.first(where: { !$0.front.isEmpty })?.front {
                cg.saveGState()
                UIBezierPath(roundedRect: top, cornerRadius: 18).addClip()
                if let path = front.image, let img = pictures[path] { draw(img, fitting: top.insetBy(dx: 20, dy: 20)) }
                if let text = front.plainText {
                    let style = NSMutableParagraphStyle()
                    style.alignment = .center
                    let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.black,
                                                                .paragraphStyle: style]
                    let box = top.insetBy(dx: 28, dy: 24)
                    let h = min(box.height, (text as NSString).boundingRect(with: box.size, options: .usesLineFragmentOrigin,
                                                                            attributes: attrs, context: nil).height)
                    (text as NSString).draw(with: CGRect(x: box.minX, y: box.midY - h / 2, width: box.width, height: h),
                                            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
                }
                if let path = front.ink, let img = pictures[path] { img.draw(in: top) }
                cg.restoreGState()
            }
            // Title and count.
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let titleAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 46, weight: .bold),
                                                             .foregroundColor: UIColor.white, .paragraphStyle: style]
            let titleBox = CGRect(x: 48, y: 412, width: size.width - 96, height: 112)
            let titleHeight = min(titleBox.height, ceil((title as NSString).boundingRect(
                with: titleBox.size, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: titleAttrs, context: nil).height))
            (title as NSString).draw(with: titleBox, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                     attributes: titleAttrs, context: nil)
            // 42 pt, about 9 pt at the grid's 135 pt tile (28 pt read as 6 pt), and
            // brighter on the teal.
            let count = set.cards.count == 1 ? "1 Card" : "\(set.cards.count) Cards"
            let countAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 42, weight: .semibold),
                                                             .foregroundColor: UIColor(white: 1, alpha: 0.86), .paragraphStyle: style]
            (count as NSString).draw(with: CGRect(x: 48, y: titleBox.minY + titleHeight + 6, width: size.width - 96, height: 56),
                                     options: .usesLineFragmentOrigin, attributes: countAttrs, context: nil)
        }
    }

    private static func draw(_ image: UIImage, fitting r: CGRect) {
        let s = min(r.width / max(1, image.size.width), r.height / max(1, image.size.height))
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        image.draw(in: CGRect(x: r.midX - size.width / 2, y: r.midY - size.height / 2, width: size.width, height: size.height))
    }
}

/// Export of a study set: CSV (front and back text) or the `.nibnote` package (FORMAT.md section 13).
@MainActor
enum StudySetExport {
    enum Format { case csv, nib }

    /// One row per card, RFC 4180 quoting; sides without text are empty cells.
    nonisolated static func csv(_ set: StudySet) -> String {
        func cell(_ s: String?) -> String {
            let t = s ?? ""
            guard t.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return t }
            return "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return set.cards.map { "\(cell($0.front.plainText)),\(cell($0.back.plainText))" }.joined(separator: "\r\n") + "\r\n"
    }

    /// The library's document menu Export: asks CSV or Nib, then exports.
    static func ask(url: URL, title: String, report: @escaping (String) -> Void) {
        guard let top = LibraryExport.topController() else { return }
        var presenter = top
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let sheet = UIAlertController(title: "Export \u{201C}\(title)\u{201D}", message: nil, preferredStyle: .alert)
        sheet.addAction(UIAlertAction(title: "CSV (Text Only)", style: .default) { _ in
            Task {
                guard let set = try? await StudySetPackage.open(url).set else { return report("Betternotes could not read \u{201C}\(title)\u{201D}.") }
                export(url: url, title: title, set: set, format: .csv, from: nil, report: report)
            }
        })
        sheet.addAction(UIAlertAction(title: "Betternotes Format", style: .default) { _ in
            export(url: url, title: title, set: StudySet(), format: .nib, from: nil, report: report)
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        presenter.present(sheet, animated: true)
    }

    /// Writes the file into a temporary folder (UI tests: `-NibExportDirectory`) and shares it.
    static func export(url: URL, title: String, set: StudySet, format: Format, from anchor: UIView?,
                       report: @escaping (String) -> Void) {
        Task {
            do {
                let folder = EditorTestHooks.exportDirectory
                    ?? FileManager.default.temporaryDirectory.appending(path: "Export-\(UUID().uuidString)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = NameRules.sanitize(title)
                let out: URL
                switch format {
                case .csv:
                    out = folder.appending(path: "\(name).csv")
                    try Data(csv(set).utf8).write(to: out, options: .atomic)
                case .nib:
                    out = folder.appending(path: "\(name).nibnote", directoryHint: .isDirectory)
                    try await Task.detached(priority: .userInitiated) {
                        var copyError: (any Error)?
                        var coordError: NSError?
                        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { src in
                            do { try FileManager.default.copyItem(at: src, to: out) } catch { copyError = error }
                        }
                        if let coordError { throw coordError }
                        if let copyError { throw copyError }
                    }.value
                }
                if EditorTestHooks.exportDirectory == nil { share(out, from: anchor) }
            } catch {
                report("Betternotes could not export \u{201C}\(title)\u{201D}: \(error.localizedDescription)")
            }
        }
    }

    private static func share(_ file: URL, from anchor: UIView?) {
        guard let top = LibraryExport.topController() else { return }
        var presenter = top
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        #if targetEnvironment(macCatalyst)
        presenter.present(UIDocumentPickerViewController(forExporting: [file], asCopy: true), animated: true)
        #else
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            if let anchor {
                popover.sourceView = anchor
                popover.sourceRect = anchor.bounds
            } else if let view = presenter.view {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(sheet, animated: true)
        #endif
    }
}
