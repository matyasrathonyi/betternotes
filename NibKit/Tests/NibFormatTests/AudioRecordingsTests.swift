import Foundation
import Testing
@testable import NibFormat

// Audio: the FORMAT.md section 12 model and the stroke-to-time mapping.

@Suite struct AudioRecordingsTests {
    private func sample() -> AudioRecording {
        AudioRecording(id: "R1", title: "Recording 1", createdAt: Date(timeIntervalSince1970: 1_794_046_500),
                       duration: 30,
                       spans: [AudioSpan(start: 1000, offset: 0, duration: 10),
                               AudioSpan(start: 1100, offset: 10, duration: 20)],
                       pageMarks: [AudioPageMark(t: 0, pageId: PageID("P1")), AudioPageMark(t: 12, pageId: PageID("P2"))])
    }

    @Test func roundTripKeepsUnknownFields() throws {
        let json = """
        {"format":"nib.audio","formatVersion":0,"minReaderFormatVersion":0,"future":{"a":1},
         "recordings":[{"id":"R1","title":"Lecture","file":"audio/R1.m4a","createdAt":"2026-11-07T10:15:00Z",
           "duration":12.5,"spans":[{"start":1794046500.125,"offset":0,"duration":12.5,"gain":2}],
           "pageMarks":[{"t":0,"pageId":"P1"}],"transcript":"kept"}]}
        """
        let index = try NibJSON.decode(AudioIndex.self, from: Data(json.utf8))
        #expect(index.access == .readWrite)
        #expect(index.recordings.count == 1)
        let r = index.recordings[0]
        #expect(r.title == "Lecture" && r.duration == 12.5 && r.spans[0].start == 1794046500.125)
        #expect(r.extra["transcript"] == .string("kept"))
        let again = try NibJSON.decode(AudioIndex.self, from: try NibJSON.encode(index))
        #expect(again == index)
        #expect(again.extra["future"] != nil)
        #expect(again.recordings[0].spans[0].extra["gain"] != nil)
    }

    @Test func newerReaderVersionIsReadOnly() throws {
        let json = #"{"format":"nib.audio","formatVersion":3,"minReaderFormatVersion":2,"recordings":[]}"#
        let index = try NibJSON.decode(AudioIndex.self, from: Data(json.utf8))
        #expect(index.access.isReadOnly)
    }

    @Test func strokeTimesMapThroughSpansAndPauses() {
        let r = sample()
        #expect(r.audioTime(forUnix: 999) == nil)           // before recording: not linked
        #expect(r.audioTime(forUnix: 1000) == 0)
        #expect(r.audioTime(forUnix: 1004.5) == 4.5)
        #expect(r.audioTime(forUnix: 1050) == 10)           // paused: appears where recording resumed
        #expect(r.audioTime(forUnix: 1105) == 15)
        #expect(r.audioTime(forUnix: 1120) == 30)
        #expect(r.audioTime(forUnix: 1121) == nil)          // after recording: not linked
        #expect(r.unixTime(atAudio: 15) == 1105)
        #expect(r.page(atAudio: 5) == PageID("P1"))
        #expect(r.page(atAudio: 20) == PageID("P2"))
    }

    @Test func clampCutsSpansToTheFile() {
        var r = sample()
        r.clampSpans(to: 14)
        #expect(r.duration == 14)
        #expect(r.spans.count == 2 && r.spans[1].duration == 4)
        r.clampSpans(to: 8)
        #expect(r.spans.count == 1 && r.spans[0].duration == 8)
        #expect(r.pageMarks.map(\.pageId) == [PageID("P1")])
    }

    @Test func mergeUnionsRenamesAndDeletes() {
        let a = AudioRecording(id: "A", title: "Recording 1", createdAt: Date(timeIntervalSince1970: 1), duration: 1, spans: [])
        let b = AudioRecording(id: "B", title: "Recording 2", createdAt: Date(timeIntervalSince1970: 2), duration: 1, spans: [])
        let c = AudioRecording(id: "C", title: "Other device", createdAt: Date(timeIntervalSince1970: 3), duration: 1, spans: [])
        var renamedA = a
        renamedA.title = "Biology"
        let ours = AudioIndex(recordings: [renamedA, b])
        var theirsB = b
        theirsB.title = "Their title"
        let theirs = AudioIndex(recordings: [a, theirsB, c])
        let merged = AudioIndex.merged(ours: ours, theirs: theirs, renamed: ["A"], deleted: [])
        #expect(merged.recordings.map(\.id) == ["A", "B", "C"])
        #expect(merged.recordings[0].title == "Biology")      // our rename wins
        #expect(merged.recordings[1].title == "Their title")  // untouched here: theirs
        let afterDelete = AudioIndex.merged(ours: AudioIndex(recordings: [b]), theirs: theirs, renamed: [], deleted: ["A"])
        #expect(afterDelete.recordings.map(\.id) == ["B", "C"])
    }

    @Test func nextTitleCountsUp() {
        var index = AudioIndex()
        #expect(index.nextTitle() == "Recording 1")
        index.recordings = [AudioRecording(title: "Recording 4", createdAt: Date(), duration: 0, spans: []),
                            AudioRecording(title: "Lecture", createdAt: Date(), duration: 0, spans: [])]
        #expect(index.nextTitle() == "Recording 5")
        // A renamed first clip does not give its number away.
        index.recordings = [AudioRecording(title: "Lecture", createdAt: Date(), duration: 0, spans: [])]
        #expect(index.nextTitle() == "Recording 2")
    }
}
