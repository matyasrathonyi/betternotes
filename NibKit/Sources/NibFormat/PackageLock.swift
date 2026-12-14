import CommonCrypto
import CryptoKit
import Foundation
import Synchronization

// Document lock: the on-disk format of a locked notebook and the one place
// every package file read and write goes through. docs/FORMAT.md, "Locked packages", is the spec.
//
// A locked package keeps its layout. `lock.json` is plaintext and holds the wrapped keys; every
// other file is an AES-256-GCM envelope (`PackageLock.seal`). Keys:
// - document key (DK): random, one per locked notebook, wraps nothing, seals the files.
// - library key (LLK): random, one per library, wraps every DK of that library.
// - the master password (PBKDF2-HMAC-SHA256) and the recovery key (HKDF-SHA256) each wrap the LLK.
// `lock.json` carries its own password and recovery wraps, so a locked notebook opens with the
// password on any device (a restored backup, a new iPad); the Keychain on this device only adds
// Face ID and the master record used to lock new notebooks.

public enum PackageLockError: Error, Sendable, Equatable {
    /// The package is locked and its key is not in memory: unlock it first.
    case locked
    /// A file of a locked package is not an envelope, or its tag does not verify (changed, damaged,
    /// or from another notebook).
    case damaged(String)
    /// The password or recovery key does not open this lock.
    case wrongPassword
    /// `lock.json` is of a newer format than this build reads.
    case newerFormat(Int)
    /// The package is already locked, or not locked, for the operation asked.
    case alreadyLocked
    case notLocked
    /// Some files are still in iCloud only: the package has to be downloaded before it is converted.
    case notDownloaded(String)
    /// Verification of the converted copy failed; the original was left untouched.
    case verificationFailed(String)
    /// The Keychain refused (status code).
    case keychain(Int32)
    /// No master password is set up on this device.
    case noMasterPassword
}

/// `lock.json`: plaintext, so the library can list a locked notebook (its id and dates) and so the
/// password opens it anywhere. It holds no content: no title (the package's file name is the
/// library's name for it), no cover, no page count.
public struct LockInfo: Codable, Sendable, Equatable {
    public static let fileName = "lock.json"
    public static let formatName = "nib.lock"
    public static let currentVersion = 1

    /// A key wrapped with a password or recovery key.
    public struct Wrap: Codable, Sendable, Equatable {
        /// `PBKDF2-HMAC-SHA256` (password) or `HKDF-SHA256` (recovery key).
        public var kdf: String
        public var salt: Data
        /// PBKDF2 rounds; 0 for HKDF.
        public var iterations: Int
        /// The library key sealed with the derived key (`PackageLock.wrap`).
        public var wrappedLibraryKey: Data

        public init(kdf: String, salt: Data, iterations: Int, wrappedLibraryKey: Data) {
            self.kdf = kdf
            self.salt = salt
            self.iterations = iterations
            self.wrappedLibraryKey = wrappedLibraryKey
        }
    }

    public var format = LockInfo.formatName
    public var version = LockInfo.currentVersion
    /// Random per lock; the associated data of every file envelope and the key ring's key.
    public var lockID: String
    /// The manifest id, so favorites, recents and tabs find the notebook while it is locked.
    public var notebookID: String
    public var createdAt: Date
    public var lockedAt: Date
    public var cipher = "AES-256-GCM"
    /// Which library key wraps the document key (Face ID works only for this device's library key).
    public var libraryKeyID: String
    /// The document key sealed with the library key.
    public var wrappedDocumentKey: Data
    public var password: Wrap
    public var recovery: Wrap?
    /// The user's password hint, shown on the unlock screen. Plaintext by nature.
    public var hint: String?

