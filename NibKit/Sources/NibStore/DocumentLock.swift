import CryptoKit
import Foundation
import LocalAuthentication
import NibFormat
import Security
import Synchronization

/// The master password on this device: the library key wrapped with the password and the recovery
/// key, kept in the Keychain (`WhenUnlockedThisDeviceOnly`). It never holds the library key itself.
public struct MasterLock: Codable, Sendable, Equatable {
    public var libraryKeyID: String
    public var password: LockInfo.Wrap
    public var recovery: LockInfo.Wrap?
    public var hint: String?
    public var useBiometrics: Bool
    public var createdAt: Date

    public init(libraryKeyID: String, password: LockInfo.Wrap, recovery: LockInfo.Wrap?, hint: String?,
                useBiometrics: Bool, createdAt: Date = Date()) {
        self.libraryKeyID = libraryKeyID
        self.password = password
        self.recovery = recovery
        self.hint = hint
        self.useBiometrics = useBiometrics
        self.createdAt = createdAt
    }
}

/// Where the master record and the Face ID copy of the library key live. The Keychain in the app,
/// memory in tests (the data protection Keychain needs a signed app).
public protocol LockSecretStore: Sendable {
    func loadMaster() throws -> MasterLock?
    func saveMaster(_ master: MasterLock) throws
    func deleteMaster() throws
    /// Saves the library key behind Face ID or Touch ID (`biometryCurrentSet`: a new enrolled face
    /// or finger invalidates it, and the password is needed again).
    func saveBiometricKey(_ key: SymmetricKey, libraryKeyID: String) throws
    /// Asks for Face ID or Touch ID and returns the library key; nil when there is none.
    func loadBiometricKey(libraryKeyID: String, reason: String) async throws -> SymmetricKey?
    func deleteBiometricKey(libraryKeyID: String) throws
}

/// The Keychain, this device only. Two generic-password items under service `app.nib.lock`:
/// `master` (JSON of `MasterLock`) and `biometric.<libraryKeyID>` (32 key bytes behind biometry).
public final class KeychainLockStore: LockSecretStore {
    public static let service = "app.nib.lock"
    public init() {}

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account,
         kSecUseDataProtectionKeychain as String: true]
    }

    public func loadMaster() throws -> MasterLock? {
        var q = base("master")
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw PackageLockError.keychain(status) }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(MasterLock.self, from: data)
    }

    public func saveMaster(_ master: MasterLock) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        let data = try e.encode(master)
        let update = SecItemUpdate(base("master") as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw PackageLockError.keychain(update) }
        var add = base("master")
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw PackageLockError.keychain(status) }
    }

    public func deleteMaster() throws {
        let status = SecItemDelete(base("master") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PackageLockError.keychain(status) }
    }

    public func saveBiometricKey(_ key: SymmetricKey, libraryKeyID: String) throws {
        try deleteBiometricKey(libraryKeyID: libraryKeyID)
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet, &error) else {
            throw PackageLockError.keychain(errSecParam)
        }
        var add = base("biometric.\(libraryKeyID)")
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessControl as String] = access
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw PackageLockError.keychain(status) }
    }

    public func loadBiometricKey(libraryKeyID: String, reason: String) async throws -> SymmetricKey? {
        let account = "biometric.\(libraryKeyID)"
        let query = Unchecked(value: base(account))
        // SecItemCopyMatching blocks while Face ID runs: off the caller's thread.
        return try await Task.detached(priority: .userInitiated) { () throws -> SymmetricKey? in
            let context = LAContext()
            context.localizedFallbackTitle = "Use Password"
            var q = query.value
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            q[kSecUseAuthenticationContext as String] = context
            q[kSecUseOperationPrompt as String] = reason
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            if status == errSecItemNotFound || status == errSecUserCanceled || status == errSecAuthFailed { return nil }
            guard status == errSecSuccess, let data = out as? Data, data.count == 32 else {
                throw PackageLockError.keychain(status)
            }
            return SymmetricKey(data: data)
        }.value
    }

    public func deleteBiometricKey(libraryKeyID: String) throws {
        let status = SecItemDelete(base("biometric.\(libraryKeyID)") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PackageLockError.keychain(status) }
    }
}

