import Foundation

/// How the device is mainly driven: the Mac is pointer first (trackpad, mouse and keyboard),
/// the iPad and the iPhone are touch first. A pointer-first device gets Mac density (menu rows the size of macOS
/// menus, not 44 pt touch targets), hover, keyboard navigation in popups and menus instead of touch popovers. The
/// iPad and the iPhone keep everything as it is. Decided once per launch; the app reads it as `InputStyleMode.style`.
///
/// The Mac app runs in the scaled iPad idiom (77 %), so metrics here are in iPad points: a 22 pt macOS menu row is
/// 28.5 iPad points, 13 pt macOS menu text is 17 iPad points.
public enum InputStyle: Sendable, Equatable {
    case touch
    case pointer

    /// The launch argument that turns pointer first on for any device: `-NibPointerFirst YES`, so the Mac surfaces
    /// can be tried in the iPad simulator. Without it only the Mac is pointer first.
    public static let launchArgument = "-NibPointerFirst"

    /// The Mac is pointer first; the iPad and the iPhone are touch first unless the launch argument says otherwise.
    public static func resolve(device: InkInputPolicy.Device, arguments: [String]) -> InputStyle {
        if device == .mac { return .pointer }
        guard let i = arguments.firstIndex(of: launchArgument), i + 1 < arguments.count,
              ["yes", "1", "true"].contains(arguments[i + 1].lowercased()) else { return .touch }
        return .pointer
    }

    public var isPointerFirst: Bool { self == .pointer }

    /// Sizes of menus and lists at this input style.
    public var menu: MenuMetrics { self == .pointer ? .pointer : .touch }
}

/// Sizes of a menu or list popup (rows, headers, insets), in iPad points.
public struct MenuMetrics: Sendable, Equatable {
    /// A row's height.
    public let rowHeight: CGFloat
    /// A section header's height.
    public let headerHeight: CGFloat
    /// Row title size.
    public let titleSize: CGFloat
    /// Section header size (capitals).
    public let headerSize: CGFloat
    /// Space between the panel edge and the rows (the selection highlight is inset by this much).
    public let inset: CGFloat
    /// Corner radius of the panel.
    public let corner: CGFloat
    /// Corner radius of the selection highlight.
    public let selectionCorner: CGFloat

    /// Touch sizes (today's iPad popovers).
    public static let touch = MenuMetrics(rowHeight: 44, headerHeight: 40, titleSize: 17, headerSize: 13, inset: 16,
                                          corner: 26, selectionCorner: 10)
    /// macOS menu sizes scaled to the iPad idiom: 22 pt rows, 13 pt text, 8 pt corners, 5 pt insets. The selection's
    /// corner is the panel's minus the inset, so the two curves stay parallel.
    public static let pointer = MenuMetrics(rowHeight: 28, headerHeight: 26, titleSize: 17, headerSize: 13, inset: 6,
                                            corner: 10, selectionCorner: 4)

    /// The height of a menu with these sections (header shown or not, row count each), plus the top and bottom inset.
    public func height(sections: [(header: Bool, rows: Int)]) -> CGFloat {
        let body = sections.reduce(CGFloat(0)) { sum, s in sum + (s.header ? headerHeight : 0) + CGFloat(s.rows) * rowHeight }
        return body + 2 * inset
    }
}
