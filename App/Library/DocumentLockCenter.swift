import CryptoKit
import LocalAuthentication
import SwiftUI
import NibFormat
import NibStore

/// The master password and Face ID on this device. One per app: the
/// Keychain record is per device, the unlocked notebook keys live in `PackageKeyRing.shared`.
/// Password work (PBKDF2, about half a second on purpose) runs off the main thread.
@MainActor @Observable
final class DocumentLockCenter {
    static let shared = DocumentLockCenter()

    @ObservationIgnored let secrets: any LockSecretStore
    private(set) var master: MasterLock?
    /// "Face ID", "Touch ID", "Optic ID", or nil when the device has no enrolled biometrics.
    private(set) var biometryName: String?

    init(secrets: (any LockSecretStore)? = nil) {
        #if DEBUG
        // UI tests: a fresh in-memory master password per launch (the simulator Keychain outlives
        // test runs), so every run starts from "no password".
        if ProcessInfo.processInfo.arguments.contains("-NibLockMemoryStore") {
            self.secrets = secrets ?? MemoryLockStore()
            refresh()
            return
        }
        #endif
        self.secrets = secrets ?? KeychainLockStore()
        refresh()
    }

    func refresh() {
        master = try? secrets.loadMaster()
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            switch context.biometryType {
            case .faceID: biometryName = "Face ID"
            case .touchID: biometryName = "Touch ID"
            case .opticID: biometryName = "Optic ID"
            default: biometryName = nil
            }
        } else {
            biometryName = nil
        }
    }

    var hasMasterPassword: Bool { master != nil }
    var usesBiometrics: Bool { master?.useBiometrics == true && biometryName != nil }

    // MARK: Master password

    /// Creates the master password; returns the library key and the recovery key to show once.
    func setUp(password: String, hint: String, useBiometrics: Bool) async throws -> (SymmetricKey, String) {
        let secrets = secrets
        let result = try await Task.detached(priority: .userInitiated) {
            try DocumentLock.setUp(password: password, hint: hint, useBiometrics: useBiometrics, store: secrets)
        }.value
        refresh()
        return (result.libraryKey, result.recoveryKey)
    }

    func libraryKey(password: String) async throws -> SymmetricKey {
        let secrets = secrets
        return try await Task.detached(priority: .userInitiated) {
            try DocumentLock.libraryKey(password: password, store: secrets)
        }.value
    }

    func libraryKey(recoveryKey: String) throws -> SymmetricKey {
        try DocumentLock.libraryKey(recoveryKey: recoveryKey, store: secrets)
    }

    /// Face ID or Touch ID; nil when cancelled, not enrolled or not turned on.
    func libraryKeyWithBiometrics(reason: String) async -> SymmetricKey? {
        guard usesBiometrics else { return nil }
        return try? await DocumentLock.libraryKeyWithBiometrics(reason: reason, store: secrets)
    }

    func changePassword(libraryKey: SymmetricKey, to password: String, hint: String) async throws {
        let secrets = secrets
        _ = try await Task.detached(priority: .userInitiated) {
            try DocumentLock.changePassword(libraryKey: libraryKey, newPassword: password, hint: hint, store: secrets)
        }.value
        refresh()
    }

    func newRecoveryKey(libraryKey: SymmetricKey) throws -> String {
        let (_, key) = try DocumentLock.newRecoveryKey(libraryKey: libraryKey, store: secrets)
        refresh()
        return key
    }

    func setBiometrics(_ on: Bool, libraryKey: SymmetricKey?) throws {
        _ = try DocumentLock.setBiometrics(on, libraryKey: libraryKey, store: secrets)
        refresh()
    }

    func turnOff() throws {
        try DocumentLock.turnOff(store: secrets)
        refresh()
    }

    // MARK: Notebooks

    /// Unlocks a notebook with Face ID (only for notebooks locked with this device's library key).
    func unlockWithBiometrics(_ url: URL, reason: String) async -> SymmetricKey? {
        guard usesBiometrics, isOwnLibrary(url), let key = await libraryKeyWithBiometrics(reason: reason) else { return nil }
        return (try? DocumentLock.unlock(url, libraryKey: key)) != nil ? key : nil
    }

    /// Unlocks with the password through the notebook's own wrap (also a notebook locked on another
    /// device or before a password change). Returns the library key.
    @discardableResult
    func unlock(_ url: URL, password: String) async throws -> SymmetricKey {
        try await Task.detached(priority: .userInitiated) { try DocumentLock.unlock(url, password: password) }.value
    }

    @discardableResult
    func unlock(_ url: URL, recoveryKey: String) throws -> SymmetricKey {
        try DocumentLock.unlock(url, recoveryKey: recoveryKey)
    }

    /// Whether the notebook was locked with this device's library key (Face ID can open it, and a
    /// password change here applies to it).
    func isOwnLibrary(_ url: URL) -> Bool {
        guard let info = LockInfo.read(package: url) else { return false }
        return info.libraryKeyID == master?.libraryKeyID
    }

    static func message(for error: any Error) -> String {
        switch error {
        case PackageLockError.wrongPassword: "That password is not correct."
        case PackageLockError.locked: "Unlock the notebook first."
        case PackageLockError.notDownloaded: "The notebook is still downloading from iCloud. Try again when it is on this device."
        case PackageLockError.verificationFailed: "The encrypted copy could not be checked, so nothing was changed."
        case PackageLockError.keychain(let status): "The Keychain refused the password (error \(status))."
        case PackageLockError.noMasterPassword: "Set up a password first."
        case PackageLockError.newerFormat: "This notebook was locked by a newer version of Betternotes."
        case PackageLockError.damaged(let name): "Part of this notebook (\(name)) is damaged and cannot be opened."
        case PackageLockError.alreadyLocked: "This notebook is already locked."
        case PackageLockError.notLocked: "This notebook is not locked."
        default: error.localizedDescription
        }
    }
}

/// What the unlock sheet unlocks and what runs after.
struct UnlockRequest: Identifiable {
    enum Target {
        /// A notebook: its document key goes in the ring.
        case notebook(URL)
        /// The master password (lock a notebook, settings): `then` gets the library key.
        case master
    }

    let id = UUID()
    var target: Target
    var title: String
    var message: String
    var actionTitle = "Unlock"
    /// Runs on the main actor after a successful unlock, with the library key when one was opened
    /// (always for `.master`).
    var then: (SymmetricKey?) -> Void
}
