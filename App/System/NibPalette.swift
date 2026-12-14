import SwiftUI
import UIKit

/// App-wide colour tokens.
/// - `accent` #8E51F2 violet, the same fill in light and dark:
///   the selected tool, the selected sub-tool, sliders, the library's primary button. It is also the
///   asset catalog's `AccentColor`, so `Color.accentColor`, `.tint` and UIKit's `tintColor` follow it.
///   White on it is 4.56:1; it is 3.03:1 on the dark popover card #2C2C30 (the binding limit).
/// - `accentText`: small accent-coloured text. The fill fails 4.5:1 as text, so text takes a lightness step:
///   #8B4EEE in light, #A67AFF in dark.
/// - `confirm`: the round confirm button of sheet headers, now the accent.
/// - `switchOn` #01B578: every enabled switch track.
/// - `sheet` #1A1D1E and `sheetRow` #2A2D2E: sheet and nested-panel backgrounds and their row cards in
///   dark; light keeps the system grouped greys.
/// Revert: delete the AccentColor colour set and point these at the system colours.
enum NibPalette {
    static let accent = UIColor(red: 0x8E / 255, green: 0x51 / 255, blue: 0xF2 / 255, alpha: 1)
    static let accentText = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xA6 / 255, green: 0x7A / 255, blue: 0xFF / 255, alpha: 1)
        : UIColor(red: 0x8B / 255, green: 0x4E / 255, blue: 0xEE / 255, alpha: 1) }
    static let confirm = accent
    /// Accent text on grouped grey sheets (#F2F2F7), where `accentText` is 4.26:1. Light #7A3FE0
    /// (5.21:1 on #F2F2F7), dark as `accentText` (#A67AFF, 5.55:1 on #1C1C1E).
    static let accentTextOnGrey = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xA6 / 255, green: 0x7A / 255, blue: 0xFF / 255, alpha: 1)
        : UIColor(red: 0x7A / 255, green: 0x3F / 255, blue: 0xE0 / 255, alpha: 1) }
    /// Small secondary text that must reach 4.5:1 (library date lines). Light #6C6C70 (5.23:1 on
    /// white; SwiftUI's `.secondary` drew #8A8A8E, 3.44:1); dark keeps the system secondary label (6.36:1 on black).
    static let secondaryText = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor.secondaryLabel.resolvedColor(with: $0)
        : UIColor(red: 0x6C / 255, green: 0x6C / 255, blue: 0x70 / 255, alpha: 1) }
    /// Disclosure chevrons and unselected card outlines (non-text, 3:1). #8A8A8E is 3.44:1 on
    /// white, 3.08:1 on #F2F2F7 and 4.05:1 on #2C2C2E; the system chevron #C5C5C7 was 1.72:1 on white.
    static let disclosure = UIColor(red: 0x8A / 255, green: 0x8A / 255, blue: 0x8E / 255, alpha: 1)
    static let confirmGlyph = UIColor.white
    static let switchOn = UIColor(red: 0x01 / 255, green: 0xB5 / 255, blue: 0x78 / 255, alpha: 1)
    static let sheet = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 26 / 255, green: 29 / 255, blue: 30 / 255, alpha: 1) : .secondarySystemGroupedBackground }
    static let sheetRow = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 42 / 255, green: 45 / 255, blue: 46 / 255, alpha: 1) : .tertiarySystemGroupedBackground }
    /// Library sidebar: cool charcoal #191F20 and the selected row #383E3F in dark (it was
    /// the neutral system #1C1C1E and #323236). Light keeps the system greys. The library's tab sidebar
/// draws its own selection, so the mockup's lavender row (#E3DCFD) is not applied.
    static let librarySidebar = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 25 / 255, green: 31 / 255, blue: 32 / 255, alpha: 1) : .secondarySystemBackground }
    static let librarySidebarSelection = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 56 / 255, green: 62 / 255, blue: 63 / 255, alpha: 1) : .tertiarySystemFill }

    /// UIKit-wide defaults that SwiftUI and UIKit switches read. Called once at launch.
    @MainActor static func installAppearance() {
        UISwitch.appearance().onTintColor = switchOn
        // The pen popover's UISliders drew system blue on the simulator although the AccentColor asset is
        // the global accent, so the windows and sliders take the accent explicitly (FineTickSlider fills with its
        // tintColor, inherited from the window).
        UIWindow.appearance().tintColor = accent
        UISlider.appearance().minimumTrackTintColor = accent
    }
}

extension Color {
    static let nibAccent = Color(uiColor: NibPalette.accent)
    static let nibAccentText = Color(uiColor: NibPalette.accentText)
    static let nibSecondaryText = Color(uiColor: NibPalette.secondaryText)
    static let nibDisclosure = Color(uiColor: NibPalette.disclosure)
    static let nibConfirm = Color(uiColor: NibPalette.confirm)
    static let nibSwitchOn = Color(uiColor: NibPalette.switchOn)
    static let nibSheet = Color(uiColor: NibPalette.sheet)
    static let nibSheetRow = Color(uiColor: NibPalette.sheetRow)
}

/// The round confirm check in a sheet's navigation bar (Settings, Custom Size, Custom color): the native
/// prominent circle tinted pale blue with a white check.
struct ConfirmCheckLabel: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color(uiColor: NibPalette.confirmGlyph))
    }
}

extension View {
    /// A List inside a New Notebook panel (Size, Custom Size): #1A1D1E behind it in dark; its
    /// sections set `.listRowBackground(Color.nibSheetRow)`.
    func nibPanelList() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.nibSheet)
    }

    /// Styles a toolbar confirm button: prominent, circular, `confirm` tint.
    func confirmCheckStyle() -> some View {
        buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .tint(Color.nibConfirm)
    }
}
