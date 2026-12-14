import NibFormat

/// One edit from a text document table's cell menu (Add Row, Add Column, Delete Row, Delete Column) on the table's rows
/// (`TextBlock.rows`, FORMAT.md section 11). Rows are decoded without a shape check, so a foreign, hand-edited or badly
/// merged file can hold a table whose rows differ in length, or no rows at all: the edit squares the rows first (a short
/// row gets empty cells at its end), so it never indexes past a row. A table whose rows are all as long as the first is
/// edited exactly as before (release QA C1).
public enum TableEdit: Equatable, Sendable {
    case addRow(after: Int)
    case addColumn(after: Int)
    case deleteRow(Int)
    case deleteColumn(Int)

    /// `rows` with every row as long as the longest (empty cells added at the end); unchanged when already so.
    public static func rectangular(_ rows: [[String]]) -> [[String]] {
        let width = rows.map(\.count).max() ?? 0
        guard rows.contains(where: { $0.count != width }) else { return rows }
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    /// The rows after the edit, nil when it changes nothing (no cells, an index outside the table, the last row or
    /// column).
    public func apply(to rows: [[String]]) -> [[String]]? {
        var t = Self.rectangular(rows)
        let width = t.first?.count ?? 0
        guard !t.isEmpty, width > 0 else { return nil }
        switch self {
        case .addRow(let r):
            guard t.indices.contains(r) else { return nil }
            t.insert(Array(repeating: "", count: width), at: r + 1)
        case .addColumn(let c):
            guard (0..<width).contains(c) else { return nil }
            for i in t.indices { t[i].insert("", at: c + 1) }
        case .deleteRow(let r):
            guard t.indices.contains(r), t.count > 1 else { return nil }
            t.remove(at: r)
        case .deleteColumn(let c):
            guard (0..<width).contains(c), width > 1 else { return nil }
            for i in t.indices { t[i].remove(at: c) }
        }
        return t
    }

    /// The cell formats (`TextBlock.cellFormats`) after the same edit, so each cell keeps its formatting where its text
    /// goes: `rows` are the rows before the edit. Nil when no cell has formatting afterwards.
    public func apply(toFormats formats: [[TextCellFormat]]?, rows: [[String]]) -> [[TextCellFormat]]? {
        guard let formats else { return nil }
        let t = Self.rectangular(rows)
        let width = t.first?.count ?? 0
        guard !t.isEmpty, width > 0, apply(to: rows) != nil else { return formats }
        var f: [[TextCellFormat]] = t.indices.map { r in
            (0..<width).map { c in r < formats.count && c < formats[r].count ? formats[r][c] : TextCellFormat() }
        }
        switch self {
        case .addRow(let r): f.insert(Array(repeating: TextCellFormat(), count: width), at: r + 1)
        case .addColumn(let c): for i in f.indices { f[i].insert(TextCellFormat(), at: c + 1) }
        case .deleteRow(let r): f.remove(at: r)
        case .deleteColumn(let c): for i in f.indices { f[i].remove(at: c) }
        }
        return TextCellFormat.normalized(f)
    }

    /// The column widths (`TextBlock.columnWidths`) after the edit: a new column takes the width of the one it was
    /// added after, a deleted one's width goes. `columns` is the column count before the edit; widths that do not
    /// match it (equal columns) stay nil.
    public func apply(toWidths widths: [Double]?, columns: Int) -> [Double]? {
        guard var w = widths, w.count == columns else { return nil }
        switch self {
        case .addColumn(let c) where (0..<columns).contains(c): w.insert(w[c], at: c + 1)
        case .deleteColumn(let c) where (0..<columns).contains(c) && columns > 1: w.remove(at: c)
        default: break
        }
        return w
    }
}
