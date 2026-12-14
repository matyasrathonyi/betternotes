import AVFoundation
import Foundation
import NibFormat
import Testing
@testable import NibStore

// Audio (FORMAT.md section 12): package round trip, recovery rules, lock encryption and
// finishing a recording that was interrupted mid-write.

private let marker = "AUDIO-PLAINTEXT-MARKER-51c2"

/// Writes `seconds` of a quiet tone as AAC in ADTS frames. With `crash`, returns a copy of the bytes
/// taken while the writer was still open (as if the app was killed), cut mid-frame.
private func makeADTS(at url: URL, seconds: Double, crash: Bool = false) throws -> URL {
    try? FileManager.default.removeItem(at: url)
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                   AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let chunk: AVAudioFrameCount = 4_410
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk)!
    buffer.frameLength = chunk
    for n in 0..<Int(seconds * 10) {
        let p = buffer.floatChannelData![0]
        for i in 0..<Int(chunk) { p[i] = sin(Float(n * Int(chunk) + i) * 0.05) * 0.2 }
        try file.write(from: buffer)
    }
    if crash {
        var bytes = try Data(contentsOf: url)
        bytes = bytes.prefix(bytes.count - 37) // the last frame is cut
        let killed = url.deletingLastPathComponent().appending(path: "killed-" + url.lastPathComponent)
        try bytes.write(to: killed)
        file.close()
        return killed
    }
    file.close()
    return url
}

private func m4aData(_ lib: TempLibrary, seconds: Double) async throws -> Data {
    let adts = try makeADTS(at: lib.base.appending(path: "src-\(UUID().uuidString).aac"), seconds: seconds)
    let out = lib.base.appending(path: "out-\(UUID().uuidString).m4a")
    try await AudioFileInfo.remuxToM4A(adts, to: out)
    return try Data(contentsOf: out)
}

private func newNotebook(_ lib: TempLibrary, title: String = "Audio") async throws -> (URL, PageID) {
    let pkg = try await NotebookPackage.create(in: lib.root.documents, title: title, root: lib.root)
    let page = await pkg.manifest.pages[0].id
    try await pkg.close()
    return (await pkg.url, page)
}

