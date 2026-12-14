import CryptoKit
import Foundation
@testable import NibFormat
import Testing

/// `lock.json` stores the PBKDF2 round count with the wrap, and it is read from the notebook. A hand-made value
/// above `UInt32` used to crash the unlock, and one of billions made it run for many minutes. Both are refused as
/// a damaged lock, at once; the rounds real locks use still open.
@Suite struct LockRoundsTests {
    static func wrap(iterations: Int) throws -> (LockInfo.Wrap, SymmetricKey) {
        let key = SymmetricKey(size: .bits256)
        var wrap = try PackageLock.passwordWrap(key, libraryKeyID: "K", password: "secret", iterations: 1_000)
        wrap.iterations = iterations
        return (wrap, key)
    }

    @Test func roundsPastUInt32AreRefusedNotACrash() throws {
        let (wrap, _) = try Self.wrap(iterations: 1 << 32)
        #expect(throws: PackageLockError.damaged("pbkdf2 rounds")) {
            try PackageLock.openPasswordWrap(wrap, libraryKeyID: "K", password: "secret")
        }
    }

    @Test func billionsOfRoundsAreRefusedAtOnce() throws {
        let (wrap, _) = try Self.wrap(iterations: 4_000_000_000)
        let clock = ContinuousClock()
        let took = try clock.measure {
            #expect(throws: PackageLockError.damaged("pbkdf2 rounds")) {
                try PackageLock.openPasswordWrap(wrap, libraryKeyID: "K", password: "secret")
            }
        }
        #expect(took < .seconds(1))
    }

    @Test func oneRoundPastTheLimitIsRefused() throws {
        let (wrap, _) = try Self.wrap(iterations: PackageLock.maximumIterations + 1)
        #expect(throws: PackageLockError.damaged("pbkdf2 rounds")) {
            try PackageLock.openPasswordWrap(wrap, libraryKeyID: "K", password: "secret")
        }
    }

    @Test func realRoundsStillOpen() throws {
        let key = SymmetricKey(size: .bits256)
        for rounds in [1, 1_000, PackageLock.defaultIterations] {
            let wrap = try PackageLock.passwordWrap(key, libraryKeyID: "K", password: "secret", iterations: rounds)
            let back = try PackageLock.openPasswordWrap(wrap, libraryKeyID: "K", password: "secret")
            #expect(back.withUnsafeBytes { Data($0) } == key.withUnsafeBytes { Data($0) })
        }
        #expect(PackageLock.maximumIterations >= 10 * PackageLock.defaultIterations)
    }
}
