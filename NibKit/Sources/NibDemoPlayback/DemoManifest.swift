import Foundation

/// The guide video's manifest (`Demo/demo.json` in the app bundle, written when the video is recorded).
/// The guide screen's step list, its notes and the step highlighted while the video plays all come from this
/// file, so the words on screen and the captions in the video cannot drift apart. Step count and texts change
/// whenever the recording is redone: read `steps` as data, never by position.
public struct DemoManifest: Codable, Sendable, Equatable {
    /// The schema this reader understands.
    public static let supportedSchema = 1

    public struct Video: Codable, Sendable, Equatable {
        /// File name next to the manifest in the app bundle.
        public var file: String
        public var width: Int
        public var height: Int
        /// Height of the footage area; the caption band fills the rest of `height`.
        public var footageHeight: Int
        public var durationSeconds: Double
        /// The frame shown while the video is not playing (Reduce Motion, before the first frame).
        public var posterTime: Double
        public var loops: Bool

        /// Width over height of the whole picture (footage plus caption band), for an unpadded card.
        public var aspectRatio: Double { height > 0 ? Double(width) / Double(height) : 4.0 / 3.0 }
    }

    public struct Step: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        /// The number shown in the list (1 based).
        public var number: Int
        public var captionKey: String
        /// The short caption burned into the video.
        public var caption: String
        /// The sentence shown in the step list.
        public var text: String
        public var start: Double
        public var end: Double
        public var tapAt: Double?
    }

    /// Drawn title and end cards in the video (no step of their own in the list).
    public struct Card: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var captionKey: String
        public var caption: String
        public var start: Double
        public var end: Double
    }

    public struct Note: Codable, Sendable, Equatable {
        public var key: String
        public var text: String
    }

    public var schema: Int
    /// "placeholder" until the real recording of the backup steps is in.
    public var status: String
    public var sourceAppVersion: String?
    public var recordedOn: String?
    public var video: Video
    public var steps: [Step]
    public var cards: [Card]
    public var notes: [Note]

    public var isPlaceholder: Bool { status == "placeholder" }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        case schema(Int)
        case noSteps
        case badVideo
        case stepTimes(String)
        case stepOrder(String)

        public var description: String {
            switch self {
            case .unreadable(let why): "demo manifest unreadable: \(why)"
            case .schema(let n): "demo manifest schema \(n), this build reads \(DemoManifest.supportedSchema)"
            case .noSteps: "demo manifest has no steps"
            case .badVideo: "demo manifest video has no file, size or length"
            case .stepTimes(let id): "demo step \(id) starts after it ends or lies outside the video"
            case .stepOrder(let id): "demo step \(id) is out of order or numbered wrongly"
            }
        }
    }

    /// Decodes and checks the manifest: a known schema, at least one step, steps numbered 1, 2, 3 in time order
    /// and inside the video.
    public static func decode(_ data: Data) throws(Problem) -> DemoManifest {
        let manifest: DemoManifest
        do {
            manifest = try JSONDecoder().decode(DemoManifest.self, from: data)
        } catch {
            // The schema number alone, so a newer file says why it was refused.
            struct Head: Decodable { var schema: Int }
            if let head = try? JSONDecoder().decode(Head.self, from: data), head.schema != supportedSchema {
                throw .schema(head.schema)
            }
            throw .unreadable(String(describing: error))
        }
        try manifest.validate()
        return manifest
    }

    public func validate() throws(Problem) {
        guard schema == Self.supportedSchema else { throw .schema(schema) }
        guard !video.file.isEmpty, video.width > 0, video.height > 0, video.durationSeconds > 0 else { throw .badVideo }
        guard !steps.isEmpty else { throw .noSteps }
        var previousEnd = 0.0
        for (i, step) in steps.enumerated() {
            guard step.number == i + 1, step.start >= previousEnd - 0.001 else { throw .stepOrder(step.id) }
            guard step.start < step.end, step.start >= 0, step.end <= video.durationSeconds + 0.001 else {
                throw .stepTimes(step.id)
            }
            if let tap = step.tapAt, tap < step.start || tap > step.end { throw .stepTimes(step.id) }
            previousEnd = step.end
        }
    }

    /// The step on screen at `time` seconds into the (looping) video; nil on the title and end cards.
    public func step(at time: Double) -> Step? {
        guard video.durationSeconds > 0, time.isFinite else { return nil }
        var t = time.truncatingRemainder(dividingBy: video.durationSeconds)
        if t < 0 { t += video.durationSeconds }
        return steps.first { t >= $0.start && t < $0.end }
    }
}
