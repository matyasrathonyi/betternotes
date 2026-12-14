import Foundation

/// Text size in typed kinds: one model on every platform, a zoom
/// level over a base size. The effective size of any font or space in the editor is its size at the base times
/// `scale(baseRatio:level:)`. The base is the system text size (Dynamic Type body) on the iPad and the iPhone, and the
/// Mac's own (fixed metrics for Markdown notes, the document's sizes for Documents).
///
/// The level is a view preference of this device, one per kind (UserDefaults), never stored in a file or synced.
/// Levels go in half steps of 1.2x from -2.5 (0.634) to +3 (1.728). The Mac's Markdown zoom (View > Zoom In and
/// Zoom Out) is this model's Markdown level and keeps its key, so nothing changes there for the user.
public enum TypedTextSize {
    public enum Kind: String, CaseIterable, Sendable {
        case markdown, document, hybrid
    }

    public enum Change: Sendable {
        case bigger, smaller, actualSize
    }

    public static let range: ClosedRange<Double> = -2.5...3
    public static let stepSize = 0.5
    /// What one level multiplies sizes by.
    public static let ratio = 1.2
    /// The Dynamic Type body size at the system's default text size (Large), on the iPad and the iPhone.
    public static let standardBody = 17.0

    /// Where a kind's level is kept (`UserDefaults.standard`). Markdown keeps the Mac zoom's key.
    public static func defaultsKey(_ kind: Kind) -> String {
        switch kind {
        case .markdown: "NibMarkdownZoomLevel"
        case .document: "NibDocumentTextSizeLevel"
        case .hybrid: "NibHybridTextSizeLevel"
        }
    }

    /// A stored level, on a half step and inside the range (0, the default, when there is none).
    public static func level(stored: Double) -> Double {
        guard stored.isFinite else { return 0 }
        return min(max((stored / stepSize).rounded() * stepSize, range.lowerBound), range.upperBound)
    }

    /// What a level multiplies the base by.
    public static func factor(_ level: Double) -> Double { pow(ratio, self.level(stored: level)) }

    /// The level after `change`, or nil when it changes nothing (the largest made bigger, the default reset).
    public static func level(after change: Change, from level: Double) -> Double? {
        let now = self.level(stored: level)
        let next: Double
        switch change {
        case .bigger: next = now + stepSize
        case .smaller: next = now - stepSize
        case .actualSize: next = 0
        }
        let clamped = min(max(next, range.lowerBound), range.upperBound)
        return clamped == now ? nil : clamped
    }

    public static func canChange(_ change: Change, from level: Double) -> Bool {
        self.level(after: change, from: level) != nil
    }

    /// The system text size as a ratio to the default: Dynamic Type's body size over 17 pt (1 for a size that is not a
    /// real one, and on the Mac, which passes 17).
    public static func baseRatio(dynamicTypeBody: Double) -> Double {
        guard dynamicTypeBody.isFinite, dynamicTypeBody > 0 else { return 1 }
        return dynamicTypeBody / standardBody
    }

    /// The scale every size in the editor is laid out at: the base ratio times the level's factor.
    public static func scale(baseRatio: Double, level: Double) -> Double {
        let base = baseRatio.isFinite && baseRatio > 0 ? baseRatio : 1
        return base * factor(level)
    }

    /// The level as a percentage for a control's label ("100%"), whole numbers.
    public static func percent(_ level: Double) -> Int { Int((factor(level) * 100).rounded()) }

    /// Every level from the smallest to the largest, for a picker.
    public static var levels: [Double] {
        stride(from: range.lowerBound, through: range.upperBound, by: stepSize).map { $0 }
    }
}
