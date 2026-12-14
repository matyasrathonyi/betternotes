import Compression
import Foundation
import NibFormat

/// The smallest ZIP writer a .docx needs: entries in memory, deflated (or stored when deflating does not help), no
/// ZIP64 (a text document's parts are far below 4 GB). `ZipArchive` (NibFormat) reads the result.
public struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count = 0

    public init() {}

    public enum Method { case deflate, store }

    public mutating func add(_ path: String, _ data: Data, method: Method = .deflate) {
        var crc = CRC32()
        crc.update(data)
        var stored = data
        var methodCode: UInt16 = 0
        if method == .deflate, let packed = Self.deflate(data), packed.count < data.count {
            stored = packed
            methodCode = 8
        }
        let name = Data(path.utf8)
        let offset = UInt32(body.count)
        // A fixed timestamp (1 January 2026) keeps output identical for identical input.
        let time: UInt16 = 0
        let date: UInt16 = UInt16((2026 - 1980) << 9 | 1 << 5 | 1)
        var local = Data()
        local.u32(0x0403_4B50)
        local.u16(20)            // version needed
        local.u16(0x0800)        // UTF-8 names
        local.u16(methodCode)
        local.u16(time); local.u16(date)
        local.u32(crc.value)
        local.u32(UInt32(stored.count))
        local.u32(UInt32(data.count))
        local.u16(UInt16(name.count))
        local.u16(0)
        local.append(name)
        body.append(local)
        body.append(stored)

        central.u32(0x0201_4B50)
        central.u16(20)          // version made by
        central.u16(20)
        central.u16(0x0800)
        central.u16(methodCode)
        central.u16(time); central.u16(date)
        central.u32(crc.value)
        central.u32(UInt32(stored.count))
        central.u32(UInt32(data.count))
        central.u16(UInt16(name.count))
        central.u16(0); central.u16(0); central.u16(0); central.u16(0)
        central.u32(0)
        central.u32(offset)
        central.append(name)
        count += 1
    }

    public mutating func add(_ path: String, _ text: String) { add(path, Data(text.utf8)) }

    public func finish() -> Data {
        var out = body
        out.append(central)
        out.u32(0x0605_4B50)
        out.u16(0); out.u16(0)
        out.u16(UInt16(count)); out.u16(UInt16(count))
        out.u32(UInt32(central.count))
        out.u32(UInt32(body.count))
        out.u16(0)
        return out
    }

    /// Raw deflate (RFC 1951), which `COMPRESSION_ZLIB` writes.
    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + data.count / 10 + 1024
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        out.count = written
        return out
    }
}

private extension Data {
    mutating func u16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
}
