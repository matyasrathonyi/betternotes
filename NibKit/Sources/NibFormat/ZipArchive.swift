import Compression
import Foundation

/// A small ZIP reader: stored and deflated entries, ZIP64, CRC-checked, streamed in 256 KB chunks (an archive
/// never has to fit in memory). Shared by the library backup restore (`NibStore.ZipReader`, which maps its errors
/// to `LibraryBackup.BackupError`) and the notebook importer, which reads notebook documents and
/// zipped exports with it. It lives in NibFormat so the importer does not depend on NibStore.
public struct ZipArchive: Sendable {
    public enum ZipError: Error, Equatable, Sendable {
        /// No end of central directory record: not a ZIP file.
        case notAnArchive
        /// A ZIP feature this reader does not handle (encryption, a compression method).
        case unsupported(String)
        /// Structure, size or checksum does not hold.
        case damaged(String)
        /// The entry is larger than the caller's limit.
        case tooLarge(String)
    }

    public struct Entry: Sendable, Hashable {
        public let path: String
        public let method: UInt16
        public let crc: UInt32
        public let compressedSize: UInt64
        public let uncompressedSize: UInt64
        public let localHeaderOffset: UInt64
        public var isDirectory: Bool { path.hasSuffix("/") }
    }

    /// Caps on what a damaged or hostile archive can make the reader hold. The defaults are the backup
    /// restore's (a whole library); the notebook importer passes tighter ones.
    public struct Limits: Sendable {
        /// Bytes of the central directory read into memory.
        public var maxDirectoryBytes: UInt64
        public var maxEntries: UInt64

        public init(maxDirectoryBytes: UInt64 = 512 * 1024 * 1024, maxEntries: UInt64 = .max) {
            self.maxDirectoryBytes = maxDirectoryBytes
            self.maxEntries = maxEntries
        }
    }

    public let url: URL
    public let entries: [Entry]

