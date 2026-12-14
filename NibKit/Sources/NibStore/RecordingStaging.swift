import Foundation
import NibFormat

/// Recordings in progress (FORMAT.md section 12, "Recordings in progress"). The recorder
/// appends AAC in ADTS frames to `Recording/<id>/audio.aac` outside the package, and keeps
/// `recording.json` up to date. If the app stops mid-recording, every complete frame is playable;
/// `finish` turns what is there into a recording of the notebook, now or on the next open.
public enum RecordingStaging {
    public static let audioName = "audio.aac"
    public static let stateName = "recording.json"

    /// What `recording.json` holds.
    public struct State: Codable, Sendable, Equatable {
        public var id: String
        public var notebookID: String
        /// Absolute path of the package when recording started (the package may move later).
        public var packagePath: String
        public var title: String
        public var createdAt: Date
        public var spans: [AudioSpan]
        public var pageMarks: [AudioPageMark]
        /// True while audio is being appended (cleared by Stop before finishing).
        public var isOpen: Bool

        public init(id: String = UUID().uuidString, notebookID: String, packagePath: String, title: String,
                    createdAt: Date = .nibNow(), spans: [AudioSpan] = [], pageMarks: [AudioPageMark] = [], isOpen: Bool = true) {
            self.id = id
            self.notebookID = notebookID
            self.packagePath = packagePath
            self.title = title
            self.createdAt = createdAt
            self.spans = spans
            self.pageMarks = pageMarks
            self.isOpen = isOpen
        }

        /// The recording this state describes, with `duration` seconds of audio.
        public func recording(duration: Double, file: String) -> AudioRecording {
            var r = AudioRecording(id: id, title: title, file: file, createdAt: createdAt,
                                   duration: duration, spans: spans, pageMarks: pageMarks)
            r.clampSpans(to: duration)
            return r
        }
    }

    /// One staged recording on disk.
    public struct Item: Sendable {
        public var folder: URL
        public var state: State
        public var audioURL: URL { folder.appending(path: RecordingStaging.audioName) }

        public init(folder: URL, state: State) {
            self.folder = folder
            self.state = state
        }
    }

    /// `<support>/Recording/`.
    public static func root(support: URL) -> URL {
        support.appending(path: "Recording", directoryHint: .isDirectory)
    }

    /// Makes the folder of a new recording, protected so recording continues with the screen locked
    /// (`completeUnlessOpen`) and excluded from backups. Returns the folder.
    public static func create(_ state: State, support: URL) throws -> URL {
        let fm = FileManager.default
        let folder = root(support: support).appending(path: state.id, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: folder.path)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var f = folder
        try? f.setResourceValues(values)
        try save(state, in: folder)
        return folder
    }

    /// Rewrites `recording.json` atomically.
    public static func save(_ state: State, in folder: URL) throws {
        let data = try NibJSON.encode(state)
        try data.write(to: folder.appending(path: stateName), options: .atomic)
    }

    /// Every staged recording (an unreadable state file is skipped and left alone).
    public static func list(support: URL) -> [Item] {
        let fm = FileManager.default
        let base = root(support: support)
        guard let names = try? fm.contentsOfDirectory(atPath: base.path) else { return [] }
        return names.sorted().compactMap { name in
            let folder = base.appending(path: name, directoryHint: .isDirectory)
            guard let data = try? Data(contentsOf: folder.appending(path: stateName)),
                  let state = try? NibJSON.decode(State.self, from: data) else { return nil }
            return Item(folder: folder, state: state)
        }
    }

    /// Outcome of `finish`.
    public enum Outcome: Sendable, Equatable {
        /// Saved into the notebook.
        case saved(AudioRecording)
        /// No audio was written (Record then Stop at once, or the app stopped before the first frame): removed.
        case empty
    }

    /// Turns a staged recording into a recording of the notebook at `package` (FORMAT.md section 12,
    /// "Finishing"): remux ADTS to m4a without re-encoding, read the duration, cut the spans to it,
    /// add it to the package (sealed when the notebook is locked), then remove the staging folder.
    /// Throws (and keeps the folder) when the notebook cannot be written now (locked, missing, full).
    public static func finish(_ item: Item, into audio: NotebookAudio) async throws -> Outcome {
        let fm = FileManager.default
        let source = item.audioURL
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, let rawDuration = AudioFileInfo.duration(at: source), rawDuration > 0 else {
            try? fm.removeItem(at: item.folder)
            return .empty
        }
        let m4a = item.folder.appending(path: "audio.m4a")
        var data: Data
        var file = AudioIndex.filePath(item.state.id)
        var duration = rawDuration
        do {
            try await AudioFileInfo.remuxToM4A(source, to: m4a)
            data = try Data(contentsOf: m4a)
            duration = AudioFileInfo.duration(at: m4a) ?? rawDuration
        } catch {
            data = try Data(contentsOf: source)
            file = AudioIndex.filePath(item.state.id, ext: "aac")
        }
        let recording = item.state.recording(duration: duration, file: file)
        try await audio.add(recording, audio: data)
        try? fm.removeItem(at: item.folder)
        return .saved(recording)
    }
}