    public init(lockID: String = UUID().uuidString, notebookID: String, createdAt: Date, lockedAt: Date = Date(),
                libraryKeyID: String, wrappedDocumentKey: Data, password: Wrap, recovery: Wrap?, hint: String?) {
        self.lockID = lockID
        self.notebookID = notebookID
        self.createdAt = createdAt
        self.lockedAt = lockedAt
        self.libraryKeyID = libraryKeyID
        self.wrappedDocumentKey = wrappedDocumentKey
        self.password = password
        self.recovery = recovery
        self.hint = hint
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> LockInfo {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let info = try d.decode(LockInfo.self, from: data)
        guard info.version <= currentVersion else { throw PackageLockError.newerFormat(info.version) }
        return info
    }

    /// The `lock.json` of the package at `package`, or nil when it is not locked (or unreadable).
    public static func read(package: URL) -> LockInfo? {
        guard let data = try? Data(contentsOf: package.appending(path: fileName)) else { return nil }
        return try? decode(data)
    }
}

/// Envelopes, key wrapping and key derivation. Pure functions over CryptoKit and CommonCrypto.
public enum PackageLock {
    /// First 8 bytes of every sealed file.
    public static let magic = Data("NIBLOCK1".utf8)
    /// PBKDF2 rounds for new passwords: OWASP's 2023 figure for HMAC-SHA256 (about 0.3 to 0.6 s on
    /// an A12). Stored per wrap, so it can rise later without breaking old locks.
    public static let defaultIterations = 600_000
    /// Most PBKDF2 rounds a stored wrap may ask for: about 17 times `defaultIterations`, room to raise it later.
    /// `lock.json` is read from the notebook, so a hand-made one could otherwise ask for billions (an unlock that
    /// never ends) or more than `UInt32` holds (a crash).
    public static let maximumIterations = 10_000_000
    public static let passwordKDF = "PBKDF2-HMAC-SHA256"
    public static let recoveryKDF = "HKDF-SHA256"

    static func fileAAD(_ lockID: String) -> Data { Data("nib.lock.file.v1:\(lockID)".utf8) }
    static func documentKeyAAD(_ lockID: String) -> Data { Data("nib.lock.dk.v1:\(lockID)".utf8) }
    static func libraryKeyAAD(_ libraryKeyID: String) -> Data { Data("nib.lock.llk.v1:\(libraryKeyID)".utf8) }

    public static func isSealed(_ data: Data) -> Bool {
        data.count >= magic.count + 12 + 16 && data.prefix(magic.count) == magic
    }

