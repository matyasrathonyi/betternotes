import NibImportModel

extension ImportEngine {
    /// This source tree has no importer: picked files are refused (`UnavailableImportEngine`).
    nonisolated static func make() -> any LibraryImportEngine { UnavailableImportEngine() }
}
