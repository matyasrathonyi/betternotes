import UIKit

/// iPhone onboarding is portrait only: in landscape its buttons sit below the fold. While the cover is up the phone
/// turns to portrait and stays there; when it goes, the app rotates again as before. The iPad and the Mac never
/// change (real iPhone idiom only, not DEBUG `-NibPhoneLayout`).
@MainActor
enum PhoneOnboardingOrientation {
    /// True while the onboarding cover holds an iPhone in portrait (`NibAppDelegate` reads it).
    private(set) static var holdsPortrait = false

    static func coverChanged(shown: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone, holdsPortrait != shown else { return }
        holdsPortrait = shown
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            // Turn now: to portrait while the cover is up, back to the way the phone is held when it goes.
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: supported))
        }
    }

    /// The app's orientations for `application(_:supportedInterfaceOrientationsFor:)`: portrait while the cover holds
    /// it, else what Info.plist lists for the device (iPhone: portrait and both landscapes; iPad: all four).
    static var supported: UIInterfaceOrientationMask {
        if holdsPortrait { return .portrait }
        return UIDevice.current.userInterfaceIdiom == .phone ? .allButUpsideDown : .all
    }
}