/// In memory, for tests. `biometricKeyOverride` simulates a Face ID match (or a cancel with nil).
public final class MemoryLockStore: LockSecretStore {
    private let state = Mutex<(master: MasterLock?, bio: [String: SymmetricKey])>((nil, [:]))
    public init() {}
    public func loadMaster() throws -> MasterLock? { state.withLock { $0.master } }
    public func saveMaster(_ master: MasterLock) throws { state.withLock { $0.master = master } }
    public func deleteMaster() throws { state.withLock { $0.master = nil } }
    public func saveBiometricKey(_ key: SymmetricKey, libraryKeyID: String) throws {
        state.withLock { $0.bio[libraryKeyID] = key }
    }
    public func loadBiometricKey(libraryKeyID: String, reason: String) async throws -> SymmetricKey? {
        state.withLock { $0.bio[libraryKeyID] }
    }
    public func deleteBiometricKey(libraryKeyID: String) throws {
        state.withLock { _ = $0.bio.removeValue(forKey: libraryKeyID) }
    }
}

/// Locking, unlocking and removing the lock of notebook packages, and the master password.
/// Docs: FORMAT.md "Locked packages".
public enum DocumentLock {
    // MARK: Master password

    /// Creates the master password: a new library key wrapped with the password and a new recovery
    /// key. Returns the record (already saved), the library key and the recovery key to show once.
    public static func setUp(password: String, hint: String?, useBiometrics: Bool, store: any LockSecretStore,
                             iterations: Int = PackageLock.defaultIterations) throws
        -> (master: MasterLock, libraryKey: SymmetricKey, recoveryKey: String) {
        let llk = PackageLock.newKey()
        let id = UUID().uuidString
        let recoveryKey = PackageLock.newRecoveryKey()
        let master = MasterLock(libraryKeyID: id,
                                password: try PackageLock.passwordWrap(llk, libraryKeyID: id, password: password,
                                                                       iterations: iterations),
                                recovery: try PackageLock.recoveryWrap(llk, libraryKeyID: id, recoveryKey: recoveryKey),
                                hint: hint.flatMap { $0.isEmpty ? nil : $0 }, useBiometrics: false)
        try store.saveMaster(master)
        var saved = master
        if useBiometrics, (try? store.saveBiometricKey(llk, libraryKeyID: id)) != nil {
            saved.useBiometrics = true
            try store.saveMaster(saved)
        }
        return (saved, llk, recoveryKey)
    }

    /// The library key from the master password, or `wrongPassword`.
    public static func libraryKey(password: String, store: any LockSecretStore) throws -> SymmetricKey {
        guard let master = try store.loadMaster() else { throw PackageLockError.noMasterPassword }
        return try PackageLock.openPasswordWrap(master.password, libraryKeyID: master.libraryKeyID, password: password)
    }

    /// The library key from Face ID or Touch ID; nil when cancelled, failed or not set up.
    public static func libraryKeyWithBiometrics(reason: String, store: any LockSecretStore) async throws -> SymmetricKey? {
        guard let master = try store.loadMaster(), master.useBiometrics else { return nil }
        return try await store.loadBiometricKey(libraryKeyID: master.libraryKeyID, reason: reason)
    }

    /// New password for the same library key. Locked notebooks keep working; call `rewrap` on each
    /// so their `lock.json` opens with the new password too (old copies elsewhere, such as backups,
    /// still open with the password they were made with).
    public static func changePassword(libraryKey: SymmetricKey, newPassword: String, hint: String?,
                                      store: any LockSecretStore,
                                      iterations: Int = PackageLock.defaultIterations) throws -> MasterLock {
        guard var master = try store.loadMaster() else { throw PackageLockError.noMasterPassword }
        master.password = try PackageLock.passwordWrap(libraryKey, libraryKeyID: master.libraryKeyID,
                                                       password: newPassword, iterations: iterations)
        master.hint = hint.flatMap { $0.isEmpty ? nil : $0 }
        try store.saveMaster(master)
        return master
    }

    /// The library key from the recovery key, or `wrongPassword`.
    public static func libraryKey(recoveryKey: String, store: any LockSecretStore) throws -> SymmetricKey {
        guard let master = try store.loadMaster() else { throw PackageLockError.noMasterPassword }
        guard let wrap = master.recovery else { throw PackageLockError.wrongPassword }
        return try PackageLock.openRecoveryWrap(wrap, libraryKeyID: master.libraryKeyID, recoveryKey: recoveryKey)
    }

    /// A new recovery key for the same library key (the old one stops working for this device's
    /// record; `rewrap` updates the notebooks).
    public static func newRecoveryKey(libraryKey: SymmetricKey, store: any LockSecretStore) throws -> (MasterLock, String) {
        guard var master = try store.loadMaster() else { throw PackageLockError.noMasterPassword }
        let key = PackageLock.newRecoveryKey()
        master.recovery = try PackageLock.recoveryWrap(libraryKey, libraryKeyID: master.libraryKeyID, recoveryKey: key)
        try store.saveMaster(master)
        return (master, key)
    }

