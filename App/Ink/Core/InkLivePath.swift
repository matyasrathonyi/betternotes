import Foundation

/// The live path's name and settings for reports (the display core is the only path; the earlier
/// shape and Metal wet views and engine 1 are gone, so `-inkLivePath` and the saved `inkLivePath` no
/// longer change anything).
enum InkLivePath {
    /// The name run reports and the field ledger (`fact livePath`) record.
    nonisolated static let name = "core"

    /// UIUpdateLink immediate presentation (`-inkLiveImmediate YES` or the Ink Lab setting). Even when asked for,
    /// the pacer drops it at the first text input (InkFramePacer.immediateAllowed).
    static var immediatePresentation: Bool {
        UserDefaults.standard.bool(forKey: "inkLiveImmediate")
    }
}
