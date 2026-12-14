import Foundation

/// Launch arguments read the same way everywhere (`-Name value`).
public enum LaunchArguments {
    /// The value after `name`, or nil when `name` is missing, last, or followed by an empty value. Storage
    /// (StorageSession) accepts `-NibStorageRoot` by this rule, so anything gated on a test library uses it too.
    public static func value(_ name: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count, !arguments[i + 1].isEmpty else { return nil }
        return arguments[i + 1]
    }

    /// The test library storage opens instead of the real one (`-NibStorageRoot <name or path>`), nil when
    /// storage opens the real library.
    public static func testLibrary(in arguments: [String]) -> String? {
        value("-NibStorageRoot", in: arguments)
    }
}
