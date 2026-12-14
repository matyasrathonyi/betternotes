import Foundation

/// File names of the open ink export (FORMAT.md section 7, "Export files").
public enum InkExportNaming {
    /// One page: `<title> - Page N.json`.
    public static func pageFile(title: String, pageIndex: Int) -> String {
        "\(title) - Page \(pageIndex + 1).json"
    }

    /// The whole notebook: a folder `<title> (Nib Ink)`.
    public static func folder(title: String) -> String {
        "\(title) (Nib Ink)"
    }

    /// Files inside the folder, `Page 001.json` and on, zero padded to at least three digits so name order
    /// is page order.
    public static func folderFiles(pageCount: Int) -> [String] {
        let width = max(3, String(pageCount).count)
        return (0..<pageCount).map { i in
            let n = String(i + 1)
            return "Page \(String(repeating: "0", count: width - n.count))\(n).json"
        }
    }
}
