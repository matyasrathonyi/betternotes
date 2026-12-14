import Foundation

/// Fractional index keys for z-order: base-62 strings that sort by plain byte comparison.
/// A new key can always be made between two others without rewriting any existing key.
///
/// Same scheme as the CC0 `fractional-indexing` package (used by tldraw and Excalidraw),
/// reimplemented here: a key is an integer part (a head letter giving its length, then digits)
/// followed by an optional fraction with no trailing zero. The first key is `a0`.
public enum FractionalIndex {
    public enum KeyError: Error, Equatable {
        case invalidKey(String)
        case outOfOrder(String, String)
        case exhausted
    }

    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    static let zero = digits[0]
    static let smallestInteger: [UInt8] = [UInt8(ascii: "A")] + Array(repeating: zero, count: 26)

    /// A key strictly between `a` and `b`. Nil means unbounded on that side.
    public static func keyBetween(_ a: String?, _ b: String?) throws -> String {
        let ka = a.map { Array($0.utf8) }
        let kb = b.map { Array($0.utf8) }
        if let ka { try validate(ka) }
        if let kb { try validate(kb) }
        if let ka, let kb, !ka.lexicographicallyPrecedes(kb) { throw KeyError.outOfOrder(a!, b!) }
        return String(decoding: try between(ka, kb), as: UTF8.self)
    }

    /// `count` keys in order, all strictly between `a` and `b`.
    public static func keys(between a: String?, and b: String?, count: Int) throws -> [String] {
        var out: [String] = []
        var lower = a
        for _ in 0..<count {
            let k = try keyBetween(lower, b)
            out.append(k)
            lower = k
        }
        return out
    }

    public static func isValid(_ key: String) -> Bool {
        (try? validate(Array(key.utf8))) != nil
    }

    /// Byte order comparison, the only order fractional keys are defined for.
    public static func precedes(_ a: String, _ b: String) -> Bool {
        a.utf8.lexicographicallyPrecedes(b.utf8)
    }

    // MARK: Internals

    private static func between(_ a: [UInt8]?, _ b: [UInt8]?) throws -> [UInt8] {
        guard let a else {
            guard let b else { return [UInt8(ascii: "a"), zero] }
            let ib = try integerPart(b)
            let fb = Array(b[ib.count...])
            if ib == smallestInteger { return ib + (try midpoint([], fb)) }
            if ib.count < b.count { return ib }
            guard let d = decrement(ib) else { throw KeyError.exhausted }
            return d
        }
        guard let b else {
            let ia = try integerPart(a)
            let fa = Array(a[ia.count...])
            if let i = increment(ia) { return i }
            return ia + (try midpoint(fa, nil))
        }
        let ia = try integerPart(a)
        let fa = Array(a[ia.count...])
        let ib = try integerPart(b)
        let fb = Array(b[ib.count...])
        if ia == ib { return ia + (try midpoint(fa, fb)) }
        guard let i = increment(ia) else { throw KeyError.exhausted }
        if i.lexicographicallyPrecedes(b) { return i }
        return ia + (try midpoint(fa, nil))
    }

    /// A fraction strictly between fractions `a` and `b` (nil `b` means 1).
    private static func midpoint(_ a: [UInt8], _ b: [UInt8]?) throws -> [UInt8] {
        if let b {
            var n = 0
            while (n < a.count ? a[n] : zero) == (n < b.count ? b[n] : nil) { n += 1 }
            if n > 0 {
                return Array(b[0..<n]) + (try midpoint(Array(a.dropFirst(n)), Array(b.dropFirst(n))))
            }
        }
        let digitA = a.isEmpty ? 0 : index(of: a[0])
        let digitB = b.map { $0.isEmpty ? digits.count : index(of: $0[0]) } ?? digits.count
        if digitB - digitA > 1 {
            return [digits[(digitA + digitB + 1) / 2]]
        }
        if let b, b.count > 1 { return [b[0]] }
        return [digits[digitA]] + (try midpoint(Array(a.dropFirst()), nil))
    }

    private static func index(of digit: UInt8) -> Int {
        digits.firstIndex(of: digit) ?? 0
    }

    private static func integerLength(_ head: UInt8) throws -> Int {
        switch head {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return Int(head - UInt8(ascii: "a")) + 2
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return Int(UInt8(ascii: "Z") - head) + 2
        default: throw KeyError.invalidKey(String(decoding: [head], as: UTF8.self))
        }
    }

    private static func integerPart(_ key: [UInt8]) throws -> [UInt8] {
        guard let head = key.first else { throw KeyError.invalidKey("") }
        let length = try integerLength(head)
        guard length <= key.count else { throw KeyError.invalidKey(String(decoding: key, as: UTF8.self)) }
        return Array(key[0..<length])
    }

    private static func validate(_ key: [UInt8]) throws {
        let text = String(decoding: key, as: UTF8.self)
        if key == smallestInteger { throw KeyError.invalidKey(text) }
        guard key.allSatisfy({ digits.contains($0) }) else { throw KeyError.invalidKey(text) }
        let i = try integerPart(key)
        if key.count > i.count, key.last == zero { throw KeyError.invalidKey(text) }
    }

    private static func increment(_ x: [UInt8]) -> [UInt8]? {
        let head = x[0]
        var digs = Array(x.dropFirst())
        var carry = true
        var i = digs.count - 1
        while carry && i >= 0 {
            let d = index(of: digs[i]) + 1
            if d == digits.count { digs[i] = zero } else { digs[i] = digits[d]; carry = false }
            i -= 1
        }
        guard carry else { return [head] + digs }
        if head == UInt8(ascii: "Z") { return [UInt8(ascii: "a"), zero] }
        if head == UInt8(ascii: "z") { return nil }
        let h = head + 1
        if h > UInt8(ascii: "a") { digs.append(zero) } else { digs.removeLast() }
        return [h] + digs
    }

    private static func decrement(_ x: [UInt8]) -> [UInt8]? {
        let head = x[0]
        var digs = Array(x.dropFirst())
        var borrow = true
        var i = digs.count - 1
        while borrow && i >= 0 {
            let d = index(of: digs[i]) - 1
            if d == -1 { digs[i] = digits[digits.count - 1] } else { digs[i] = digits[d]; borrow = false }
            i -= 1
        }
        guard borrow else { return [head] + digs }
        if head == UInt8(ascii: "a") { return [UInt8(ascii: "Z"), digits[digits.count - 1]] }
        if head == UInt8(ascii: "A") { return nil }
        let h = head - 1
        if h < UInt8(ascii: "Z") { digs.append(digits[digits.count - 1]) } else { digs.removeLast() }
        return [h] + digs
    }
}
