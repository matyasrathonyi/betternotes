import UIKit
import NibEditing

/// The one place the app asks whether this device takes ink (`InkInputPolicy`, NibKit). Off on the Mac and on the
/// iPhone; on for the iPad unless launched with `-NibNoInkInput YES`. Decided once per launch.
@MainActor
enum InkInputMode {
    static let policy: InkInputPolicy = InkInputPolicy.resolve(device: device, arguments: ProcessInfo.processInfo.arguments)

    /// Shorthand for `policy.allowsInk`.
    static var allowsInk: Bool { policy.allowsInk }

    static var device: InkInputPolicy.Device {
        #if targetEnvironment(macCatalyst)
        return .mac
        #else
        // The iPad app on a Mac ("Designed for iPad") reports the iPad idiom.
        if ProcessInfo.processInfo.isiOSAppOnMac { return .mac }
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: return .phone
        case .mac: return .mac
        default: return .pad
        }
        #endif
    }
}
