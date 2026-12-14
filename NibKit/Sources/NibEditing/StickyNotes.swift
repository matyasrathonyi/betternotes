import CoreGraphics
import Foundation
import NibFormat

/// Sticky notes: a sticky note is a `text` item with a `sticky` member (FORMAT.md
/// section 4, version 2). The Sticky Note tool's colours, a new note, sizes and shapes.
public enum StickyNotes {
    /// The Sticky Note sub-bar (126): nine pastels, a divider, then white.
    public static let pastels: [RGBA] = ["#FFAEB2FF", "#FFCE9DFF", "#FAE778FF", "#ACF595FF", "#A9EFECFF",
                                         "#CDE5FFFF", "#EBD8FFFF", "#FDCCE9FF", "#E4E2DCFF"].map { RGBA(hex: $0)! }
    public static let white = RGBA(hex: "#FFFFFFFF")!
    public static var colors: [RGBA] { pastels + [white] }
    /// Yellow, the default (selected in 126).
    public static let defaultColor = pastels[2]

    /// Names for accessibility and tooltips (our own words).
    public static func name(of c: RGBA) -> String {
        switch colors.firstIndex(of: c) {
        case 0: "Pink"
        case 1: "Orange"
        case 2: "Yellow"
        case 3: "Green"
        case 4: "Teal"
        case 5: "Blue"
        case 6: "Purple"
        case 7: "Rose"
        case 8: "Grey"
        case 9: "White"
        default: c.hex
        }
    }

    /// Note text, dark ink, top-left: 16 pt, a third smaller than the earlier 24 pt. The
    /// bar shows Nib's real size, as text boxes do.
    public static let textSize = 16.0
    public static let textColor = RGBA(hex: "#1C1C1EFF")!

    public enum Size: String, CaseIterable, Sendable {
        case small, medium, large
        public var title: String { rawValue.capitalized }
        /// Side of a square note, page points. Medium is the 150 pt note a tap places.
        public var side: Double {
            switch self {
            case .small: 110
            case .medium: 150
            case .large: 220
            }
        }
    }

    public enum Shape: String, CaseIterable, Sendable {
        case square, tall, wide
        public var title: String { rawValue.capitalized }
        /// Width and height as multiples of the size's side.
        var aspect: (w: Double, h: Double) {
            switch self {
            case .square: (1, 1)
            case .tall: (0.75, 1.3)
            case .wide: (1.3, 0.75)
            }
        }
    }

    public static func frameSize(_ size: Size, _ shape: Shape) -> CGSize {
        CGSize(width: (size.side * shape.aspect.w).rounded(), height: (size.side * shape.aspect.h).rounded())
    }

    /// The size and shape a note's frame is closest to (menus show a check on them).
    public static func classify(_ frame: Rect) -> (Size, Shape)? {
        for size in Size.allCases {
            for shape in Shape.allCases {
                let s = frameSize(size, shape)
                if abs(s.width - frame.w) < 1, abs(s.height - frame.h) < 1 { return (size, shape) }
            }
        }
        return nil
    }

    public static func style(color: RGBA) -> TextStyle {
        TextStyle(font: "modern", size: textSize, rgba: textColor, align: .left, lineSpacing: .auto,
                  autoHeight: false, background: color, border: nil, padding: 10, cornerRadius: 0, shadow: true)
    }

    /// A new medium note centred on `point` (a tap), kept on the page.
    public static func note(at point: CGPoint, color: RGBA, pageSize: CGSize, now: Date = .nibNow()) -> TextObject {
        let s = frameSize(.medium, .square)
        var x = point.x - s.width / 2
        var y = point.y - s.height / 2
        x = min(max(x, 0), max(0, pageSize.width - s.width))
        y = min(max(y, 0), max(0, pageSize.height - s.height))
        return TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: x, y: y, w: s.width, h: s.height), createdAt: now),
                          text: "", style: style(color: color), sticky: StickyNote())
    }

    /// Resizes a note to a size and shape about its centre.
    public static func resized(_ t: TextObject, _ size: Size, _ shape: Shape) -> TextObject {
        var t = t
        let s = frameSize(size, shape)
        let f = t.header.frame
        t.header.frame = Rect(x: f.x + f.w / 2 - s.width / 2, y: f.y + f.h / 2 - s.height / 2, w: s.width, h: s.height)
        return t
    }
}

/// The Sticky Note tool's remembered colour.
public struct StickyToolState: Codable, Sendable, Equatable {
    public var color: RGBA

    public init(color: RGBA = StickyNotes.defaultColor) { self.color = color }

    public static func load(from defaults: some ToolStateStorage = UserDefaults.standard,
                            key: String = "editorStickyTool") -> StickyToolState {
        guard let data = defaults.data(forKey: key),
              let o = try? JSONDecoder().decode(StickyToolState.self, from: data) else { return StickyToolState() }
        return o
    }

    public func save(to defaults: some ToolStateStorage = UserDefaults.standard, key: String = "editorStickyTool") {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }
}