    public static func setBiometrics(_ on: Bool, libraryKey: SymmetricKey?, store: any LockSecretStore) throws -> MasterLock {
        guard var master = try store.loadMaster() else { throw PackageLockError.noMasterPassword }
        if on {
            guard let libraryKey else { throw PackageLockError.locked }
            try store.saveBiometricKey(libraryKey, libraryKeyID: master.libraryKeyID)
        } else {
            try store.deleteBiometricKey(libraryKeyID: master.libraryKeyID)
        }
        master.useBiometrics = on
        try store.saveMaster(master)
        return master
    }

    /// Removes the master password. Only when no notebook is locked with it any more (the caller
    /// checks the library), or those notebooks would need the forgotten password forever.
    public static func turnOff(store: any LockSecretStore) throws {
        if let master = try store.loadMaster() { try store.deleteBiometricKey(libraryKeyID: master.libraryKeyID) }
        try store.deleteMaster()
    }

    // MARK: Unlock

    /// Unlocks with the library key (Face ID, or a password already checked): puts the document
    /// key in the ring. Throws `wrongPassword` when this notebook was locked with another library key.
    @discardableResult
    public static func unlock(_ package: URL, libraryKey: SymmetricKey, ring: PackageKeyRing = .shared) throws -> LockInfo {
        guard let info = LockInfo.read(package: package) else { throw PackageLockError.notLocked }
        ring.insert(try PackageLock.unwrapDocumentKey(info, libraryKey: libraryKey), for: info.lockID)
        return info
    }

    /// Unlocks with the password, using the notebook's own wrap (works for a notebook locked on
    /// another device or before a password change). Returns the library key it opened.
    @discardableResult
    public static func unlock(_ package: URL, password: String, ring: PackageKeyRing = .shared) throws -> SymmetricKey {
        guard let info = LockInfo.read(package: package) else { throw PackageLockError.notLocked }
        let llk = try PackageLock.openPasswordWrap(info.password, libraryKeyID: info.libraryKeyID, password: password)
        ring.insert(try PackageLock.unwrapDocumentKey(info, libraryKey: llk), for: info.lockID)
        return llk
    }

    @discardableResult
    public static func unlock(_ package: URL, recoveryKey: String, ring: PackageKeyRing = .shared) throws -> SymmetricKey {
        guard let info = LockInfo.read(package: package), let wrap = info.recovery else { throw PackageLockError.notLocked }
        let llk = try PackageLock.openRecoveryWrap(wrap, libraryKeyID: info.libraryKeyID, recoveryKey: recoveryKey)
        ring.insert(try PackageLock.unwrapDocumentKey(info, libraryKey: llk), for: info.lockID)
        return llk
    }

    /// Drops the notebook's key from memory: it is locked again.
    public static func relock(_ package: URL, ring: PackageKeyRing = .shared) {
        if let info = LockInfo.read(package: package) { ring.remove(info.lockID) }
    }

    // MARK: Lock and remove lock

    /// Encrypts the package in place: every file is sealed into a copy next to it (same volume, the
    /// system's replacement folder), the copy is opened and compared file by file with the
    /// original, and only then swapped in with `replaceItemAt` under one coordinated write. Any
    /// failure before the swap leaves the original untouched and deletes the copy. The document key
    /// stays in `ring` (the notebook is unlocked until `relock`).
    @discardableResult
    public static func lock(_ package: URL, libraryKey: SymmetricKey, master: MasterLock,
                            io: PackageIO = PackageIO(label: "nib.lock"), ring: PackageKeyRing = .shared) async throws -> LockInfo {
        try await io.write(package, options: .forReplacing, timeout: .seconds(600)) { pkg in
            guard LockInfo.read(package: pkg) == nil,
                  !FileManager.default.fileExists(atPath: pkg.appending(path: LockInfo.fileName).path) else {
                throw PackageLockError.alreadyLocked
            }
            let manifest = try NibJSON.decode(Manifest.self, from: Data(contentsOf: pkg.appending(path: NibFormat.manifestFileName)))
            let dk = PackageLock.newKey()
            let lockID = UUID().uuidString
            let info = LockInfo(lockID: lockID, notebookID: manifest.id, createdAt: manifest.createdAt,
                                libraryKeyID: master.libraryKeyID,
                                wrappedDocumentKey: try PackageLock.wrapDocumentKey(dk, libraryKey: libraryKey, lockID: lockID),
                                password: master.password, recovery: master.recovery, hint: master.hint)
            // The wraps in the master record must open with this library key (a stale record would
            // lock the notebook with a password nobody knows).
            _ = try PackageLock.unwrapDocumentKey(info, libraryKey: libraryKey)
            try convert(pkg, io: io, lockData: try info.encoded(),
                        transform: { data, _ in try PackageLock.seal(data, key: dk, lockID: lockID) },
                        verify: { original, converted, name in
                            try PackageLock.open(converted, key: dk, lockID: lockID, name: name) == original
                        })
            ring.insert(dk, for: lockID)
            return info
        }
    }

