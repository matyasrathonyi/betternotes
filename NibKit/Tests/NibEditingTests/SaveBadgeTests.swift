import Foundation
import Testing
import NibEditing
import NibFormat
import NibStore

/// The persistent save badge.
@Suite struct SaveBadgeTests {
    let url = URL(filePath: "/tmp/Bio.nibnote")

    func status(_ state: SaveStatus.State, dirty: Bool = false, snapshot: StoreError? = nil) -> SaveStatus {
        SaveStatus(state: state, hasUnsavedChanges: dirty, snapshotError: snapshot, url: url)
    }

    @Test func savedIsSilent() {
        #expect(SaveBadge.make(status(.saved), showProgress: true) == .hidden)
        #expect(SaveBadge.make(status(.closed), showProgress: true) == .hidden)
    }

    @Test func savingShowsOnlyAfterAWhile() {
        #expect(SaveBadge.make(status(.pending, dirty: true), showProgress: false).text == nil)
        #expect(SaveBadge.make(status(.saving, dirty: true), showProgress: false).text == nil)
        let late = SaveBadge.make(status(.saving, dirty: true), showProgress: true)
        #expect(late.text == "Saving")
        #expect(late.tone == .quiet)
        #expect(late.detail == nil)
        #expect(!late.blocksEditing)
    }

    @Test func closingBlocksInput() {
        let b = SaveBadge.make(status(.closing, dirty: true), showProgress: false)
        #expect(b.text == "Saving")
        #expect(b.blocksEditing)
    }

    @Test func failureIsRedTappableAndRetryable() {
        for retrying in [true, false] {
            let b = SaveBadge.make(status(.failed(.sizeMismatch("x", expected: 2, actual: 1), retrying: retrying),
                                          dirty: true), showProgress: false)
            #expect(b.text == "Not saved")
            #expect(b.tone == .error)
            #expect(b.canRetry)
            #expect(b.detail?.contains("disk may be full") == true)
            #expect(!b.blocksEditing)
        }
    }

    @Test func readOnlyBlocksEditingAndOffersACopy() {
        let clean = SaveBadge.make(status(.readOnly(.newerFormat(required: 3, supported: 1))), showProgress: false)
        #expect(clean.text == "Read-only")
        #expect(clean.tone == .warning)
        #expect(clean.blocksEditing)
        #expect(!clean.canKeepRecovered)
        let dirty = SaveBadge.make(status(.readOnly(.newerFormat(required: 3, supported: 1)), dirty: true),
                                   showProgress: false)
        #expect(dirty.tone == .error)
        #expect(dirty.canSaveCopy)
        #expect(dirty.detail?.contains("not saved") == true)
    }

    @Test func recoveredManifestOffersKeepRecovered() {
        let b = SaveBadge.make(status(.readOnly(.recoveredManifest)), showProgress: false)
        #expect(b.canKeepRecovered)
        #expect(b.blocksEditing)
    }

    @Test func missingPackageIsAnError() {
        let b = SaveBadge.make(status(.packageMissing, dirty: true), showProgress: false)
        #expect(b.text == "Not saved")
        #expect(b.tone == .error)
        #expect(b.canRetry)
        #expect(b.canSaveCopy)
        #expect(b.blocksEditing)
    }

    /// Seen on Mac Catalyst with the package made read-only: the raw NSError dump must not reach the user.
    @Test func fileSystemErrorsAreExplainedNotDumped() {
        let raw = #"Error Domain=NSCocoaErrorDomain Code=513 "Creating a temporary file via mkstemp failed." UserInfo={NSFilePath=/tmp/x/ink/A.pkdrawing, NSUnderlyingError=0x1 {Error Domain=NSPOSIXErrorDomain Code=13 "Permission denied"}}"#
        let b = SaveBadge.make(status(.failed(.coordinationFailed(raw), retrying: true), dirty: true), showProgress: false)
        #expect(b.detail?.contains("not allowed to write") == true)
        #expect(b.detail?.contains("NSCocoaErrorDomain") == false)
        #expect(SaveBadge.describe(.coordinationFailed("Error Domain=NSPOSIXErrorDomain Code=28 \"No space left on device\"")).hasPrefix("storage is full"))
        #expect(SaveBadge.describe(.coordinationFailed("something new")) == "the file system refused to write it")
    }

    @Test func snapshotErrorShowsOnlyWhenNothingElseDoes() {
        let quiet = SaveBadge.make(status(.saved, snapshot: .coordinationTimedOut), showProgress: false)
        #expect(quiet.text == "No backup")
        #expect(quiet.tone == .warning)
        #expect(quiet.detail != nil)
        let failing = SaveBadge.make(status(.failed(.coordinationTimedOut, retrying: true), dirty: true,
                                            snapshot: .coordinationTimedOut), showProgress: false)
        #expect(failing.text == "Not saved")
    }
}
