import UIKit
import NibEditing
import NibTextLayout

/// Text size in Markdown notes: the Markdown level of `TypedTextSize` (NibKit) over the base size.
///
/// The Mac: View > Zoom In, Zoom Out and Actual Size
/// (Command-plus, Command-minus, Command-0): half-level steps of 1.2 to the level, from -2.5 (0.634) to +3 (1.728),
/// over the Mac's base sizes.
///
/// The iPad and the iPhone: the base is the system text size (Dynamic Type
/// body over its default 17 pt), the same level on top, set from the note's Text Size button or Settings > Editor.
///
/// The fonts and every space and indent are laid out again at the new size (`MarkdownAttributes.zoom`), never scaled
/// as a picture, so text stays sharp. The level is this device's, for every note, kept across launches; the files are
/// never touched.
@MainActor
enum MarkdownZoom {
    static let changed = Notification.Name("nib.markdown.zoomChanged")
    /// Debug runs on a test library (`-NibStorageRoot`) keep their own level, so a UI test leaves nothing behind.
    private static var key: String { TypedTextSize.defaultsKey(.markdown) + DebugIsolation.suffix }

    static var level: Double { TypedTextSize.level(stored: UserDefaults.standard.double(forKey: key)) }

    /// The system text size as a ratio to its default; 1 on the Mac, which keeps its own base sizes.
    static var baseRatio: Double {
        guard !InputStyleMode.isPointerFirst else { return 1 }
        let category = UIApplication.shared.preferredContentSizeCategory
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        return TypedTextSize.baseRatio(dynamicTypeBody: Double(body.pointSize))
    }

    /// What every size in a note is laid out at: the base ratio times the level's factor.
    static var factor: CGFloat { CGFloat(TypedTextSize.scale(baseRatio: baseRatio, level: level)) }

    static func change(for command: MacMenuBar.Command) -> TypedTextSize.Change? {
        switch command {
        case .zoomIn: .bigger
        case .zoomOut: .smaller
        case .actualSize: .actualSize
        default: nil
        }
    }

    static func canRun(_ command: MacMenuBar.Command) -> Bool {
        change(for: command).map { TypedTextSize.canChange($0, from: level) } ?? false
    }

    static func run(_ command: MacMenuBar.Command) {
        if let change = change(for: command) { apply(change) }
    }

    static func apply(_ change: TypedTextSize.Change) {
        if let next = TypedTextSize.level(after: change, from: level) { set(level: next) }
    }

    /// A new level from the Text Size button, Settings or the Mac's View menu: every open note lays out again.
    static func set(level new: Double) {
        let clamped = TypedTextSize.level(stored: new)
        guard clamped != level else { return }
        UserDefaults.standard.set(clamped, forKey: key)
        systemSizeChanged()
    }

    /// The system text size or the level changed: the new size for the fonts, then every open note restyles.
    static func systemSizeChanged() {
        MarkdownAttributes.zoom = factor
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static var observing = false

    /// The iPad and the iPhone: follow a change of the system text size while the app runs (Control Centre or
    /// Settings). Once per launch.
    static func observeSystemSize() {
        guard !observing, !InputStyleMode.isPointerFirst else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { systemSizeChanged() }
        }
    }

    private static var fontKey: String { TypedTextFont.defaultsKey + DebugIsolation.suffix }

    /// The font notes are shown in (Settings > Editor > Text Size); the files have none.
    static var font: TypedTextFont {
        TypedTextFont(stored: UserDefaults.standard.string(forKey: fontKey), families: TextFonts.families)
    }

    static func set(font: TypedTextFont) {
        guard font != self.font else { return }
        UserDefaults.standard.set(font.stored, forKey: fontKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The Text Size button's menu (the iPad and the iPhone): `TypedTextSizeMenu`, shared with Documents.
    static func menu() -> UIMenu {
        TypedTextSizeMenu.make(level: level, id: "mdnote.textSize") { apply($0) }
    }
}
