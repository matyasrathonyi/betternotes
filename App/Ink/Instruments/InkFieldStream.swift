#if NIB_INK
import UIKit
import Foundation
import Synchronization
import MachO
import notify

/// The field recorder's disk side (it logs all the time, so it compresses to keep the space it takes
/// reasonable). Takes the bytes of `InkFieldRing` (frame ledger and field
/// records) on its own utility queue, compresses them with LZFSE, and writes them into chunk files in
/// `Application Support/Nib/Field/`.
///
/// - Chunk file: `<start yyyyMMdd-HHmmss>-<n>.nibfield` (`.open` while written). Magic `NIBFLD1\n`,
///   a header (u32 length + JSON: build id, device, OS, screen, clock mapping), then blocks
///   `[u32 compressed length][u32 raw length][LZFSE bytes]` of raw ring records. Blocks reach the disk
///   at most about 2.5 s after their first record; on a fatal signal InkFieldCrashTail writes the rest
///   (`<stamp>-crash.nibfield`, one uncompressed block, marker 0xFFFFFFFF).
/// - A chunk closes after 5 minutes, when the app leaves the foreground, and on the Darwin notification
///   `com.matyasrathonyi.nib.field.flush` (scripts on the simulator post it with `notifyutil -p`).
/// - The folder is capped at 300 MB (chunks and frame dumps); the oldest files go first.
/// - Delete requests: a text file in `Field/delete-requests/` lists file names, one per line; at launch
///   and on every foreground exactly those files are deleted, then the request.
/// - Wake-ups: a drain is scheduled only when the ring goes from empty to holding data, 0.5 s later; with
///   nothing written there is no timer and no wake-up.
nonisolated final class InkFieldStream: @unchecked Sendable {
    static let shared: InkFieldStream? = InkFrameLedger.isEnabled ? InkFieldStream() : nil
    nonisolated(unsafe) static var chunkCounter = 0

    static let chunkSeconds: TimeInterval = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkFieldChunkSeconds"), i + 1 < a.count, let v = Double(a[i + 1]), v > 1 { return v }
        return 300
    }()
    static let capBytes = 300 << 20
    static let blockBytes = 256 << 10
    /// A block reaches the disk at most this long after its first record: a crash loses at most about
    /// `drainDelay + blockSeconds` (the low-latency commit crash on the iPad took 10 s with it).
    static let blockSeconds: TimeInterval = 2
    static let drainDelay: TimeInterval = 0.5

    let directory: URL
    let framesDirectory: URL
    let requestsDirectory: URL
    private let queue = DispatchQueue(label: "com.matyasrathonyi.nib.field", qos: .utility)
    private let ring = InkFieldRing.shared

    // Queue state.
    private var scheduled = false
    private var handle: FileHandle?
    private var openURL: URL?
    private var chunkStart: CFTimeInterval = 0
    private var chunkIndex = 0
    private var pending = Data()
    private var pendingSince: CFTimeInterval = 0
    private var lastBlock: CFTimeInterval = 0
    private var droppedTotal = 0
    /// Bytes written to disk, raw and compressed, since launch (cost report).
    private(set) var rawBytes = 0
    private(set) var compressedBytes = 0
    private(set) var drains = 0
    private(set) var idleWakeups = 0
    private var notifyToken: Int32 = 0
    let monitor = InkFieldMonitor()

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = support.appending(path: "Nib/Field", directoryHint: .isDirectory)
        framesDirectory = directory.appending(path: "frames", directoryHint: .isDirectory)
        requestsDirectory = directory.appending(path: "delete-requests", directoryHint: .isDirectory)
        for d in [directory, framesDirectory, requestsDirectory] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }

    /// Screen facts for chunk headers, read on the main thread at start.
    nonisolated(unsafe) private static var screenInfo: [String: Any] = [:]

    /// Called once at launch (NibApp), on the main thread.
    @MainActor func start() {
        if let s = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.screen ?? UIScreen.screens.first {
            Self.screenInfo = ["scale": s.scale, "maxFPS": s.maximumFramesPerSecond, "width": s.bounds.width, "height": s.bounds.height]
        }
        ring.onData = { [weak self] in self?.scheduleDrain() }
        var crashHeader = Self.header()
        crashHeader["crash"] = true
        crashHeader["chunk"] = "crash"
        if let json = InkSafeJSON.data(crashHeader) {
            InkFieldCrashTail.install(directory: directory, header: json)
        }
        InkFrameLedger.installCommitMarker()
        queue.async { self.honourDeleteRequests(); self.closeStaleOpenChunks(); self.enforceCap() }
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush(close: true, reason: "background") }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.honourDeleteRequests() }
        }
        notify_register_dispatch("com.matyasrathonyi.nib.field.flush", &notifyToken, queue) { [weak self] _ in
            self?.flushNow(close: true, reason: "notify")
        }
        if ring.pendingBytes > 0 { scheduleDrain() }
    }

    private func scheduleDrain() {
        queue.async {
            guard !self.scheduled else { return }
            self.scheduled = true
            self.queue.asyncAfter(deadline: .now() + Self.drainDelay) { self.drain() }
        }
    }

    /// Writes everything now; `close` ends the chunk (background, flush notification). Main thread.
    @MainActor func flush(close: Bool, reason: String) {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Nib field log") {}
        queue.async {
            self.flushNow(close: close, reason: reason)
            DispatchQueue.main.async { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
        }
    }

    /// Mark Ink Problem: `names` (relative to the Field folder) and, with `closingChunk`, the chunk that
    /// holds the last records are kept past the folder's cap (`marks.txt`).
    @MainActor func keep(_ names: [String], closingChunk: Bool) {
        queue.async {
            var kept = names
            if closingChunk {
                self.drain(force: true)
                if let url = self.openURL { kept.append(url.deletingPathExtension().lastPathComponent) }
                self.closeChunk(reason: "mark")
            }
            // One line per mark (its names tab separated); only the last `maxMarks` marks stay kept, older
            // ones fall back under the folder's cap (kept files had no bound).
            let list = self.directory.appending(path: "marks.txt")
            let old = ((try? String(contentsOf: list, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
            let lines = Array((old + [kept.joined(separator: "\t")]).suffix(Self.maxMarks))
            try? lines.map { $0 + "\n" }.joined().write(to: list, atomically: true, encoding: .utf8)
        }
    }
    /// Marks whose files are kept past the cap.
    static let maxMarks = 10

    /// Names kept by the last `maxMarks` marks (`keep`).
    private func keptNames() -> [String] {
        let text = (try? String(contentsOf: directory.appending(path: "marks.txt"), encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).suffix(Self.maxMarks)
            .flatMap { $0.split(separator: "\t").map(String.init) }.filter { !$0.isEmpty }
    }

    private func flushNow(close: Bool, reason: String) {
        drain(force: true)
        if close { closeChunk(reason: reason) }
    }

    private func drain(force: Bool = false) {
        scheduled = false
        drains += 1
        // A wake-up with nothing to do (empty ring, no block waiting). By design never, except a flush.
        if !force, ring.pendingBytes == 0, pending.isEmpty { idleWakeups += 1 }
        var data = Data()
        let dropped = ring.take(into: &data)
        droppedTotal += dropped
        let now = CACurrentMediaTime()
        if !data.isEmpty {
            monitor.scan(data, stream: self)
            if pending.isEmpty { pendingSince = now }
            pending.append(data)
        }
        if dropped > 0 { InkFieldRecorder.event("dropped", ["bytes": dropped]) }
        if !pending.isEmpty, force || pending.count >= Self.blockBytes || now - pendingSince >= Self.blockSeconds {
            writeBlock()
        }
        if handle != nil, now - chunkStart >= Self.chunkSeconds { closeChunk(reason: "age") }
        // More data, or a pending block that must reach the disk in time: drain again later.
        if ring.pendingBytes > 0 || !pending.isEmpty {
            scheduled = true
            let wait = ring.pendingBytes > 0 ? Self.drainDelay : max(0.5, Self.blockSeconds - (now - pendingSince))
            queue.asyncAfter(deadline: .now() + wait) { self.drain() }
        }
    }

    private func writeBlock() {
        guard !pending.isEmpty else { return }
        if handle == nil { openChunk() }
        guard let handle else { return }
        var raw = pending
        pending = Data()
        // The running instrument costs, straight into this block (not through the ring: no extra drain).
        var cost: [String: Any] = ["event": "cost", "mainMs": Double(InkInstrumentCost.mainNs) / 1e6,
                                   "sections": InkInstrumentCost.mainSections, "rawBytes": rawBytes + raw.count,
                                   "packedBytes": compressedBytes, "drains": drains, "idleWakeups": idleWakeups,
                                   "dropped": droppedTotal]
        // The drawable ring's captures so far (detectors builder: tell "skipped" from "ring not asked").
        if let ring = InkDrawableRing.shared {
            let c = ring.counts()
            cost["ringWritten"] = c.written
            cost["ringSkipped"] = c.skipped
        }
        if let json = InkSafeJSON.data(cost),
           let text = String(data: json, encoding: .utf8) {
            raw.append(InkFieldRing.record(raw: InkFieldRecorder.Kind.event.rawValue, time: CACurrentMediaTime()) { $0.string(text) })
        }
        guard let packed = try? (raw as NSData).compressed(using: .lzfse) as Data else { return }
        var head = Data()
        withUnsafeBytes(of: UInt32(packed.count).littleEndian) { head.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(raw.count).littleEndian) { head.append(contentsOf: $0) }
        do {
            try handle.write(contentsOf: head)
            try handle.write(contentsOf: packed)
        } catch {
            return
        }
        rawBytes += raw.count
        compressedBytes += packed.count + 8
        lastBlock = CACurrentMediaTime()
    }

    private func openChunk() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        chunkIndex += 1
        Self.chunkCounter = chunkIndex
        let name = "\(f.string(from: Date()))-\(chunkIndex).nibfield"
        let url = directory.appending(path: name + ".open")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        var head = Data("NIBFLD1\n".utf8)
        let json = InkSafeJSON.data(Self.header()) ?? Data("{}".utf8)
        withUnsafeBytes(of: UInt32(json.count).littleEndian) { head.append(contentsOf: $0) }
        head.append(json)
        try? h.write(contentsOf: head)
        handle = h
        openURL = url
        chunkStart = CACurrentMediaTime()
    }

    private func closeChunk(reason: String) {
        guard let h = handle, let url = openURL else { return }
        try? h.close()
        handle = nil
        openURL = nil
        let final = url.deletingPathExtension()
        try? FileManager.default.moveItem(at: url, to: final)
        enforceCap()
    }

    /// An `.open` chunk left by a crash or a kill: closed as it is (its blocks are whole).
    private func closeStaleOpenChunks() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for u in items where u.pathExtension == "open" && u != openURL {
            try? fm.moveItem(at: u, to: u.deletingPathExtension())
        }
    }

    /// Oldest files first until the folder is under the cap.
    private func enforceCap() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        var files: [(url: URL, size: Int, date: Date)] = []
        let kept = keptNames()
        let root = directory.standardizedFileURL.path + "/"
        let e = fm.enumerator(at: directory, includingPropertiesForKeys: keys)
        while let u = e?.nextObject() as? URL {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isDirectory != true else { continue }
            if u == openURL || u.deletingLastPathComponent().lastPathComponent == "delete-requests" { continue }
            let rel = u.standardizedFileURL.path.replacingOccurrences(of: root, with: "")
            if rel == "marks.txt" || kept.contains(where: { rel.hasPrefix($0) }) { continue }
            files.append((u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast))
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > Self.capBytes else { return }
        for f in files.sorted(by: { $0.date < $1.date }) where total > Self.capBytes {
            try? fm.removeItem(at: f.url)
            total -= f.size
        }
    }

    /// Deletes exactly the files the pull script asked for (names relative to the Field folder).
    private func honourDeleteRequests() {
        let fm = FileManager.default
        guard let reqs = try? fm.contentsOfDirectory(at: requestsDirectory, includingPropertiesForKeys: nil) else { return }
        var deleted = 0, missing = 0
        for r in reqs where r.pathExtension == "txt" {
            guard let text = try? String(contentsOf: r, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let name = line.trimmingCharacters(in: .whitespaces)
                // Only plain names inside the folder or frames/; never a path that leaves it.
                guard !name.isEmpty, !name.contains(".."), !name.hasPrefix("/") else { continue }
                let u = directory.appending(path: name)
                guard u != openURL else { continue }
                if fm.fileExists(atPath: u.path) { try? fm.removeItem(at: u); deleted += 1 } else { missing += 1 }
            }
            try? fm.removeItem(at: r)
        }
        if deleted + missing > 0 { InkFieldRecorder.event("deleted", ["files": deleted, "missing": missing]) }
    }

    /// Cost numbers for the README (and the status hook).
    var costLine: String {
        queue.sync { "field raw=\(rawBytes) packed=\(compressedBytes) drains=\(drains) dropped=\(droppedTotal)" }
    }

    // MARK: Header

    /// One id per app launch: chunks and frame folders of one launch belong together.
    static let launchID = UUID().uuidString

    private static let headerFacts = Mutex<[String: String]>([:])

    /// A fact every chunk header carries from the next chunk on (and logged now as a `fact` event), for
    /// example `setHeaderFact("livePath", "surface")` from a display path. Any thread.
    static func setHeaderFact(_ key: String, _ value: String) {
        let changed = headerFacts.withLock { f -> Bool in
            guard f[key] != value else { return false }
            f[key] = value
            return true
        }
        if changed { InkFieldRecorder.event("fact", ["key": key, "value": value]) }
    }

    static func header() -> [String: Any] {
        let b = Bundle.main.infoDictionary
        var h: [String: Any] = [
            "launch": launchID, "chunk": chunkCounter,
            "format": "nib.field", "formatVersion": Int(InkFrameLedger.formatVersion),
            "build": buildID, "app": "\(b?["CFBundleShortVersionString"] ?? "?") (\(b?["CFBundleVersion"] ?? "?"))",
            "device": deviceModel, "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "mediaTime": CACurrentMediaTime(), "wallTime": Date().timeIntervalSince1970,
            "uptime": ProcessInfo.processInfo.systemUptime,
            // The live stroke path: always the display core (the saved inkLivePath and
            // `-inkLivePath` no longer change anything).
            "livePath": InkLivePath.name,
        ]
        for (k, v) in headerFacts.withLock({ $0 }) { h[k] = v }
        #if DEBUG
        h["configuration"] = "debug"
        #else
        h["configuration"] = "field"
        #endif
        if let d = InkDefects.active { h["injectedDefect"] = d.rawValue }
        let args = ProcessInfo.processInfo.arguments.dropFirst().filter { $0.hasPrefix("-ink") || $0.hasPrefix("-Nib") }
        h["arguments"] = Array(args)
        h["screen"] = screenInfo
        return h
    }

    /// The executable's LC_UUID: different for every build.
    static let buildID: String = {
        guard let header = _dyld_get_image_header(0) else { return "?" }
        var cmd = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let lc = cmd.assumingMemoryBound(to: load_command.self).pointee
            if lc.cmd == LC_UUID {
                let u = cmd.assumingMemoryBound(to: uuid_command.self).pointee.uuid
                return UUID(uuid: u).uuidString
            }
            cmd = cmd.advanced(by: Int(lc.cmdsize))
        }
        return "?"
    }()

    static let deviceModel: String = {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return "\(sim) (simulator)" }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }()
}
#endif
