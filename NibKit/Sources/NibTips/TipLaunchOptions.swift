import Foundation

/// The tip launch arguments:
/// - `-NibTips off`: no tips this launch (the Settings switch is not changed).
/// - `-NibTips on`: tips as usual, also under UI tests.
/// - `-NibTips reset`: forget every shown and learned tip at launch, then as usual.
/// - `-NibTips all`: lift the session and day limits (never twice still holds; `reset,all` for a fresh run).
///   Values combine with commas: `-NibTips reset,all`.
/// - `-NibTip <id>`: show that tip at once at its anchor (screenshots, UI tests); see `TipCenter.forced`.
public struct TipLaunchOptions: Equatable, Sendable {
    public var off = false
    /// `on` or `all` or `reset` was passed: tips show even under UI tests.
    public var explicitlyOn = false
    public var reset = false
    public var noLimits = false
    public var forced: TipID?
    /// The launch looks like a UI test run (see `uiTestMarkers`): tips stay off unless `-NibTips` turns them on or a
    /// tip is forced.
    public var underUITests = false

    public init() {}

    /// Launch arguments that only UI tests and test harnesses pass. A UI test that wants tips passes `-NibTips on`
    /// (or `-NibTip <id>` for one).
    public static let uiTestMarkers: Set<String> = [
        "-NibTestHooks", "-NibStorageRoot", "-NibSeedLibrary", "-NibAnyInput", "-NibCoaches",
    ]

    public init(arguments: [String]) {
        for (i, arg) in arguments.enumerated() {
            let value = i + 1 < arguments.count ? arguments[i + 1] : nil
            switch arg {
            case "-NibTips":
                for part in (value ?? "").split(separator: ",") {
                    switch part.trimmingCharacters(in: .whitespaces) {
                    case "off": off = true
                    case "on": explicitlyOn = true
                    case "reset": reset = true; explicitlyOn = true
                    case "all": noLimits = true; explicitlyOn = true
                    default: break
                    }
                }
            case "-NibTip":
                forced = value.flatMap(TipID.init(rawValue:))
            default:
                if Self.uiTestMarkers.contains(arg) { underUITests = true }
            }
        }
    }

    /// Tips may show at all this launch (forced ones aside).
    public var allowsTips: Bool { !off && (explicitlyOn || !underUITests) }
}
