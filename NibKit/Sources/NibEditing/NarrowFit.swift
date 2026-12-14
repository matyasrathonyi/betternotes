import Foundation

/// The floating object bars (text formatting, a selection's actions, Text Style) in a window narrower than the bar
/// (an iPhone: the text formatting bar is 383 pt, wider than a 375 pt phone, and its left end ran off the
/// window). The bar keeps `margin` from each edge of the window and scrolls inside that width; a bar that fits keeps
/// its own width, so nothing changes on an iPad.
public enum ObjectBarFit {
    /// The gap between a bar and each side of its window, the bars' existing clamp.
    public static let margin: Double = 12

    /// The bar's width for `content` points of buttons in a `host` points wide window.
    public static func width(content: Double, host: Double) -> Double {
        guard host > 2 * margin else { return content }
        return min(content, host - 2 * margin)
    }
}

/// The export sheet's format cards (PDF, Image, Betternotes File) in a narrow sheet (an iPhone: at 375 pt
/// the third card's title ran past the card). The cards stay in one row while each is at least `minimumWidth` wide;
/// below that they wrap into rows of equal size (two by two for four cards, two and one for three), so every card
/// keeps a readable title. The iPad's 536 pt sheet keeps its one row.
public enum ExportCardRows {
    /// The narrowest card that shows "Betternotes File" (14 pt, wrapped to two lines) with its insets.
    public static let minimumWidth: Double = 100
    /// The gap between cards, across and down.
    public static let spacing: Double = 16

    /// How many cards go in each row, in order, for `count` cards in a row `width` points wide.
    public static func rows(count: Int, width: Double) -> [Int] {
        guard count > 0 else { return [] }
        let fits = max(1, Int((width + spacing) / (minimumWidth + spacing)))
        guard fits < count else { return [count] }
        let rowCount = (count + fits - 1) / fits
        let perRow = (count + rowCount - 1) / rowCount
        var out: [Int] = []
        var left = count
        while left > 0 {
            out.append(min(perRow, left))
            left -= perRow
        }
        return out
    }
}
