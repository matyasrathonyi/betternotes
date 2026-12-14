import UIKit
import NibEditing

/// The one place the app asks whether this device is pointer first (`InputStyle`, NibKit): the Mac is, the iPad and
/// the iPhone are not (unless launched with `-NibPointerFirst YES`). Pointer first means Mac density, hover and
/// keyboard-driven menus instead of touch popovers. Decided once per launch, like `InkInputMode`.
@MainActor
enum InputStyleMode {
    static let style: InputStyle = InputStyle.resolve(device: InkInputMode.device, arguments: ProcessInfo.processInfo.arguments)

    /// Shorthand for `style.isPointerFirst`.
    static var isPointerFirst: Bool { style.isPointerFirst }
}
