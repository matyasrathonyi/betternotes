import SwiftUI
import NibEditing

/// SwiftUI side of `EditorPreferences`: one observable copy for the Settings pages. Every change is
/// saved at once (`EditorPreferences.save` posts `didChange` for the editor and the library).
@MainActor @Observable
final class PreferencesModel {
    static let shared = PreferencesModel()

    var value: EditorPreferences {
        didSet { if value != oldValue { value.save() } }
    }

    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        value = EditorPreferences.current
        // Another window's Settings, or a slice writing a value, keeps this copy current.
        observer = NotificationCenter.default.addObserver(forName: EditorPreferences.didChange, object: nil,
                                                          queue: .main) { _ in
            MainActor.assumeIsolated {
                let now = EditorPreferences.current
                if PreferencesModel.shared.value != now { PreferencesModel.shared.value = now }
            }
        }
    }

    /// A binding to one value, for toggles and pickers.
    func binding<T>(_ path: WritableKeyPath<EditorPreferences, T>) -> Binding<T> {
        Binding(get: { self.value[keyPath: path] }, set: { self.value[keyPath: path] = $0 })
    }
}