    /// Decrypts the package in place (the same copy, verify and swap as `lock`). The notebook must
    /// be unlocked (its key in `ring`).
    public static func removeLock(_ package: URL, io: PackageIO = PackageIO(label: "nib.lock"),
                                  ring: PackageKeyRing = .shared) async throws {
        try await io.write(package, options: .forReplacing, timeout: .seconds(600)) { pkg in
            guard let info = LockInfo.read(package: pkg) else { throw PackageLockError.notLocked }
            guard let dk = ring.key(for: info.lockID) else { throw PackageLockError.locked }
            try convert(pkg, io: io, lockData: nil,
                        transform: { data, name in try PackageLock.open(data, key: dk, lockID: info.lockID, name: name) },
                        verify: { original, converted, name in
                            try PackageLock.open(original, key: dk, lockID: info.lockID, name: name) == converted
                        })
            ring.remove(info.lockID)
        }
    }

    /// Replaces the password and recovery wraps (and hint) in a locked notebook's `lock.json` with
    /// the master record's, after a password change. The document key and files are unchanged.
    /// Skips notebooks of another library key (they keep their own password).
    public static func rewrap(_ package: URL, master: MasterLock, io: PackageIO = PackageIO(label: "nib.lock")) async throws {
        try await io.write(package, options: .forMerging) { pkg in
            guard var info = LockInfo.read(package: pkg) else { throw PackageLockError.notLocked }
            guard info.libraryKeyID == master.libraryKeyID else { return }
            info.password = master.password
            info.recovery = master.recovery
            info.hint = master.hint
            try io.writeFile(try info.encoded(), to: pkg.appending(path: LockInfo.fileName))
        }
    }

    /// Gives a locked copy (Duplicate) its new notebook id in `lock.json`.
    static func setNotebookID(_ id: String, createdAt: Date, in package: URL, io: PackageIO) throws {
        guard var info = LockInfo.read(package: package) else { return }
        info.notebookID = id
        info.createdAt = createdAt
        try io.writeFile(try info.encoded(), to: package.appending(path: LockInfo.fileName))
    }

    // MARK: Derived data

