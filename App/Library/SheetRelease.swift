import UIKit

/// The New Notebook sheet's non-animated dismissal, left to the system.
@MainActor
final class SheetRelease: NSObject {
    /// The sheet shown in the key window was just told to go without animation.
    static func dismissing() {}
}
