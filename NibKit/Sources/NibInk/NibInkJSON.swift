import Foundation

/// Any JSON value. `nib.ink` keeps object members it does not know in one of these and writes them back unchanged.
public enum NibInkJSON: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([NibInkJSON])
    case object([String: NibInkJSON])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([NibInkJSON].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: NibInkJSON].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// A coding key that accepts any string, used to read and write unknown members.
struct InkKey: CodingKey, Hashable {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension KeyedDecodingContainer where Key == InkKey {
    /// Every member whose key is not in `known`.
    func unknownMembers(known: Set<String>) throws -> [String: NibInkJSON] {
        var out: [String: NibInkJSON] = [:]
        for key in allKeys where !known.contains(key.stringValue) {
            out[key.stringValue] = try decode(NibInkJSON.self, forKey: key)
        }
        return out
    }

    /// An optional member; `null` reads as absent.
    func optional<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        try decodeIfPresent(T.self, forKey: InkKey(name))
    }

    func required<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try decode(T.self, forKey: InkKey(name))
    }
}

extension KeyedEncodingContainer where Key == InkKey {
    mutating func put<T: Encodable>(_ value: T, _ name: String) throws {
        try encode(value, forKey: InkKey(name))
    }

    /// Writes the member only when it has a value: absent optionals are omitted, never `null`.
    mutating func putIfPresent<T: Encodable>(_ value: T?, _ name: String) throws {
        if let value { try encode(value, forKey: InkKey(name)) }
    }

    mutating func putUnknown(_ members: [String: NibInkJSON]) throws {
        for (k, v) in members { try encode(v, forKey: InkKey(k)) }
    }
}
