import Foundation

/// Finder's type-to-select for a library page on the Mac: letters typed in quick succession name an item, and the
/// selection moves to it. The typed text starts over after a pause (`pause`).
public struct TypeSelect: Sendable {
    /// Seconds between two letters after which the typed text starts over (Finder's is about one second).
    public static let pause: Double = 1.0

    public private(set) var typed = ""
    private var last: Double = -.infinity

    public init() {}

    /// Adds `text` typed at `time` (seconds) and returns the whole typed text so far.
    public mutating func add(_ text: String, at time: Double) -> String {
        if time - last > Self.pause { typed = "" }
        last = time
        typed += text
        return typed
    }

    /// Whether `text` is something to select by: letters, digits, punctuation or a space within a name, not control
    /// keys. A leading space is not (Space opens).
    public static func accepts(_ text: String, continuing: Bool) -> Bool {
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              !text.unicodeScalars.contains(where: { (0xF700...0xF8FF).contains($0.value) }) else { return false }
        return continuing || text != " "
    }

    /// The index in `titles` that `typed` names: the first title in name order that starts with it (case and accents
    /// ignored), else the first that sorts after it, else the last in name order. Nil for no titles or no text.
    public static func match(_ typed: String, in titles: [String]) -> Int? {
        guard !typed.isEmpty, !titles.isEmpty else { return nil }
        let order = titles.indices.sorted { titles[$0].localizedStandardCompare(titles[$1]) == .orderedAscending }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if let i = order.first(where: { titles[$0].range(of: typed, options: options.union(.anchored)) != nil }) {
            return i
        }
        if let i = order.first(where: { titles[$0].localizedStandardCompare(typed) != .orderedAscending }) { return i }
        return order.last
    }
}
