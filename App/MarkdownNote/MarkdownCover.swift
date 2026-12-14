import UIKit
import NibMarkdown

/// A Markdown note's library cover: a white page with its first lines, headings larger, syntax left as typed.
nonisolated enum MarkdownCover {
    /// Letter proportions, as text documents' previews.
    static let pageSize = CGSize(width: 612, height: 792)

    static func image(_ file: URL, pixelWidth: Int) -> UIImage? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 6000)) ?? Data()
        let text = String(decoding: head, as: UTF8.self)
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })
            .prefix(40)
        let body = NSMutableAttributedString()
        var inFrontmatter = lines.first.map { $0.trimmingCharacters(in: .whitespaces) == "---" } ?? false
        var first = true
        for raw in lines {
            let line = String(raw)
            if inFrontmatter {
                if !first, ["---", "..."].contains(line.trimmingCharacters(in: .whitespaces)) { inFrontmatter = false }
                first = false
                continue
            }
            first = false
            var size: CGFloat = 15, weight = UIFont.Weight.regular
            var shown = line
            if let level = headingLevel(line) {
                size = [30, 25, 21, 18, 16, 15][level - 1]
                weight = .bold
                shown = String(line.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            }
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 4
            body.append(NSAttributedString(string: shown + "\n", attributes: [
                .font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: UIColor.black, .paragraphStyle: style,
            ]))
        }
        let scale = CGFloat(pixelWidth) / pageSize.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let px = CGSize(width: CGFloat(pixelWidth), height: (pageSize.height * scale).rounded())
        return UIGraphicsImageRenderer(size: px, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: px))
            ctx.cgContext.scaleBy(x: scale, y: scale)
            body.draw(with: CGRect(x: 56, y: 56, width: pageSize.width - 112, height: pageSize.height - 112),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " || rest.first == "\t" ? hashes : nil
    }
}
