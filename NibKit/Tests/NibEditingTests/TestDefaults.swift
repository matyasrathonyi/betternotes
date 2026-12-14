import Foundation
import NibEditing

/// In-memory stand-in for UserDefaults, one per test, so tests running in parallel never share
/// state and nothing is written to ~/Library/Preferences.
final class TestDefaults: ToolStateStorage, @unchecked Sendable {
    private var values: [String: Any] = [:]
    private let lock = NSLock()

    var defaults: TestDefaults { self }

    func data(forKey defaultName: String) -> Data? {
        lock.withLock { values[defaultName] as? Data }
    }

    func set(_ value: Any?, forKey defaultName: String) {
        lock.withLock { values[defaultName] = value }
    }

    func cleanUp() {
        lock.withLock { values.removeAll() }
    }
}
