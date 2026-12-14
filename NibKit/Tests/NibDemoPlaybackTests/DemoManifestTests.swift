import Foundation
@testable import NibDemoPlayback
import Testing

@Suite struct DemoManifestTests {
    /// The manifest shipped in the app. Absent on a branch that does not carry it yet.
    static let shipped = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "App/Onboarding/Demo/demo.json")
    static var hasShipped: Bool { FileManager.default.fileExists(atPath: shipped.path) }

    static func json(steps: String, schema: Int = 1, duration: Double = 10) -> Data {
        Data("""
        {"schema": \(schema), "status": "placeholder", "sourceAppVersion": null, "recordedOn": null,
         "video": {"file": "clip.mp4", "width": 1280, "height": 960, "footageHeight": 800,
                   "durationSeconds": \(duration), "posterTime": 0.5, "loops": true},
         "steps": [\(steps)],
         "cards": [{"id": "title", "captionKey": "k.title", "caption": "Title", "start": 0, "end": 1}],
         "notes": [{"key": "k.note", "text": "A note."}]}
        """.utf8)
    }

    static func step(_ n: Int, _ start: Double, _ end: Double, tap: Double? = nil) -> String {
        """
        {"id": "s\(n)", "number": \(n), "captionKey": "k.s\(n)", "caption": "Step \(n)", "text": "Do step \(n).",
         "start": \(start), "end": \(end), "tapAt": \(tap.map { String($0) } ?? "null")}
        """
    }

    @Test func decodesStepsNotesAndVideo() throws {
        let m = try DemoManifest.decode(Self.json(steps: [Self.step(1, 1, 4, tap: 2), Self.step(2, 4, 8)].joined(separator: ",")))
        #expect(m.steps.map(\.text) == ["Do step 1.", "Do step 2."])
        #expect(m.steps[1].tapAt == nil)
        #expect(m.notes.map(\.text) == ["A note."])
        #expect(m.isPlaceholder)
        #expect(abs(m.video.aspectRatio - 4.0 / 3.0) < 0.0001)
    }

    @Test func stepAtFollowsTheLoop() throws {
        let m = try DemoManifest.decode(Self.json(steps: [Self.step(1, 1, 4), Self.step(2, 4, 8)].joined(separator: ",")))
        #expect(m.step(at: 0.5) == nil) // title card
        #expect(m.step(at: 1)?.number == 1)
        #expect(m.step(at: 3.99)?.number == 1)
        #expect(m.step(at: 4)?.number == 2)
        #expect(m.step(at: 9) == nil) // end card
        #expect(m.step(at: 12)?.number == 1) // second loop
        #expect(m.step(at: .nan) == nil)
    }

    @Test func refusesBrokenManifests() {
        #expect(throws: DemoManifest.Problem.schema(2)) {
            try DemoManifest.decode(Self.json(steps: Self.step(1, 1, 4), schema: 2))
        }
        #expect(throws: DemoManifest.Problem.noSteps) { try DemoManifest.decode(Self.json(steps: "")) }
        // Numbered 2 first: the first step in the list is the wrong one.
        #expect(throws: DemoManifest.Problem.stepOrder("s2")) {
            try DemoManifest.decode(Self.json(steps: [Self.step(2, 1, 4), Self.step(1, 4, 8)].joined(separator: ",")))
        }
        #expect(throws: DemoManifest.Problem.stepOrder("s2")) {
            try DemoManifest.decode(Self.json(steps: [Self.step(1, 1, 5), Self.step(2, 4, 8)].joined(separator: ",")))
        }
        #expect(throws: DemoManifest.Problem.stepTimes("s1")) {
            try DemoManifest.decode(Self.json(steps: Self.step(1, 1, 12)))
        }
        #expect(throws: DemoManifest.Problem.stepTimes("s1")) {
            try DemoManifest.decode(Self.json(steps: Self.step(1, 1, 4, tap: 6)))
        }
        #expect(throws: DemoManifest.Problem.self) { try DemoManifest.decode(Data("not json".utf8)) }
    }

    /// The file the app ships passes the same checks, so a new recording that breaks it fails here, not on screen.
    @Test(.enabled(if: DemoManifestTests.hasShipped)) func shippedManifestIsValid() throws {
        let m = try DemoManifest.decode(Data(contentsOf: Self.shipped))
        #expect(!m.steps.isEmpty)
        #expect(m.steps.allSatisfy { !$0.text.isEmpty && !$0.caption.isEmpty })
        #expect(m.video.file.hasSuffix(".mp4") || m.video.file.hasSuffix(".mov"))
    }
}
