import Foundation

// FORMAT.md section 12: a notebook's audio recordings, `audio/recordings.json`.

/// One stretch of wall-clock time held in a recording's audio file (one per Record or Resume).
public struct AudioSpan: Codable, Sendable, Hashable {
    /// Unix time in seconds (fractional) when this span started.
    public var start: Double
    /// Where the span begins in the audio, in seconds.
    public var offset: Double
    /// Length in seconds.
    public var duration: Double
    public var extra: JSONObject

    public init(start: Double, offset: Double, duration: Double, extra: JSONObject = [:]) {
        self.start = start
        self.offset = offset
        self.duration = duration
        self.extra = extra
    }

    public var end: Double { start + duration }

    enum CodingKeys: String, KnownKeys { case start, offset, duration }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Double.self, forKey: .start)
        offset = try c.decodeIfPresent(Double.self, forKey: .offset) ?? 0
        duration = max(0, try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encode(offset, forKey: .offset)
        try c.encode(duration, forKey: .duration)
        try encoder.encodeUnknownFields(extra)
    }
}

/// From audio time `t` on, the user was on page `pageId`.
public struct AudioPageMark: Codable, Sendable, Hashable {
    public var t: Double
    public var pageId: PageID
    public var extra: JSONObject

    public init(t: Double, pageId: PageID, extra: JSONObject = [:]) {
        self.t = t
        self.pageId = pageId
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case t, pageId }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decodeIfPresent(Double.self, forKey: .t) ?? 0
        pageId = try c.decode(PageID.self, forKey: .pageId)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(t, forKey: .t)
        try c.encode(pageId, forKey: .pageId)
        try encoder.encodeUnknownFields(extra)
    }
}

/// One recording in `audio/recordings.json`.
public struct AudioRecording: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    /// `audio/<id>.m4a` (or `.aac` when remuxing failed).
    public var file: String
    public var createdAt: Date
    /// Seconds of audio in the file.
    public var duration: Double
    public var spans: [AudioSpan]
    public var pageMarks: [AudioPageMark]
    public var sha256: String?
    public var extra: JSONObject

    public init(id: String = UUID().uuidString, title: String, file: String? = nil, createdAt: Date,
                duration: Double, spans: [AudioSpan], pageMarks: [AudioPageMark] = [], sha256: String? = nil,
                extra: JSONObject = [:]) {
        self.id = id
        self.title = title
        self.file = file ?? AudioIndex.filePath(id)
        self.createdAt = createdAt
        self.duration = duration
        self.spans = spans
        self.pageMarks = pageMarks
        self.sha256 = sha256
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case id, title, file, createdAt, duration, spans, pageMarks, sha256 }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Recording"
        file = try c.decodeIfPresent(String.self, forKey: .file) ?? AudioIndex.filePath(id)
        // Joined to the package folder: a recording whose file leads out of it is left out of the list.
        guard ContainedPath.isRelative(file) else { throw ContainedPath.Outside(file) }
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        duration = max(0, try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0)
        spans = try c.decodeIfPresent([AudioSpan].self, forKey: .spans) ?? []
        pageMarks = try c.decodeIfPresent([AudioPageMark].self, forKey: .pageMarks) ?? []
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(file, forKey: .file)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(duration, forKey: .duration)
        try c.encode(spans, forKey: .spans)
        if !pageMarks.isEmpty { try c.encode(pageMarks, forKey: .pageMarks) }
        try c.encodeIfPresent(sha256, forKey: .sha256)
        try encoder.encodeUnknownFields(extra)
    }

    // MARK: Sync mapping (FORMAT.md section 12, "Writing in sync with the audio")

    /// The audio time a stroke drawn at `date` is linked to, or nil when it was not drawn during
    /// this recording (before the first span or after the last one).
    public func audioTime(for date: Date) -> Double? {
        audioTime(forUnix: date.timeIntervalSince1970)
    }

    public func audioTime(forUnix d: Double) -> Double? {
        guard let first = spans.first, let last = spans.last, d >= first.start, d <= last.end else { return nil }
        var previousEnd = first.offset
        for span in spans {
            if d < span.start { return previousEnd } // in a pause: where recording resumed
            if d <= span.end { return span.offset + (d - span.start) }
            previousEnd = span.offset + span.duration
        }
        return previousEnd
    }

    /// Wall-clock Unix time of audio time `t` (inverse of `audioTime`, inside spans).
    public func unixTime(atAudio t: Double) -> Double? {
        for span in spans where t >= span.offset && t <= span.offset + span.duration {
            return span.start + (t - span.offset)
        }
        if let last = spans.last, t > last.offset + last.duration { return last.end }
        return spans.first?.start
    }

    /// The page the user was on at audio time `t` (the last mark at or before `t`).
    public func page(atAudio t: Double) -> PageID? {
        pageMarks.last { $0.t <= t }?.pageId ?? pageMarks.first?.pageId
    }

    /// Cuts the spans so they end at `duration` (the file is the truth after a crash).
    public mutating func clampSpans(to duration: Double) {
        var out: [AudioSpan] = []
        for var s in spans where s.offset < duration {
            s.duration = min(s.duration, duration - s.offset)
            out.append(s)
        }
        spans = out
        pageMarks.removeAll { $0.t > duration }
        self.duration = duration
    }
}

