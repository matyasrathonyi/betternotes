import Foundation
import NibFormat

/// A Markdown file on disk and the images it points to (moved here from the app's LibraryStore+TextImport.swift so
/// the limits are tested). Images are read only from the file's own folder or below: never a web address, never a
/// path that climbs out or is absolute, never a symbolic link that leads outside, never a file over
/// `TextImportLimits.maxImageBytes`.
extension MarkdownImport {
    public enum Failure: Error, Equatable {
        /// The file is larger than `TextImportLimits.maxMarkdownBytes`.
        case tooLarge
    }

    /// `storeImage` gets each image's bytes and its file extension and returns its asset (nil: the image stays a link).
    public static func document(at url: URL, fallbackTitle: String,
                                storeImage: (Data, String) -> ResolvedImage?) throws -> TextDocument {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= TextImportLimits.maxMarkdownBytes else { throw Failure.tooLarge }
        let data = try Data(contentsOf: url)
        guard data.count <= TextImportLimits.maxMarkdownBytes else { throw Failure.tooLarge }
        let text = String(decoding: data, as: UTF8.self)
        let folder = url.deletingLastPathComponent()
        var resolved: [String: ResolvedImage?] = [:]
        var total: UInt64 = 0
        // Each file is read once, however often the text points to it.
        return document(from: text, fallbackTitle: fallbackTitle) { ref in
            guard let file = localImage(ref, in: folder) else { return nil }
            if let known = resolved[file.path] { return known }
            var result: ResolvedImage?
            defer { resolved[file.path] = .some(result) }
            guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
                  total + UInt64(bytes.count) <= TextImportLimits.maxTotalImageBytes,
                  DocxImport.pixelSize(of: bytes) != nil else { return nil }
            total += UInt64(bytes.count)
            result = storeImage(bytes, file.pathExtension)
            return result
        }
    }

    /// The regular file `ref` names inside `folder` (or below it), at most `maxImageBytes` large; nil otherwise.
    public static func localImage(_ ref: String, in folder: URL) -> URL? {
        guard !ref.contains("://") else { return nil }
        var path = ref.removingPercentEncoding ?? ref
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.hasPrefix("/"), !path.lowercased().hasPrefix("file:"), let rel = ZipArchive.safePath(path) else { return nil }
        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        let file = base.appending(path: rel).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(base.path.hasSuffix("/") ? base.path : base.path + "/"),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, UInt64(values.fileSize ?? 0) <= TextImportLimits.maxImageBytes else { return nil }
        return file
    }
}
