import UIKit
import NibEditing

/// The type scale and spacing for popovers and sheets (iPad Pro 11, points = pixels / 2), checked on the
/// "Nib iPad Pro 11" simulator. Other popovers and sheets adopt these names so
/// the whole app uses one scale.
enum PopoverMetrics {
    /// The Mac: the tool popovers at pointer density (rows 34 pt, 26 Mac points; tighter insets; the same type), unless
    /// `-NibMacTouchPanels YES` (`PanelDensityChoice`). The iPad and the iPhone keep the measured values below.
    static let isDense = PanelDensityChoice.isDense(style: InputStyleMode.style, arguments: ProcessInfo.processInfo.arguments)
    /// Row label in a card (`Require Hold to Snap`, `Pen Settings`): 15 pt.
    static let rowFont: CGFloat = 15
    /// One row of a card: 50 pt (100 px pitch).
    static var rowHeight: CGFloat { isDense ? 34 : 50 }
    /// The touch row, for surfaces that are not panels (Settings' rows).
    static let touchRowHeight: CGFloat = 50
    /// The grey caption over a card (`Settings`, `Advanced Options`): 15 pt semibold.
    static let sectionFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
    /// Caption to its card: 10 pt (text bottom to card top 23 px less the line's descent).
    static var sectionToCard: CGFloat { isDense ? 6 : 10 }
    /// Card to the next caption: 20 pt (45 px from card bottom to the caption's cap top).
    static var cardToSection: CGFloat { isDense ? 14 : 20 }
    /// First caption under the title bar: 19 pt down (the caption's cap top 53 pt under the title's).
    static var topInset: CGFloat { isDense ? 12 : 19 }
    /// Popover end under its last control: 20 pt (40 px under the caption).
    static var bottomInset: CGFloat { isDense ? 12 : 20 }
    /// Side insets of cards: 16 pt (32 px to the popover edge).
    static var sideInset: CGFloat { isDense ? 10 : 16 }
    /// Footnotes and empty-state captions: 12 pt.
    static let captionFont: CGFloat = 12
    /// The colour picker's empty History line: 11 pt (410 px against 442 at 12 pt).
    static let emptyCaptionFont: CGFloat = 11
    /// Caps header inside a card (`PEN THICKNESS`, `ERASER FILTER`): 11.5 pt (179 px against 187 at 12 pt).
    static let capsFont: CGFloat = 11.5
    /// Slider card titles and their percentage: 10.5 pt (`TIP SHARPNESS` 160 px against 184 at 12 pt).
    static let sliderTitleFont: CGFloat = 10.5
    /// Slider card row: 62.5 pt pitch (125 px), title cap top 11 pt and track 38.5 pt under the row's top.
    static var sliderRowHeight: CGFloat { isDense ? 52 : 62.5 }
    /// Type tiles (pen type, eraser type, stroke style): 11 pt caption (`Fountain Pen` 130 px against
    /// 166 at 14 pt; `Solid` 48 px against 62), 20 pt icon (40 px), 95 pt tall (190 px).
    static let tileFont: CGFloat = 11
    /// At 2x: at 20 the type glyphs drew 18.5 x 18 and 17 x 17.5 for target boxes of 21.5 x 21 and
    /// 20.5 x 21.5, their tops 3.5 pt low (402 against 398.5).
    static var tileIcon: CGFloat { isDense ? 20 : 23.5 }
    static var tileHeight: CGFloat { isDense ? 68 : 95 }
    /// Segmented control (`Presets / Custom / History`): 11.5 pt labels (`History` 78 px against
    /// 88 at 13 pt), drawn 33 pt tall (66 px; the iPadOS 26 control draws 2 pt inside its frame).
    static let segmentFont: CGFloat = 11.5
    static var segmentHeight: CGFloat { isDense ? 28 : 35 }
    /// Navigation title: 17 pt semibold.
    static let titleFont = UIFont.systemFont(ofSize: 17, weight: .semibold)
    /// Minimum distance from a popover to the screen edge (10 pt to the right edge).
    static let screenMargin: CGFloat = 10
}
