import Foundation
import NibFormat
import NibInkFile
import NibStroke
@testable import NibStore

/// A fresh local-mode root in its own temp directory. Removed when the value is released by `cleanup()`.
struct TempLibrary {
    let base: URL
    let root: StorageRoot

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "nib-\(UUID().uuidString)", directoryHint: .isDirectory)
        root = .local(documents: base.appending(path: "Documents", directoryHint: .isDirectory),
                      applicationSupport: base.appending(path: "Support", directoryHint: .isDirectory))
        try root.prepareLocalFolders()
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: base)
    }

    func file(_ package: URL, _ path: String) -> URL { package.appending(path: path) }

    func read(_ package: URL, _ path: String) throws -> Data { try Data(contentsOf: package.appending(path: path)) }

    func exists(_ package: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: package.appending(path: path).path)
    }

    func manifestOnDisk(_ package: URL) throws -> Manifest {
        try NibJSON.decode(Manifest.self, from: read(package, NibFormat.manifestFileName))
    }

    /// Writes a file as another process or device would, bypassing the package actor.
    func foreignWrite(_ data: Data, _ package: URL, _ path: String) throws {
        let url = package.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func inkFiles(_ package: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: package.appending(path: "ink").path)) ?? []).sorted()
    }
}

/// A valid page ink file (`.nibink`) whose one stroke spells `s` in its y values: different strings give different
/// files, the same string the same bytes.
func ink(_ s: String) -> Data {
    let bytes = Array(s.utf8)
    var points = bytes.enumerated().map { i, b in StrokePoint(x: Double(i) * 2, y: Double(b), t: Double(i) * 0.01, r: 1) }
    if points.isEmpty { points = [StrokePoint(x: 0, y: 0, t: 0, r: 1)] }
    let stroke = EngineStroke(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: 2, points: points)
    return NibInkFile.encode([NibInkFile.Stroke(stroke: stroke, createdAt: Date(timeIntervalSince1970: 1_790_000_000))])
}

/// The string `ink(_:)` spelled into a file, nil when `data` is not such a file.
func inkLabel(_ data: Data) -> String? {
    guard let stroke = try? NibInkFile.decode(data).first?.stroke else { return nil }
    return String(decoding: stroke.points.map { UInt8(clamping: Int($0.y.rounded())) }, as: UTF8.self)
}

/// A whiteboard tile file (`.nibink`): `ink(_:)` of `board-<s>`.
func boardInk(_ s: String) -> Data { ink("board-\(s)") }