    /// After locking: what Nib derived from the notebook in plaintext outside the package.
    /// Snapshots and quarantined files are sealed with the same key (kept as history, unreadable
    /// without it; a snapshot that cannot be converted is deleted). Recovered pages are deleted.
    /// In each of `searchIndexFolders` the notebook's index (`<id>.json`) and the PDF text cache
    /// (`pdf-text/`) go; each of `contentCaches` goes whole (content addressed, so one notebook's
    /// entries cannot be told apart). All of those rebuild.
    public static func protectDerivedData(notebookID: String, package: URL, root: StorageRoot,
                                          searchIndexFolders: [URL], contentCaches: [URL],
                                          ring: PackageKeyRing = .shared) {
        let fm = FileManager.default
        let folderName = NameRules.sanitize(notebookID)
        if let info = LockInfo.read(package: package), let dk = ring.key(for: info.lockID) {
            let seal: (Data, String) throws -> Data = { data, _ in try PackageLock.seal(data, key: dk, lockID: info.lockID) }
            let check: (Data, Data, String) throws -> Bool = { o, c, n in
                try PackageLock.open(c, key: dk, lockID: info.lockID, name: n) == o
            }
            let snaps = root.snapshots.appending(path: folderName, directoryHint: .isDirectory)
            for folder in (try? fm.contentsOfDirectory(at: snaps, includingPropertiesForKeys: nil)) ?? [] {
                for copy in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                where copy.pathExtension == NibFormat.packageExtension
                    && !fm.fileExists(atPath: copy.appending(path: LockInfo.fileName).path) {
                    do {
                        try convert(copy, io: nil, lockData: try info.encoded(), transform: seal, verify: check)
                    } catch {
                        try? fm.removeItem(at: folder)
                    }
                }
            }
            let quarantine = root.quarantine.appending(path: folderName, directoryHint: .isDirectory)
            for file in (try? fm.contentsOfDirectory(at: quarantine, includingPropertiesForKeys: nil)) ?? [] {
                guard let data = try? Data(contentsOf: file), !data.isEmpty, !PackageLock.isSealed(data) else { continue }
                if (try? writeChecked(try seal(data, ""), to: file)) == nil { try? fm.removeItem(at: file) }
            }
        }
        try? fm.removeItem(at: root.recovered.appending(path: folderName, directoryHint: .isDirectory))
        let safe = String(notebookID.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
        for folder in searchIndexFolders {
            try? fm.removeItem(at: folder.appending(path: safe + ".json"))
            try? fm.removeItem(at: folder.appending(path: "pdf-text", directoryHint: .isDirectory))
        }
        for folder in contentCaches { try? fm.removeItem(at: folder) }
    }

    // MARK: Conversion

    /// Rewrites every file of `pkg` through `transform` into a sibling copy, verifies each with
    /// `verify(original, converted, name)`, then swaps the copy in. `lockData` nil drops `lock.json`
    /// (remove lock), otherwise it is written as the copy's `lock.json`. `io` only supplies the fault
    /// hook (tests); writes are checked atomic writes. Call inside a coordinated write of `pkg`.
    static func convert(_ pkg: URL, io: PackageIO?, lockData: Data?,
                        transform: (Data, String) throws -> Data,
                        verify: (Data, Data, String) throws -> Bool) throws {
        let fm = FileManager.default
        let files = try listing(pkg)
        if let ph = files.dirs.first(where: { Placeholder.realName(($0 as NSString).lastPathComponent) != nil })
            ?? files.files.first(where: { Placeholder.realName(($0 as NSString).lastPathComponent) != nil }) {
            throw PackageLockError.notDownloaded(ph)
        }
        let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: pkg, create: true)
        defer { try? fm.removeItem(at: scratch) }
        let copy = scratch.appending(path: pkg.lastPathComponent, directoryHint: .isDirectory)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        for dir in files.dirs {
            try fm.createDirectory(at: copy.appending(path: dir, directoryHint: .isDirectory), withIntermediateDirectories: true)
        }
        func put(_ data: Data, _ rel: String) throws {
            let url = copy.appending(path: rel)
            if let io { try io.faults?.beforeWrite(url) }
            if data.isEmpty { try data.write(to: url, options: .atomic) } else { try writeChecked(data, to: url) }
        }
        for rel in files.files where rel != LockInfo.fileName {
            let data = try Data(contentsOf: pkg.appending(path: rel))
            try put(data.isEmpty ? data : transform(data, rel), rel)
        }
        if let lockData { try put(lockData, LockInfo.fileName) }

        // Verify the copy as written on disk: the same files, each opening to the same content.
        let written = try listing(copy)
        let expected = Set(files.files.filter { $0 != LockInfo.fileName } + (lockData == nil ? [] : [LockInfo.fileName]))
        guard Set(written.files) == expected else { throw PackageLockError.verificationFailed("file list") }
        for rel in files.files where rel != LockInfo.fileName {
            let original = try Data(contentsOf: pkg.appending(path: rel))
            let converted = try Data(contentsOf: copy.appending(path: rel))
            if original.isEmpty && converted.isEmpty { continue }
            guard (try? verify(original, converted, rel)) == true else { throw PackageLockError.verificationFailed(rel) }
        }
        if let lockData, try Data(contentsOf: copy.appending(path: LockInfo.fileName)) != lockData {
            throw PackageLockError.verificationFailed(LockInfo.fileName)
        }
        if let io { try io.faults?.beforeWrite(pkg) }
        _ = try fm.replaceItemAt(pkg, withItemAt: copy, backupItemName: nil, options: [])
    }

    /// Relative paths of every regular file and folder under `pkg`, hidden ones included.
    static func listing(_ pkg: URL) throws -> (files: [String], dirs: [String]) {
        let fm = FileManager.default
        let base = pkg.standardizedFileURL.resolvingSymlinksInPath().path
        guard let walker = fm.enumerator(at: pkg, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey]) else {
            throw PackageLockError.verificationFailed("listing")
        }
        var files: [String] = [], dirs: [String] = []
        for case let url as URL in walker {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(base + "/") else { continue }
            let rel = String(path.dropFirst(base.count + 1))
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values.isDirectory == true { dirs.append(rel) } else if values.isRegularFile == true { files.append(rel) }
        }
        return (files.sorted(), dirs.sorted())
    }
}
