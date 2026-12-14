import Foundation
import NibInkFile

/// What NibStore knows about PencilKit ink files without linking PencilKit. No package stores them any more: notebook
/// pages are Nib's own ink file since format version 3, whiteboard tiles and study card ink
/// too (`PageInkFile`). Kept for the data-safety probes.
///
/// Measured on macOS 27.2 with `PKDrawing.dataRepresentation()`:
/// every drawing starts with `77 72 64 f0 01 00 08 00` ("wrd" then a version and length);
/// an empty drawing, and a drawing whose strokes were all erased, is 42 bytes. `PKDrawing(data:)`
/// accepts text and zero-filled files without throwing and returns zero strokes, so a missing header
/// is the only reliable sign of a damaged file that PencilKit would read as blank.
public enum InkFile {
    /// The first bytes of every PencilKit drawing: ASCII `wrd`.
    public static let header: [UInt8] = [0x77, 0x72, 0x64]
    /// A file at most this large may legitimately decode to zero strokes (an empty drawing is 42 bytes).
    public static let emptyDrawingAllowance = 128

    public static func hasHeader(_ data: Data) -> Bool { data.starts(with: header) }

    /// Why a non-empty ink file must not be treated as a writable page, or nil when it looks sound.
    static func damage(of data: Data, validator: InkValidator?) -> InkDamage? {
        check(data, validator: validator).damage
    }

    /// `damage(of:validator:)` plus, when the file is sound, the validator's decoded value of exactly
    /// `data`. A damaged file never hands back a payload.
    static func check(_ data: Data, validator: InkValidator?) -> (damage: InkDamage?, payload: (any Sendable)?) {
        guard !data.isEmpty else { return (.empty, nil) }
        guard hasHeader(data) else { return (.missingHeader, nil) }
        guard let validator else { return (nil, nil) }
        do {
            let decoded = try validator.decode(data)
            if decoded.strokes == 0 && data.count > emptyDrawingAllowance {
                return (.decodedEmpty(bytes: data.count), nil)
            }
            return (nil, decoded.payload)
        } catch {
            return (.undecodable(String(describing: error)), nil)
        }
    }
}

/// What `loadPage` checks in a notebook page's ink file (`ink/<pageID>.nibink`, FORMAT.md section 6 rule 7), and
/// `loadBoard` in a whiteboard tile (`boards/<id>/ink/<tx>_<ty>.nibink`, section 10, without a validator):
/// the magic, the versions, the lengths and the CRC32C over the whole file (`NibInkFile.header`), then the
/// validator's full decode. A file that fails is damaged: the page is read-only, never written over, and a copy is
/// kept in Quarantine. Unlike PencilKit data, a sound file that decodes to zero strokes is a valid empty page: the
/// checksum, not its size, says whether bytes were lost.
public enum PageInkFile {
    /// Thrown by a page validator for a file this build reads but must not write back: parts it cannot keep
    /// (extension blocks) would be lost. The page is `newerInk`, like a file of a newer format version.
    public struct NeedsNewerReader: Error, Sendable {
        public let formatVersion: Int
        public init(formatVersion: Int) { self.formatVersion = formatVersion }
    }

    /// Why a non-empty page ink file must not be treated as a writable page, or nil when it is sound.
    static func damage(of data: Data, validator: InkValidator?) -> InkDamage? {
        check(data, validator: validator).damage
    }

    /// `damage(of:validator:)` plus, when the file is sound, the validator's decoded value of exactly `data`.
    static func check(_ data: Data, validator: InkValidator?) -> (damage: InkDamage?, payload: (any Sendable)?) {
        guard !data.isEmpty else { return (.empty, nil) }
        let header: NibInkFile.Header
        do {
            header = try NibInkFile.header(data)
        } catch {
            return (InkDamage(error), nil)
        }
        // A newer format this build can read (its `minReaderVersion` allows it) may hold parts this build cannot write
        // back (FORMAT.md section 15): read-only, never rewritten.
        if header.formatVersion > NibInkFile.formatVersion { return (.newerVersion(Int(header.formatVersion)), nil) }
        guard let validator else { return (nil, nil) }
        do {
            return (nil, try validator.decode(data).payload)
        } catch let error as NibInkFile.Failure {
            return (InkDamage(error), nil)
        } catch let error as NeedsNewerReader {
            return (.newerVersion(error.formatVersion), nil)
        } catch {
            return (.undecodable(String(describing: error)), nil)
        }
    }
}

/// Why a page was marked unreadable on load.
public enum InkDamage: Sendable, Equatable {
    case empty
    /// Non-empty, but not the expected kind of ink file: no `NIBI` magic for a page or whiteboard tile (`.nibink`),
    /// no `wrd` header for PencilKit data.
    case missingHeader
    /// The validator threw (a page: the file's body did not decode).
    case undecodable(String)
    /// PencilKit data only: decoded to zero strokes although the file is larger than an empty drawing.
    case decodedEmpty(bytes: Int)
    /// A page's ink file ends early.
    case truncated
    /// A page's ink file does not match its CRC32C: bytes changed or were lost.
    case checksum
    /// A page's ink file needs a newer reader (`minReaderVersion` above this build's), or is of a newer format or
    /// holds extension blocks this build would lose on a save. Shown as `newerInk`.
    case newerVersion(Int)

    init(_ failure: NibInkFile.Failure) {
        switch failure {
        case .notNibInk: self = .missingHeader
        case .truncated: self = .truncated
        case .checksum: self = .checksum
        case .newerVersion(let v): self = .newerVersion(Int(v))
        case .corrupt(let why): self = .undecodable(why)
        }
    }
}

/// Decodes a page's ink inside `loadPage`, so a page that decodes to nothing can never become a
/// writable blank page. NibStore does not link PencilKit; the app passes one that wraps
/// `PKDrawing(data:)` and returns `strokes.count`. Runs on the package's IO queue, off the main actor.
///
/// The `decode` form also returns the decoded value, which `loadPageDecoded` and
/// `loadPageContent` hand back with the bytes it was decoded from, so the app does not decode them again.
/// NibStore never looks inside the payload; the app casts it back to its own type.
public struct InkValidator: Sendable {
    public let decode: @Sendable (Data) throws -> (strokes: Int, payload: (any Sendable)?)

    public init(strokeCount: @escaping @Sendable (Data) throws -> Int) {
        self.decode = { data in (try strokeCount(data), nil) }
    }

    private init(decode: @escaping @Sendable (Data) throws -> (strokes: Int, payload: (any Sendable)?)) {
        self.decode = decode
    }

    /// A validator that keeps its decoded value. A static function rather than a second initializer, so
    /// `InkValidator { ... }` with a trailing closure still means `init(strokeCount:)`.
    public static func decoding(
        _ decode: @escaping @Sendable (Data) throws -> (strokes: Int, payload: (any Sendable)?)
    ) -> InkValidator {
        InkValidator(decode: decode)
    }

    /// The stroke count alone, for callers of the original form.
    public var strokeCount: @Sendable (Data) throws -> Int {
        let decode = self.decode
        return { data in try decode(data).strokes }
    }
}
