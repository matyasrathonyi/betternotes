#if DEBUG
import AVFoundation
import UIKit
import NibFormat
import NibStore
import NibInkFile

/// DEBUG launch arguments for UI checks and screenshot scenes:
/// - `-NibAudioSeed`: when a notebook opens without recordings, adds two: `Lecture` (linked to the
///   first page's ink, so Note Replay has something to replay) and `Recording 2` (a quiet tone).
/// - `-NibAudioSelect <i>`: loads row `i` of the Audio tab, paused at `-NibAudioAt <fraction>` (0.5).
/// - `-NibAudioRecord`: starts recording once the notebook is open (the microphone must be allowed).
/// - `-NibAudioReplayOff`: Note Replay off in the player.
@MainActor
enum AudioDebug {
    static func apply(to controller: AudioEditorController, session: NotebookSession) async {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-NibAudioReplayOff") { AudioPlayback.shared.replay = false }
        if args.contains("-NibAudioSeed"), let audio = controller.notebookAudio {
            let list = (try? await audio.load()) ?? AudioIndex()
            if list.recordings.isEmpty { await seed(audio, session: session) }
            await controller.reloadList()
        }
        if let i = args.firstIndex(of: "-NibAudioSelect"), i + 1 < args.count, let row = Int(args[i + 1]),
           let list = controller.listView, list.recordings.indices.contains(row) {
            var at = 0.5
            if let k = args.firstIndex(of: "-NibAudioAt"), k + 1 < args.count, let v = Double(args[k + 1]) { at = v }
            await controller.load(list.recordings[row], at: at, play: false)
        }
        if args.contains("-NibAudioRecord") { controller.startRecording() }
    }

    private static func seed(_ audio: NotebookAudio, session: NotebookSession) async {
        var dates: [Date] = []
        var pageMarks: [AudioPageMark] = []
        for i in 0..<min(2, session.pages.count) {
            guard let d = await session.loadedInk(i), !d.isEmpty else { continue }
            dates += d.dates
        }
        let first = dates.min() ?? Date().addingTimeInterval(-90)
        let last = max(dates.max() ?? first, first.addingTimeInterval(20))
        // The span covers the ink with a little before and after, spread to at least 90 s of audio.
        let length = min(600, max(90, last.timeIntervalSince(first) + 10))
        let start = first.timeIntervalSince1970 - 5
        if let p0 = session.pages.first?.id { pageMarks.append(AudioPageMark(t: 0, pageId: p0)) }
        if session.pages.count > 1 { pageMarks.append(AudioPageMark(t: (length * 0.7).rounded(), pageId: session.pages[1].id)) }
        let lecture = AudioRecording(title: "Lecture", createdAt: Date.nibNow().addingTimeInterval(-3600), duration: length,
                                     spans: [AudioSpan(start: start, offset: 0, duration: length)], pageMarks: pageMarks)
        let second = AudioRecording(title: "Recording 2", createdAt: Date.nibNow().addingTimeInterval(-600), duration: 42,
                                    spans: [AudioSpan(start: Date().timeIntervalSince1970 - 600, offset: 0, duration: 42)])
        for (r, seconds) in [(lecture, length), (second, 42.0)] {
            guard let data = await tone(seconds: seconds) else { continue }
            try? await audio.add(r, audio: data)
        }
    }

    /// A quiet tone as m4a (written as ADTS, then remuxed, the recorder's own path).
    static func tone(seconds: Double)  // S4w4: internal for KindRecordings' seed
        async -> Data? {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nib-audio-seed-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let adts = dir.appending(path: "seed.aac")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000]
        guard let file = try? AVAudioFile(forWriting: adts, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false),
              let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else { return nil }
        buffer.frameLength = 44_100
        for n in 0..<Int(seconds) {
            let p = buffer.floatChannelData![0]
            for i in 0..<44_100 { p[i] = sin(Float(n * 44_100 + i) * 0.03) * 0.05 }
            try? file.write(from: buffer)
        }
        file.close()
        let m4a = dir.appending(path: "seed.m4a")
        let ok = (try? await AudioFileInfo.remuxToM4A(adts, to: m4a)) != nil
        return ok ? try? Data(contentsOf: m4a) : try? Data(contentsOf: adts)
    }
}
#endif
