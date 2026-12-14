import Foundation

extension EngineTool {
    /// Short names (`-NibInkReplayTool`, logs).
    public var shortName: String {
        switch self {
        case .ballPen: "ball"
        case .fountainPen: "fountain"
        case .brushPen: "brush"
        case .highlighter: "highlighter"
        case .pencil: "pencil"
        }
    }

    public init?(shortName: String) {
        let n = shortName.trimmingCharacters(in: .whitespaces).lowercased()
        guard let t = EngineTool.allCases.first(where: { $0.shortName == n }) else { return nil }
        self = t
    }
}
