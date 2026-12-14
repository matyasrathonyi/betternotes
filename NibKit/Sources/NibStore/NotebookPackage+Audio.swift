import AVFoundation
import Foundation
import NibFormat

/// The audio recordings of one notebook package (FORMAT.md section 12). Separate from
/// `NotebookPackage` because recordings have their own file and rules: the list is
/// `audio/recordings.json`, files are `audio/<id>.m4a`, deletes move to `removed/audio/`. Every read
/// and write goes through `PackageFiles` and `PackageIO.writeFile`, so a locked notebook's
/// recordings are sealed like the rest of the package.
public actor NotebookAudio {
    public private(set) var url: URL
    private let io: PackageIO
    /// Hash of `recordings.json` as last read or written (nil: the file did not exist).
    private var seenHash: String?
    private var didRead = false
    private(set) public var index = AudioIndex()
    /// This session's edits, for the merge of writing rule 2.
    private var renamed = Set<String>()
    private var deleted = Set<String>()

    public init(url: URL, io: PackageIO = PackageIO(label: "nib.audio")) {
        self.url = url
        self.io = io
    }

    /// The package moved (rename, folder move): later reads and writes use the new place.
    public func moved(to url: URL) { self.url = url }

    private var listURL: URL { url.appending(path: AudioIndex.fileName) }
    private var prevURL: URL { url.appending(path: AudioIndex.previousFileName) }
    private var folderURL: URL { url.appending(path: AudioIndex.folder, directoryHint: .isDirectory) }
    private var removedURL: URL { url.appending(path: AudioIndex.removedFolder, directoryHint: .isDirectory) }

    // MARK: Reading

    /// Reads the list (falling back to `recordings.prev.json`), drops entries whose file was being
    /// deleted, and lists audio files no entry names as `Recovered Recording` (writing rules 1, 3, 4).
    @discardableResult
    public func load() async throws -> AudioIndex {
        let pkg = url
        let read = try await io.read(pkg) { u -> (Data?, Data?, [String], [String]) in
            try PackageFiles.checkReadable(u.appending(path: NibFormat.manifestFileName))
            // No list or recording is read or written through a symlink (`KindFiles.refuseSymlinks`).
            try KindFiles.refuseSymlinks(in: u)
            let fm = FileManager.default
            func data(_ rel: String) -> Data? {
                let f = u.appending(path: rel)
                guard fm.fileExists(atPath: f.path), let d = try? PackageFiles.read(f), !d.isEmpty else { return nil }
                return d
            }
            func names(_ rel: String) -> [String] {
                (try? fm.contentsOfDirectory(atPath: u.appending(path: rel).path)) ?? []
            }
            return (data(AudioIndex.fileName), data(AudioIndex.previousFileName),
                    names(AudioIndex.folder), names(AudioIndex.removedFolder))
        }
        let (current, previous, files, removed) = read
        var list: AudioIndex
        if let current, let decoded = try? NibJSON.decode(AudioIndex.self, from: current) {
            list = decoded
        } else if let previous, let decoded = try? NibJSON.decode(AudioIndex.self, from: previous) {
            list = decoded
        } else {
            list = AudioIndex()
        }
        seenHash = current.map(sha256Hex)
        didRead = true

        // Rule 4: the file is in removed/audio and not in audio/: the delete was interrupted.
        let present = Set(files.map(Self.visibleName))
        let gone = Set(removed.map(Self.visibleName))
        list.recordings.removeAll { r in
            let name = (r.file as NSString).lastPathComponent
            return gone.contains(name) && !present.contains(name)
        }
        // Rule 3: files nobody lists are recordings added when the writer stopped.
        let listed = Set(list.recordings.map { ($0.file as NSString).lastPathComponent })
        var recovered: [AudioRecording] = []
        for name in present.sorted() where !listed.contains(name) {
            let ext = (name as NSString).pathExtension.lowercased()
            guard AudioIndex.audioExtensions.contains(ext) else { continue }
            let id = (name as NSString).deletingPathExtension
            let duration = (try? await audioData(file: "\(AudioIndex.folder)/\(name)")).flatMap(AudioFileInfo.duration(of:)) ?? 0
            recovered.append(AudioRecording(id: id, title: "Recovered Recording", file: "\(AudioIndex.folder)/\(name)",
                                            createdAt: Date.nibNow(), duration: duration, spans: []))
        }
        list.recordings.append(contentsOf: recovered)
        index = list
        return list
    }

    /// iCloud placeholders `.<name>.icloud` count as the file `<name>` (section 1).
    private static func visibleName(_ name: String) -> String {
        if name.hasPrefix("."), name.hasSuffix(".icloud") { return String(name.dropFirst().dropLast(".icloud".count)) }
        return name
    }

    /// The plain bytes of a recording (opened from its envelope in a locked notebook; downloads an
    /// iCloud placeholder first). Played from memory, never written out in plain.
    public func audioData(_ id: String) async throws -> Data {
        guard let r = index.recording(id) else { throw StoreError.notDownloaded(id) }
        return try await audioData(file: r.file)
    }

    private func audioData(file: String) async throws -> Data {
        let f = try containedFile(file, in: url)
        return try await io.read(f) { u in try PackageFiles.read(u) }
    }

    // MARK: Writing

    /// Adds a finished recording: audio file first, then the list (rule 3).
    public func add(_ recording: AudioRecording, audio: Data) async throws {
        if !didRead { try await load() }
        guard index.access == .readWrite else { throw StoreError.readOnly(nil) }
        var rec = recording
        rec.sha256 = sha256Hex(audio)
        let target = try containedFile(rec.file, in: url)
        try FreeSpace.check(Int64(audio.count), at: url)
        let pkg = url
        try await io.write(target, options: .forReplacing) { [io] u in
            guard FileManager.default.fileExists(atPath: pkg.path) else { throw StoreError.packageMissing(pkg.lastPathComponent) }
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try io.writeFile(audio, to: u)
        }
        index.recordings.removeAll { $0.id == rec.id }
        index.recordings.append(rec)
        try await writeList()
    }

    public func rename(_ id: String, to title: String) async throws {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = index.recordings.firstIndex(where: { $0.id == id }) else { return }
        index.recordings[i].title = t
        renamed.insert(id)
        try await writeList()
    }

    /// Rule 4: the list without it first, then the file moves to `removed/audio/`.
    public func delete(_ id: String) async throws {
        guard let r = index.recording(id) else { return }
        index.recordings.removeAll { $0.id == id }
        deleted.insert(id)
        try await writeList()
        // A file path that leads out of the package (a hand-made list) is never moved; the recording still goes.
        guard let src = ContainedPath.url(r.file, in: url) else { return }
        let name = (r.file as NSString).lastPathComponent
        guard ContainedPath.isInside(removedURL, url) else { return }
        var dst = removedURL.appending(path: name)
        if FileManager.default.fileExists(atPath: dst.path) {
            dst = removedURL.appending(path: "\((name as NSString).deletingPathExtension)-\(randomHex8()).\((name as NSString).pathExtension)")
        }
        if FileManager.default.fileExists(atPath: src.path) { try await io.move(from: src, to: dst) }
    }

    /// Updates the time links of a recording (page marks moved to recovered page ids and so on).
    public func update(_ recording: AudioRecording) async throws {
        guard let i = index.recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        index.recordings[i] = recording
        renamed.insert(recording.id)
        try await writeList()
    }

    /// Rules 1 and 2: hash compare, merge on a change, previous copy, atomic write.
    private func writeList() async throws {
        let pkg = url, list = listURL, prev = prevURL, io = io
        let ours = index, renamed = renamed, deleted = deleted, seen = seenHash
        let result = try await io.write(list, options: .forMerging) { u -> (AudioIndex, String) in
            let fm = FileManager.default
            guard fm.fileExists(atPath: pkg.path) else { throw StoreError.packageMissing(pkg.lastPathComponent) }
            var out = ours
            var onDisk: Data?
            if fm.fileExists(atPath: u.path) { onDisk = try PackageFiles.read(u) }
            if let onDisk, !onDisk.isEmpty, sha256Hex(onDisk) != seen,
               let theirs = try? NibJSON.decode(AudioIndex.self, from: onDisk) {
                if case .readOnly(let reason) = theirs.access { throw StoreError.readOnly(reason) }
                out = AudioIndex.merged(ours: ours, theirs: theirs, renamed: renamed, deleted: deleted)
            }
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let onDisk, !onDisk.isEmpty { try io.writeFile(onDisk, to: prev) }
            let data = try NibJSON.encode(out)
            try io.writeFile(data, to: u)
            return (out, sha256Hex(data))
        }
        index = result.0
        seenHash = result.1
    }

    /// Writes a plain copy of a recording into `directory` for the share sheet (Export Audio).
    public func exportFile(_ id: String, to directory: URL) async throws -> URL {
        guard let r = index.recording(id) else { throw StoreError.notDownloaded(id) }
        let data = try await audioData(file: r.file)
        let ext = (r.file as NSString).pathExtension.isEmpty ? "m4a" : (r.file as NSString).pathExtension
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let out = directory.appending(path: "\(NameRules.sanitize(r.title)).\(ext)")
        try? FileManager.default.removeItem(at: out)
        try data.write(to: out, options: .atomic)
        return out
    }
}

/// Small helpers to read audio files without playing them.
public enum AudioFileInfo {
    /// Duration in seconds of an m4a or ADTS file in memory, nil when it holds no audio.
    public static func duration(of data: Data) -> Double? {
        guard !data.isEmpty, let p = try? AVAudioPlayer(data: data), p.duration > 0 else { return nil }
        return p.duration
    }

    /// Duration in seconds of an audio file on disk, nil when it holds no audio.
    public static func duration(at url: URL) -> Double? {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return nil }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    /// Remuxes AAC in ADTS frames into an MPEG-4 file without re-encoding.
    public static func remuxToM4A(_ source: URL, to destination: URL) async throws {
        try? FileManager.default.removeItem(at: destination)
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw StoreError.coordinationFailed("remux")
        }
        try await session.export(to: destination, as: .m4a)
    }
}