    /// `magic | nonce (12) | ciphertext | tag (16)`, fresh random nonce, associated data bound to the lock.
    public static func seal(_ plaintext: Data, key: SymmetricKey, lockID: String) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: fileAAD(lockID))
        guard let combined = box.combined else { throw PackageLockError.damaged("seal") }
        return magic + combined
    }

    public static func open(_ sealed: Data, key: SymmetricKey, lockID: String, name: String = "file") throws -> Data {
        guard isSealed(sealed) else { throw PackageLockError.damaged(name) }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed.dropFirst(magic.count))
            return try AES.GCM.open(box, using: key, authenticating: fileAAD(lockID))
        } catch {
            throw PackageLockError.damaged(name)
        }
    }

    // MARK: Key wrapping

    public static func newKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    static func wrap(_ key: SymmetricKey, with kek: SymmetricKey, aad: Data) throws -> Data {
        let raw = key.withUnsafeBytes { Data($0) }
        guard let combined = try AES.GCM.seal(raw, using: kek, authenticating: aad).combined else {
            throw PackageLockError.damaged("wrap")
        }
        return combined
    }

    static func unwrap(_ wrapped: Data, with kek: SymmetricKey, aad: Data) throws -> SymmetricKey {
        do {
            let raw = try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: kek, authenticating: aad)
            guard raw.count == 32 else { throw PackageLockError.wrongPassword }
            return SymmetricKey(data: raw)
        } catch {
            throw PackageLockError.wrongPassword
        }
    }

    public static func wrapDocumentKey(_ dk: SymmetricKey, libraryKey: SymmetricKey, lockID: String) throws -> Data {
        try wrap(dk, with: libraryKey, aad: documentKeyAAD(lockID))
    }

    public static func unwrapDocumentKey(_ info: LockInfo, libraryKey: SymmetricKey) throws -> SymmetricKey {
        try unwrap(info.wrappedDocumentKey, with: libraryKey, aad: documentKeyAAD(info.lockID))
    }

    // MARK: Password and recovery key

    public static func randomBytes(_ count: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }

    /// PBKDF2-HMAC-SHA256, 32 bytes. The password is used as typed (UTF-8, normalized to NFC so the
    /// same characters typed on another keyboard derive the same key).
    public static func passwordKey(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        guard (1...maximumIterations).contains(iterations) else { throw PackageLockError.damaged("pbkdf2 rounds") }
        let pw = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var out = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { s in
            pw.withUnsafeBufferPointer { p in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     p.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                                     p.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                     &out, out.count)
            }
        }
        guard status == kCCSuccess else { throw PackageLockError.damaged("pbkdf2 \(status)") }
        return SymmetricKey(data: out)
    }

    /// Wraps the library key with a password (new random salt).
    public static func passwordWrap(_ libraryKey: SymmetricKey, libraryKeyID: String, password: String,
                                    iterations: Int = defaultIterations) throws -> LockInfo.Wrap {
        let salt = randomBytes(16)
        let kek = try passwordKey(password, salt: salt, iterations: iterations)
        return LockInfo.Wrap(kdf: passwordKDF, salt: salt, iterations: iterations,
                             wrappedLibraryKey: try wrap(libraryKey, with: kek, aad: libraryKeyAAD(libraryKeyID)))
    }

    /// The library key, or `wrongPassword`.
    public static func openPasswordWrap(_ wrap: LockInfo.Wrap, libraryKeyID: String, password: String) throws -> SymmetricKey {
        guard wrap.kdf == passwordKDF, wrap.iterations > 0 else { throw PackageLockError.wrongPassword }
        let kek = try passwordKey(password, salt: wrap.salt, iterations: wrap.iterations)
        return try unwrap(wrap.wrappedLibraryKey, with: kek, aad: libraryKeyAAD(libraryKeyID))
    }

    /// A new recovery key: 160 random bits as 32 Crockford base32 characters in groups of four
    /// (`ABCD-EFGH-...`). It is shown once and never stored in readable form.
    public static func newRecoveryKey() -> String {
        let bits = randomBytes(20)
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        var chars: [Character] = []
        var buffer = 0, count = 0
        for byte in bits {
            buffer = (buffer << 8) | Int(byte)
            count += 8
            while count >= 5 {
                chars.append(alphabet[(buffer >> (count - 5)) & 31])
                count -= 5
            }
        }
        return stride(from: 0, to: chars.count, by: 4).map { String(chars[$0..<min($0 + 4, chars.count)]) }
            .joined(separator: "-")
    }

    /// The recovery key as typed: dashes and spaces dropped, upper case, O read as 0 and I or L as 1.
    public static func normalizeRecoveryKey(_ typed: String) -> String {
        String(typed.uppercased().compactMap { c -> Character? in
            switch c {
            case "-", " ", "\n", "\t": nil
            case "O": "0"
            case "I", "L": "1"
            default: c
            }
        })
    }

    static func recoveryKEK(_ recoveryKey: String, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(normalizeRecoveryKey(recoveryKey).utf8)),
                               salt: salt, info: Data("nib.lock.recovery.v1".utf8), outputByteCount: 32)
    }

    public static func recoveryWrap(_ libraryKey: SymmetricKey, libraryKeyID: String, recoveryKey: String) throws -> LockInfo.Wrap {
        let salt = randomBytes(16)
        return LockInfo.Wrap(kdf: recoveryKDF, salt: salt, iterations: 0,
                             wrappedLibraryKey: try wrap(libraryKey, with: recoveryKEK(recoveryKey, salt: salt),
                                                         aad: libraryKeyAAD(libraryKeyID)))
    }

    public static func openRecoveryWrap(_ wrap: LockInfo.Wrap, libraryKeyID: String, recoveryKey: String) throws -> SymmetricKey {
        guard wrap.kdf == recoveryKDF else { throw PackageLockError.wrongPassword }
        return try unwrap(wrap.wrappedLibraryKey, with: recoveryKEK(recoveryKey, salt: wrap.salt),
                          aad: libraryKeyAAD(libraryKeyID))
    }
}

/// Document keys of unlocked notebooks, in memory only, by lock id. Never written anywhere.
public final class PackageKeyRing: Sendable {
    public static let shared = PackageKeyRing()
    private let keys = Mutex<[String: SymmetricKey]>([:])

    public init() {}

    public func insert(_ key: SymmetricKey, for lockID: String) { keys.withLock { $0[lockID] = key } }
    public func remove(_ lockID: String) { keys.withLock { _ = $0.removeValue(forKey: lockID) } }
    public func removeAll() { keys.withLock { $0.removeAll() } }
    public func key(for lockID: String) -> SymmetricKey? { keys.withLock { $0[lockID] } }
    public func contains(_ lockID: String) -> Bool { keys.withLock { $0[lockID] != nil } }
    public var unlockedIDs: Set<String> { keys.withLock { Set($0.keys) } }
}