@Suite(.serialized) struct AudioStoreTests {
    @Test func addLoadRenameDeleteRoundTrip() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, page) = try await newNotebook(lib)
        let audio = NotebookAudio(url: url)
        #expect(try await audio.load().recordings.isEmpty)
        let data = try await m4aData(lib, seconds: 2)
        let rec = AudioRecording(title: "Recording 1", createdAt: Date.nibNow(), duration: 2,
                                 spans: [AudioSpan(start: 1000, offset: 0, duration: 2)],
                                 pageMarks: [AudioPageMark(t: 0, pageId: page)])
        try await audio.add(rec, audio: data)

        // A second reader sees the same list and bytes.
        let other = NotebookAudio(url: url)
        let loaded = try await other.load()
        #expect(loaded.recordings.count == 1)
        #expect(loaded.recordings[0].pageMarks == rec.pageMarks)
        #expect(loaded.recordings[0].sha256 == PageChecksum.sha256(data))
        #expect(try await other.audioData(rec.id) == data)
        #expect(AudioFileInfo.duration(of: data).map { abs($0 - 2) < 0.1 } == true)

        try await audio.rename(rec.id, to: "  Lecture  ")
        #expect(try await NotebookAudio(url: url).load().recordings[0].title == "Lecture")
        // The previous list is kept next to it.
        #expect(FileManager.default.fileExists(atPath: url.appending(path: AudioIndex.previousFileName).path))

        // Export Audio: a plain m4a named after the title.
        let exported = try await audio.exportFile(rec.id, to: lib.base.appending(path: "export"))
        #expect(exported.lastPathComponent == "Lecture.m4a")
        #expect(try Data(contentsOf: exported) == data)

        try await audio.delete(rec.id)
        #expect(try await NotebookAudio(url: url).load().recordings.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.appending(path: rec.file).path))
        #expect(FileManager.default.fileExists(atPath: url.appending(path: "removed/audio/\(rec.id).m4a").path))

        // The notebook itself still opens and is unchanged in shape.
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages.count == 1)
        try await reopened.close()
    }

    @Test func oldNotebookWithoutAudioOpensUnchanged() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, _) = try await newNotebook(lib)
        let before = try DocumentLock.listing(url).files
        let list = try await NotebookAudio(url: url).load()
        #expect(list.recordings.isEmpty)
        #expect(try DocumentLock.listing(url).files == before) // reading writes nothing
    }

    @Test func orphanFileIsRecoveredAndInterruptedDeleteFinished() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, _) = try await newNotebook(lib)
        let data = try await m4aData(lib, seconds: 1)
        let fm = FileManager.default
        try fm.createDirectory(at: url.appending(path: "audio"), withIntermediateDirectories: true)
        // Rule 3: the file was written, the list was not.
        try data.write(to: url.appending(path: "audio/ORPHAN.m4a"))
        // Rule 4: listed, but its file already moved to removed/audio.
        let gone = AudioRecording(id: "GONE", title: "Deleted", createdAt: Date.nibNow(), duration: 1, spans: [])
        try NibJSON.encode(AudioIndex(recordings: [gone])).write(to: url.appending(path: AudioIndex.fileName))
        try fm.createDirectory(at: url.appending(path: "removed/audio"), withIntermediateDirectories: true)
        try data.write(to: url.appending(path: "removed/audio/GONE.m4a"))

        let list = try await NotebookAudio(url: url).load()
        #expect(list.recordings.map(\.id) == ["ORPHAN"])
        #expect(list.recordings[0].title == "Recovered Recording")
        #expect(abs(list.recordings[0].duration - 1) < 0.1)
    }

    @Test func concurrentWritersMerge() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, _) = try await newNotebook(lib)
        let data = try await m4aData(lib, seconds: 1)
        let a = NotebookAudio(url: url), b = NotebookAudio(url: url)
        try await a.load()
        try await b.load()
        try await a.add(AudioRecording(id: "A", title: "Recording 1", createdAt: Date(timeIntervalSince1970: 1), duration: 1, spans: []), audio: data)
        try await b.add(AudioRecording(id: "B", title: "Recording 1", createdAt: Date(timeIntervalSince1970: 2), duration: 1, spans: []), audio: data)
        let list = try await NotebookAudio(url: url).load()
        #expect(list.recordings.map(\.id) == ["A", "B"])
    }

    @Test func lockedNotebookSealsRecordings() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, _) = try await newNotebook(lib, title: "Locked audio")
        var data = try await m4aData(lib, seconds: 1)
        data.append(Data(marker.utf8)) // a marker to look for in the sealed bytes (players ignore trailing bytes)
        let audio = NotebookAudio(url: url)
        try await audio.add(AudioRecording(id: "BEFORE", title: "Before lock \(marker)", createdAt: Date.nibNow(),
                                           duration: 1, spans: []), audio: data)

        let setUp = try DocumentLock.setUp(password: "test-password-1", hint: nil, useBiometrics: false,
                                           store: MemoryLockStore(), iterations: 1_000)
        let info = try await DocumentLock.lock(url, libraryKey: setUp.libraryKey, master: setUp.master)
        // Unlocked (key in memory): a recording added now is sealed on disk too.
        let unlocked = NotebookAudio(url: url)
        try await unlocked.add(AudioRecording(id: "AFTER", title: "After lock \(marker)", createdAt: Date.nibNow(),
                                              duration: 1, spans: []), audio: data)
        for rel in try DocumentLock.listing(url).files where rel.hasPrefix("audio/") {
            let bytes = try Data(contentsOf: url.appending(path: rel))
            #expect(PackageLock.isSealed(bytes), "\(rel) is not sealed")
            #expect(bytes.range(of: Data(marker.utf8)) == nil, "\(rel) leaks plaintext")
        }
        let both = try await NotebookAudio(url: url).load()
        #expect(Set(both.recordings.map(\.id)) == ["BEFORE", "AFTER"])
        #expect(try await NotebookAudio(url: url).load().recordings.count == 2)
        let reader = NotebookAudio(url: url)
        try await reader.load()
        #expect(try await reader.audioData("BEFORE") == data)

        // Locked again (key gone): nothing can be read or written.
        PackageKeyRing.shared.remove(info.lockID)
        await #expect(throws: PackageLockError.locked) { try await NotebookAudio(url: url).load() }
        await #expect(throws: (any Error).self) {
            try await unlocked.add(AudioRecording(id: "NO", title: "x", createdAt: Date(), duration: 1, spans: []), audio: data)
        }
        #expect(!FileManager.default.fileExists(atPath: url.appending(path: "audio/NO.m4a").path))
    }

    @Test func interruptedRecordingIsFinishedOnNextOpen() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, page) = try await newNotebook(lib)
        let support = lib.base.appending(path: "Support")
        let state = RecordingStaging.State(notebookID: "NB", packagePath: url.path, title: "Recording 1",
                                           spans: [AudioSpan(start: 1000, offset: 0, duration: 60)], // the app thought 60 s
                                           pageMarks: [AudioPageMark(t: 0, pageId: page), AudioPageMark(t: 50, pageId: PageID("LATE"))])
        let folder = try RecordingStaging.create(state, support: support)
        // The app was killed after about 3 s: an ADTS file cut mid-frame, never closed.
        let killed = try makeADTS(at: lib.base.appending(path: "rec.aac"), seconds: 3, crash: true)
        try FileManager.default.moveItem(at: killed, to: folder.appending(path: RecordingStaging.audioName))

        let staged = RecordingStaging.list(support: support)
        #expect(staged.count == 1 && staged[0].state == state)
        let outcome = try await RecordingStaging.finish(staged[0], into: NotebookAudio(url: url))
        guard case .saved(let rec) = outcome else { Issue.record("not saved"); return }
        #expect(abs(rec.duration - 3) < 0.15)
        #expect(rec.spans.count == 1 && abs(rec.spans[0].duration - rec.duration) < 0.001) // cut to the file
        #expect(rec.pageMarks.map(\.pageId) == [page])
        #expect(rec.file == "audio/\(state.id).m4a")
        #expect(RecordingStaging.list(support: support).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        let list = try await NotebookAudio(url: url).load()
        #expect(list.recordings.map(\.id) == [state.id])
        let reader = NotebookAudio(url: url)
        try await reader.load()
        let bytes = try await reader.audioData(state.id)
        #expect(AudioFileInfo.duration(of: bytes).map { abs($0 - 3) < 0.15 } == true)
    }

    @Test func emptyStagedRecordingIsDropped() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, _) = try await newNotebook(lib)
        let support = lib.base.appending(path: "Support")
        let folder = try RecordingStaging.create(RecordingStaging.State(notebookID: "NB", packagePath: url.path, title: "R"),
                                                 support: support)
        let item = RecordingStaging.list(support: support)[0]
        #expect(try await RecordingStaging.finish(item, into: NotebookAudio(url: url)) == .empty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try await NotebookAudio(url: url).load().recordings.isEmpty)
    }

    @Test func lockedAndNotUnlockedKeepsTheStagedRecording() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let (url, _) = try await newNotebook(lib)
        let setUp = try DocumentLock.setUp(password: "test-password-1", hint: nil, useBiometrics: false,
                                           store: MemoryLockStore(), iterations: 1_000)
        let info = try await DocumentLock.lock(url, libraryKey: setUp.libraryKey, master: setUp.master)
        PackageKeyRing.shared.remove(info.lockID)
        let support = lib.base.appending(path: "Support")
        let folder = try RecordingStaging.create(RecordingStaging.State(notebookID: "NB", packagePath: url.path, title: "R",
                                                                        spans: [AudioSpan(start: 1, offset: 0, duration: 2)]),
                                                 support: support)
        let adts = try makeADTS(at: lib.base.appending(path: "x.aac"), seconds: 2)
        try FileManager.default.moveItem(at: adts, to: folder.appending(path: RecordingStaging.audioName))
        let item = RecordingStaging.list(support: support)[0]
        await #expect(throws: (any Error).self) { try await RecordingStaging.finish(item, into: NotebookAudio(url: url)) }
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: RecordingStaging.audioName).path))
    }
}
