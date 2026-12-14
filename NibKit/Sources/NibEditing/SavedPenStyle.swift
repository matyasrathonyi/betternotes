import Foundation
import NibFormat

/// A saved pen style: pen type, colour, width and line style, kept in `ToolState` so the pen
/// popover and the squeeze palette can bring that pen back with one tap. Pens only; the pen feel sliders are not part
/// of a style (they stay per pen type).
public struct SavedPenStyle: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var penType: ToolState.PenType
    public var color: RGBA
    /// Page points, like the pen's width slots.
    public var width: Double
    public var dash: ShapeDash

    public init(id: UUID = UUID(), penType: ToolState.PenType, color: RGBA, width: Double, dash: ShapeDash) {
        self.id = id
        self.penType = penType
        self.color = color
        self.width = width
        self.dash = dash
    }

    /// Widths closer than this are one width (the slider stores what it shows, to about a hundredth of a point).
    public static let widthTolerance = 0.005

    /// Same pen, colour, width and line style; the id does not count.
    public func matches(_ other: SavedPenStyle) -> Bool {
        penType == other.penType && dash == other.dash && color == other.color
            && abs(width - other.width) <= Self.widthTolerance
    }

    /// Repairs a decoded list: invalid colours and widths dropped, widths clamped to the pen's range, duplicate ids
    /// dropped, at most `ToolState.maxSavedPenStyles`.
    static func normalized(_ styles: [SavedPenStyle]) -> [SavedPenStyle] {
        let range = ToolState.widthRange(for: .pen)
        var ids = Set<UUID>()
        var out: [SavedPenStyle] = []
        for var s in styles where s.color.isValid && s.width.isFinite && ids.insert(s.id).inserted {
            s.width = min(max(s.width, range.lowerBound), range.upperBound)
            out.append(s)
            if out.count == ToolState.maxSavedPenStyles { break }
        }
        return out
    }
}

extension ToolState {
    /// Saved pen styles stop here.
    public static let maxSavedPenStyles = 8

    /// The pen as it is now: pen type, the selected colour and width slots, the selected slot's line style.
    public var currentPenStyle: SavedPenStyle {
        SavedPenStyle(penType: penType, color: pen.color, width: pen.width, dash: penDash)
    }

    /// Why Save Current Style is not offered, or nil when it is.
    public enum SavePenStyleBlock: Sendable, Equatable {
        case alreadySaved, full
    }

    public var savePenStyleBlock: SavePenStyleBlock? {
        if savedPenStyles.contains(where: { $0.matches(currentPenStyle) }) { return .alreadySaved }
        if savedPenStyles.count >= Self.maxSavedPenStyles { return .full }
        return nil
    }

    /// The state with the current pen appended as a saved style; nil when it is already saved or the list is full.
    public func savingCurrentPenStyle(id: UUID = UUID()) -> ToolState? {
        guard savePenStyleBlock == nil else { return nil }
        var s = self
        var style = currentPenStyle
        style.id = id
        s.savedPenStyles.append(style)
        return s
    }

    /// The saved style equal to the current pen (its tile is shown selected), if any. Only while the pen is the tool.
    public var selectedPenStyleID: UUID? {
        guard tool == .pen else { return nil }
        let current = currentPenStyle
        return savedPenStyles.first { $0.matches(current) }?.id
    }

    /// The state with `style` as the pen: the pen tool, the style's pen type, then the pen colour slot equal to the
    /// style's colour (or the selected slot overwritten with it), the width slot within `widthTolerance` (or the
    /// selected slot overwritten), and the style's line style on the slot then selected. Other slots never change.
    public func applying(_ style: SavedPenStyle) -> ToolState {
        var s = self
        s.select(.pen)
        s.penType = style.penType
        if let i = s.pen.colors.firstIndex(of: style.color) {
            s.pen.colorIndex = i
        } else {
            s.setSelectedColor(style.color)
        }
        if let i = s.pen.widths.firstIndex(where: { abs($0 - style.width) <= SavedPenStyle.widthTolerance }) {
            s.pen.widthIndex = i
        } else {
            s.setSelectedWidth(style.width)
        }
        s.penDash = style.dash
        return s
    }

    public func removingPenStyle(id: UUID) -> ToolState {
        var s = self
        s.savedPenStyles.removeAll { $0.id == id }
        return s
    }

    /// Drag to reorder: moves the style at `source` to `destination` (an index in the list after the move).
    public func movingPenStyle(from source: Int, to destination: Int) -> ToolState {
        guard savedPenStyles.indices.contains(source) else { return self }
        var s = self
        let style = s.savedPenStyles.remove(at: source)
        s.savedPenStyles.insert(style, at: min(max(destination, 0), s.savedPenStyles.count))
        return s
    }
}
