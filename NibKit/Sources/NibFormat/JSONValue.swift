import Foundation

/// Any JSON value. Used to keep fields this build does not know so they are written back unchanged.
public enum JSONValue: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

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
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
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

    /// The same value with every `null` member of every object removed (recursively).
    /// Nib omits absent optional fields instead of writing `null`; tests compare with this.
    public func removingNulls() -> JSONValue {
        switch self {
        case .array(let a): return .array(a.map { $0.removingNulls() })
        case .object(let o):
            return .object(o.compactMapValues { $0 == .null ? nil : $0.removingNulls() })
        default: return self
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
}

/// Unknown members of a JSON object, keyed by name.
public typealias JSONObject = [String: JSONValue]

/// A coding key that accepts any string, used to read and write unknown fields.
struct AnyCodingKey: CodingKey, Hashable {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension Decoder {
    /// Every member of the current JSON object whose key is not in `known`.
    func unknownFields(known: Set<String>) throws -> JSONObject {
        let c = try container(keyedBy: AnyCodingKey.self)
        var out = JSONObject()
        for key in c.allKeys where !known.contains(key.stringValue) {
            out[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
        return out
    }
}

extension Encoder {
    /// Writes unknown members back next to the typed ones.
    func encodeUnknownFields(_ extra: JSONObject) throws {
        guard !extra.isEmpty else { return }
        var c = container(keyedBy: AnyCodingKey.self)
        for (key, value) in extra {
            try c.encode(value, forKey: AnyCodingKey(key))
        }
    }
}

/// Coding keys that can list themselves, so the known-key set is never maintained by hand.
protocol KnownKeys: CodingKey, CaseIterable {}

extension KnownKeys {
    static var names: Set<String> { Set(allCases.map(\.stringValue)) }
}
