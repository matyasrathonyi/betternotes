import SwiftUI
import UIKit

/// iPhone layout: the library's compact patterns on an iPhone (two grid columns at any phone width, the
/// New panel as a sheet, select mode's actions in a bottom bar). Keyed on the iPhone idiom, not the size class, so
/// an iPad in a narrow Split View or Slide Over window keeps its layout. DEBUG `-NibPhoneLayout` turns it on in an
/// iPad simulator; with `-NibNarrowWindow 375` that shows the iPhone library without booting an iPhone simulator.
enum PhoneLayout {
    @MainActor static let isOn: Bool = {
        if UIDevice.current.userInterfaceIdiom == .phone { return true }
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-NibPhoneLayout")
        #else
        return false
        #endif
    }()

    /// `isOn` for code that may run off the main actor (TextKit's attachment sizes read the page view flag). The same
    /// answer: an iPhone (the device or simulator model), or DEBUG `-NibPhoneLayout`.
    nonisolated static let isPhoneAnywhere: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NibPhoneLayout") { return true }
        #endif
        if let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return model.hasPrefix("iPhone") }
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return machine.hasPrefix("iPhone")
    }()
}

extension EnvironmentValues {
    /// The width of one library grid cell (`LibraryGridCell`, `BookmarkedPageCell`, `TrashCell`): 180 pt on iPad;
    /// narrower on an iPhone in portrait, so two columns fit (`LibraryBrowser.gridLayout`).
    @Entry var libraryCellWidth: CGFloat = LibraryGridCell.width
    /// The library grid's tile size, times the default (`LibraryTileSize`; View > Zoom In and Zoom Out): the covers
    /// and folders of `LibraryGridCell` scale by it, their titles do not. 1 everywhere but the library's own grid.
    @Entry var libraryTileScale: CGFloat = 1
}
