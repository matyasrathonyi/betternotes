import Foundation

/// Caps on what a Markdown or Word file handed to Nib can make the importer hold.
/// Real files stay far below them; a small crafted file must not grow into gigabytes in memory.
public enum TextImportLimits {
    /// Elements in one XML part of a Word file. Every element is a tree node in memory (about 210 bytes each).
    public static let maxXMLElements = 2_000_000
    /// Cells in one table after short rows are padded to the widest row.
    public static let maxTableCells = 250_000
    /// Columns in one table (Word's own limit is 63).
    public static let maxTableColumns = 1_000
    /// A Markdown file, read whole into memory and parsed (about 100 MB of memory and 2 s a megabyte on a Mac).
    public static let maxMarkdownBytes = 4 << 20
    /// One image a Markdown file points to, and all of them together.
    public static let maxImageBytes: UInt64 = 50 << 20
    public static let maxTotalImageBytes: UInt64 = 512 << 20

    /// `rows` cut to `maxTableColumns` columns and to as many rows as fit `maxTableCells` once padded to the widest row.
    static func capped<T>(_ rows: [[T]]) -> [[T]] {
        let width = min(maxTableColumns, rows.map(\.count).max() ?? 0)
        guard width > 0 else { return rows }
        let keep = max(1, maxTableCells / width)
        return rows.prefix(keep).map { $0.count > width ? Array($0.prefix(width)) : $0 }
    }
}