    public init(url: URL, limits: Limits = Limits()) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipError.notAnArchive }
        // End of central directory: in the last 64 KB + 22 bytes.
        let tailLength = min(fileSize, 65_557)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        guard let eocd = Self.lastIndex(of: 0x06054b50, in: tail) else { throw ZipError.notAnArchive }
        var count = UInt64(tail.zipU16(eocd + 10))
        var cdSize = UInt64(tail.zipU32(eocd + 12))
        var cdOffset = UInt64(tail.zipU32(eocd + 16))
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            // ZIP64 locator sits right before the EOCD.
            guard eocd >= 20, tail.zipU32(eocd - 20) == 0x07064b50 else { throw ZipError.damaged("zip64 locator") }
            let z64Offset = tail.zipU64(eocd - 20 + 8)
            guard z64Offset < fileSize else { throw ZipError.damaged("zip64 directory") }
            try handle.seek(toOffset: z64Offset)
            guard let z = try handle.read(upToCount: 56), z.count == 56, z.zipU32(0) == 0x06064b50 else {
                throw ZipError.damaged("zip64 directory")
            }
            count = z.zipU64(32)
            cdSize = z.zipU64(40)
            cdOffset = z.zipU64(48)
        }
        guard cdOffset <= fileSize, cdSize <= fileSize - cdOffset else { throw ZipError.damaged("directory") }
        guard cdSize < limits.maxDirectoryBytes else { throw ZipError.tooLarge("directory") }
        guard count <= limits.maxEntries else { throw ZipError.tooLarge("entries") }
        try handle.seek(toOffset: cdOffset)
        let cd = try handle.read(upToCount: Int(cdSize)) ?? Data()
        var out: [Entry] = []
        var p = 0
        var index: UInt64 = 0
        while index < count {
            index += 1
            guard p + 46 <= cd.count, cd.zipU32(p) == 0x02014b50 else { throw ZipError.damaged("entry") }
            let flags = cd.zipU16(p + 8)
            let method = cd.zipU16(p + 10)
            let crc = cd.zipU32(p + 16)
            var comp = UInt64(cd.zipU32(p + 20))
            var uncomp = UInt64(cd.zipU32(p + 24))
            let nameLen = Int(cd.zipU16(p + 28)), extraLen = Int(cd.zipU16(p + 30)), commentLen = Int(cd.zipU16(p + 32))
            var offset = UInt64(cd.zipU32(p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= cd.count else { throw ZipError.damaged("entry") }
            if flags & 1 != 0 { throw ZipError.unsupported("encrypted") }
            let nameData = cd.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            // ZIP64 extra field: the values that were 0xFFFFFFFF, in this order.
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {
                let tag = cd.zipU16(e), size = Int(cd.zipU16(e + 2))
                if tag == 0x0001 {
                    var q = e + 4
                    let end = min(e + 4 + size, extraEnd)
                    if uncomp == 0xFFFF_FFFF, q + 8 <= end { uncomp = cd.zipU64(q); q += 8 }
                    if comp == 0xFFFF_FFFF, q + 8 <= end { comp = cd.zipU64(q); q += 8 }
                    if offset == 0xFFFF_FFFF, q + 8 <= end { offset = cd.zipU64(q) }
                }
                e += 4 + size
            }
            // Offsets and stored sizes must lie inside the file (so offset arithmetic can never overflow).
            guard offset < fileSize, comp <= fileSize - offset else { throw ZipError.damaged("entry") }
            out.append(Entry(path: name, method: method, crc: crc, compressedSize: comp, uncompressedSize: uncomp,
                             localHeaderOffset: offset))
            p += 46 + nameLen + extraLen + commentLen
        }
        entries = out
    }

    /// The first entry with exactly this path.
    public func entry(named path: String) -> Entry? {
        entries.first { $0.path == path }
    }

    /// A safe relative path for an entry, or nil (absolute, `..`, empty).
    public static func safePath(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !path.hasPrefix("/"), !parts.isEmpty, !parts.contains(".."), !parts.contains("."),
              !parts.contains(where: { $0.contains("\\") || $0.contains("\0") }) else { return nil }
        return parts.joined(separator: "/")
    }

    /// Extracts every entry under `folder`. Unsafe paths fail the whole extraction.
    public func extractAll(to folder: URL) throws {
        let fm = FileManager.default
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        for entry in entries {
            guard let rel = Self.safePath(entry.path) else {
                if entry.path.split(separator: "/").isEmpty { continue }
                throw ZipError.damaged("unsafe path \(entry.path)")
            }
            if rel.hasPrefix("__MACOSX") { continue }
            let dest = folder.appending(path: rel)
            if entry.isDirectory {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try extract(entry, handle: handle, to: dest)
        }
    }

    /// Streams one entry to the file `dest` (created or truncated), CRC-checked.
    public func extract(_ entry: Entry, to dest: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try extract(entry, handle: handle, to: dest)
    }

    /// One entry's bytes in memory, CRC-checked. Refuses (before reading) an entry whose declared size is above
    /// `limit`, and stops as soon as more than the declared size comes out.
    public func data(of entry: Entry, limit: UInt64) throws -> Data {
        guard entry.uncompressedSize <= limit else { throw ZipError.tooLarge(entry.path) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var out = Data()
        out.reserveCapacity(Int(entry.uncompressedSize))
        try stream(entry, handle: handle) { out.append($0) }
        return out
    }

    /// `data(of:limit:)` straight into a byte array (one copy in memory, not a `Data` and an array).
    public func bytes(of entry: Entry, limit: UInt64) throws -> [UInt8] {
        guard entry.uncompressedSize <= limit else { throw ZipError.tooLarge(entry.path) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var out: [UInt8] = []
        out.reserveCapacity(Int(entry.uncompressedSize))
        try stream(entry, handle: handle) { out.append(contentsOf: $0) }
        return out
    }

    private func extract(_ entry: Entry, handle: FileHandle, to dest: URL) throws {
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }
        try stream(entry, handle: handle) { try out.write(contentsOf: $0) }
    }

    /// Decodes one entry in chunks into `sink`; checks the size and CRC at the end.
    private func stream(_ entry: Entry, handle: FileHandle, sink: (Data) throws -> Void) throws {
        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let local = try handle.read(upToCount: 30), local.count == 30, local.zipU32(0) == 0x04034b50 else {
            throw ZipError.damaged("local header \(entry.path)")
        }
        let skip = UInt64(local.zipU16(26)) + UInt64(local.zipU16(28))
        try handle.seek(toOffset: entry.localHeaderOffset + 30 + skip)
        var crc = CRC32()
        var written: UInt64 = 0
        let chunk = 256 * 1024
        var remaining = entry.compressedSize

        switch entry.method {
        case 0:
            while remaining > 0 {
                // One pool per chunk: `FileHandle.read` returns autoreleased buffers, which a loop without a pool
                // keeps until it ends (a 900 MB PDF attachment held 900 MB).
                try autoreleasepool {
                    guard let d = try handle.read(upToCount: Int(min(UInt64(chunk), remaining))), !d.isEmpty else {
                        throw ZipError.damaged("short entry \(entry.path)")
                    }
                    remaining -= UInt64(d.count)
                    written += UInt64(d.count)
                    if written > entry.uncompressedSize { throw ZipError.damaged("size \(entry.path)") }
                    crc.update(d)
                    try sink(d)
                }
            }
        case 8:
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw ZipError.damaged("inflate")
            }
            defer { compression_stream_destroy(stream) }
            let dstSize = chunk
            let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: dstSize)
            defer { dst.deallocate() }
            var finished = false
            var input = Data()
            while !finished { try autoreleasepool {
                if input.isEmpty && remaining > 0 {
                    input = try handle.read(upToCount: Int(min(UInt64(chunk), remaining))) ?? Data()
                    if input.isEmpty { throw ZipError.damaged("short entry \(entry.path)") }
                    remaining -= UInt64(input.count)
                }
                let flags = remaining == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                let status: compression_status = input.withUnsafeBytes { raw in
                    let base = raw.bindMemory(to: UInt8.self).baseAddress
                    stream.pointee.src_ptr = base ?? UnsafePointer(dst)
                    stream.pointee.src_size = input.count
                    stream.pointee.dst_ptr = dst
                    stream.pointee.dst_size = dstSize
                    return compression_stream_process(stream, flags)
                }
                let consumed = input.count - stream.pointee.src_size
                input = input.count == consumed ? Data() : input.subdata(in: consumed..<input.count)
                let produced = dstSize - stream.pointee.dst_size
                if produced > 0 {
                    written += UInt64(produced)
                    if written > entry.uncompressedSize { throw ZipError.damaged("size \(entry.path)") }
                    let d = Data(bytes: dst, count: produced)
                    crc.update(d)
                    try sink(d)
                }
                switch status {
                case COMPRESSION_STATUS_END: finished = true
                case COMPRESSION_STATUS_OK:
                    if remaining == 0 && input.isEmpty && produced == 0 { finished = true }
                default: throw ZipError.damaged("inflate \(entry.path)")
                }
            } }
        default:
            throw ZipError.unsupported("method \(entry.method)")
        }
        guard written == entry.uncompressedSize, crc.value == entry.crc else {
            throw ZipError.damaged("checksum \(entry.path)")
        }
    }

    static func lastIndex(of signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        var i = data.count - 22
        while i >= 0 {
            if data.zipU32(i) == signature { return i }
            i -= 1
        }
        return nil
    }
}

/// CRC-32 (IEEE), as ZIP uses it.
public struct CRC32: Sendable {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    private var crc: UInt32 = 0xFFFF_FFFF
    public var value: UInt32 { crc ^ 0xFFFF_FFFF }

    public init() {}

    public mutating func update(_ data: Data) {
        var c = crc
        data.withUnsafeBytes { raw in
            for b in raw.bindMemory(to: UInt8.self) { c = Self.table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        crc = c
    }
}

private extension Data {
    func zipU16(_ i: Int) -> UInt16 {
        let s = startIndex + i
        return UInt16(self[s]) | UInt16(self[s + 1]) << 8
    }
    func zipU32(_ i: Int) -> UInt32 {
        UInt32(zipU16(i)) | UInt32(zipU16(i + 2)) << 16
    }
    func zipU64(_ i: Int) -> UInt64 {
        UInt64(zipU32(i)) | UInt64(zipU32(i + 4)) << 32
    }
}
