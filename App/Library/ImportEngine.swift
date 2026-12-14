import NibImportModel

/// The engine every import in the app goes through (the import sheet, Settings, the share sheet, the onboarding).
/// `make()` is defined in exactly one file, so a build that lost the engine fails to compile instead of shipping
/// without it. In the public source tree that file is ImportEngine+Unavailable.swift, returning
/// `UnavailableImportEngine`, which refuses picked files.
enum ImportEngine {
    nonisolated static let current: any LibraryImportEngine = make()
}