/// `audio/recordings.json` (format `nib.audio`).
public struct AudioIndex: Codable, Sendable, Hashable {
    public static let formatName = "nib.audio"
    public static let currentFormatVersion = 0
    public static let folder = "audio"
    public static let fileName = "audio/recordings.json"
    public static let previousFileName = "audio/recordings.prev.json"
    public static let removedFolder = "removed/audio"
    /// Audio file extensions a reader treats as recordings.
    public static let audioExtensions: Set<String> = ["m4a", "aac"]

    public static func filePath(_ id: String, ext: String = "m4a") -> String { "\(folder)/\(id).\(ext)" }

    public var format: String
    public var formatVersion: Int
    public var minReaderFormatVersion: Int
    public var recordings: [AudioRecording]
    public var extra: JSONObject

    public init(recordings: [AudioRecording] = [], extra: JSONObject = [:]) {
        format = Self.formatName
        formatVersion = Self.currentFormatVersion
        minReaderFormatVersion = 0
        self.recordings = recordings
        self.extra = extra
    }

    /// Whether this build may write the file back.
    public var access: FormatAccess {
        if format != Self.formatName { return .readOnly(.unknownFormat(format)) }
        if minReaderFormatVersion > Self.currentFormatVersion {
            return .readOnly(.newerFormat(required: minReaderFormatVersion, supported: Self.currentFormatVersion))
        }
        return .readWrite
    }

    enum CodingKeys: String, KnownKeys { case format, formatVersion, minReaderFormatVersion, recordings }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? Self.formatName
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
        minReaderFormatVersion = try c.decodeIfPresent(Int.self, forKey: .minReaderFormatVersion) ?? 0
        recordings = (try c.decodeIfPresent([ContainedPath.Entry<AudioRecording>].self, forKey: .recordings) ?? [])
            .compactMap(\.value)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(max(formatVersion, Self.currentFormatVersion), forKey: .formatVersion)
        try c.encode(minReaderFormatVersion, forKey: .minReaderFormatVersion)
        try c.encode(recordings, forKey: .recordings)
        try encoder.encodeUnknownFields(extra)
    }

    public func recording(_ id: String) -> AudioRecording? { recordings.first { $0.id == id } }

    /// `Recording N`: one more than the recordings there are, and above every `Recording <number>` title
    /// (so a renamed clip does not give its number to the next one).
    public func nextTitle() -> String {
        let used = recordings.compactMap { r -> Int? in
            guard r.title.hasPrefix("Recording ") else { return nil }
            return Int(r.title.dropFirst("Recording ".count))
        }
        return "Recording \(max(used.max() ?? 0, recordings.count) + 1)"
    }

    /// Writing rule 2: merges `ours` (this session's list) onto `theirs` (what is on disk now).
    /// Union by id, in creation order; for a recording both know, ours wins the title only when this
    /// session renamed it; recordings this session deleted stay deleted.
    public static func merged(ours: AudioIndex, theirs: AudioIndex, renamed: Set<String>, deleted: Set<String>) -> AudioIndex {
        var out = theirs
        out.recordings.removeAll { deleted.contains($0.id) }
        for r in ours.recordings where !deleted.contains(r.id) {
            if let i = out.recordings.firstIndex(where: { $0.id == r.id }) {
                if renamed.contains(r.id) { out.recordings[i].title = r.title }
            } else {
                out.recordings.append(r)
            }
        }
        out.recordings.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        return out
    }
}