/// Every read and write of a file inside a notebook package goes through here (the hooks in
/// `PackageIO.writeFile`, `NotebookPackage` and the renderers). Outside a locked package it is a
/// plain read and write; inside one it seals and opens envelopes with the key in the ring, and
/// refuses (`locked`) without it, so plaintext is never written into a locked package and
/// ciphertext is never handed to a decoder.
public enum PackageFiles {
    /// The notebook package that contains `url` (the nearest `.nibnote` folder at or above it).
    public static func packageRoot(of url: URL) -> URL? {
        var u = url.standardizedFileURL
        while u.pathComponents.count > 1 {
            if u.pathExtension.lowercased() == NibFormat.packageExtension { return u }
            u = u.deletingLastPathComponent()
        }
        return nil
    }

    /// The lock of the package containing `url`, or nil when that package is not locked.
    public static func lock(containing url: URL) -> LockInfo? {
        guard let root = packageRoot(of: url) else { return nil }
        let file = root.appending(path: LockInfo.fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        // An unreadable lock.json still means "locked": callers then refuse instead of writing plaintext.
        return LockInfo.read(package: root) ?? LockInfo(lockID: "", notebookID: "", createdAt: .distantPast,
                                                        libraryKeyID: "", wrappedDocumentKey: Data(),
                                                        password: .init(kdf: "", salt: Data(), iterations: 0,
                                                                        wrappedLibraryKey: Data()),
                                                        recovery: nil, hint: nil)
    }

    /// True when `url` is inside a locked package (whether or not it is unlocked now).
    public static func isLocked(_ url: URL) -> Bool {
        guard let root = packageRoot(of: url) else { return false }
        return FileManager.default.fileExists(atPath: root.appending(path: LockInfo.fileName).path)
    }

    /// True when `url` is inside a locked package whose key is not in memory.
    public static func needsUnlock(_ url: URL, ring: PackageKeyRing = .shared) -> Bool {
        guard let lock = lock(containing: url) else { return false }
        return !ring.contains(lock.lockID)
    }

    /// Throws `locked` when the package at `url` is locked and not unlocked.
    public static func checkReadable(_ url: URL, ring: PackageKeyRing = .shared) throws {
        if needsUnlock(url, ring: ring) { throw PackageLockError.locked }
    }

    private static func isLockFile(_ url: URL, root: URL) -> Bool {
        url.standardizedFileURL.path == root.appending(path: LockInfo.fileName).standardizedFileURL.path
    }

    /// The file's bytes, opened when it is in a locked package. Empty files stay empty (callers
    /// treat them as missing), so a half-downloaded or truncated file is never "decrypted".
    public static func read(_ url: URL, ring: PackageKeyRing = .shared) throws -> Data {
        let data = try Data(contentsOf: url)
        guard let root = packageRoot(of: url), !isLockFile(url, root: root), let lock = lock(containing: url) else {
            return data
        }
        guard !data.isEmpty else { return data }
        guard let key = ring.key(for: lock.lockID) else { throw PackageLockError.locked }
        return try PackageLock.open(data, key: key, lockID: lock.lockID, name: url.lastPathComponent)
    }

    /// What to write to `url`: `data` itself, or its envelope when `url` is in a locked package.
    public static func sealed(_ data: Data, for url: URL, ring: PackageKeyRing = .shared) throws -> Data {
        guard let root = packageRoot(of: url), !isLockFile(url, root: root), let lock = lock(containing: url) else {
            return data
        }
        guard let key = ring.key(for: lock.lockID) else { throw PackageLockError.locked }
        return try PackageLock.seal(data, key: key, lockID: lock.lockID)
    }

    /// `data` sealed with the key of the package at `package` when it is locked, for copies written
    /// outside the package (Recovered pages): they stay as protected as the notebook.
    public static func sealedForCopy(_ data: Data, of package: URL, ring: PackageKeyRing = .shared) throws -> Data {
        guard let lock = lock(containing: package.appending(path: NibFormat.manifestFileName)) else { return data }
        guard let key = ring.key(for: lock.lockID) else { throw PackageLockError.locked }
        return try PackageLock.seal(data, key: key, lockID: lock.lockID)
    }
}
