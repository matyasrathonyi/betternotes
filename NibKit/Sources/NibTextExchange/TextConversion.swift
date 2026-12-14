import Darwin
import Foundation
import NibFormat

/// File > Convert Markdown to Word and Convert Word to Markdown: one file in, one file out, nothing added to the
/// library. The same readers and writers as Import and Export (`MarkdownImport`, `DocxImport`, `DocxExport`,
/// `MarkdownExport`) with their limits (`TextImportLimits`): a Markdown file's images only from its own folder or below.
///
/// The output is staged whole in a new folder before anything is shown (`stage`), so a failure never leaves a partial
/// file where the person saves; the system's save panel copies the finished file to the place they pick.
public enum TextConversion {
    /// A converted file: its bytes and, for Markdown out of Word, the image files it points to by name.
    public struct Output: Sendable {
        public var fileExtension: String
        public var data: Data
        public var images: [Image]

        public struct Image: Sendable, Equatable {
            public var name: String
            public var data: Data
        }
    }

    /// A `.docx` from the Markdown file at `url`. The first `#` heading is the Word title; with none, no title is
    /// added (the file name is not text of the note).
    public static func word(fromMarkdownAt url: URL) throws -> Output {
        var images: [String: DocxExport.Image] = [:]
        var doc = try MarkdownImport.document(at: url, fallbackTitle: "") { data, ext in
            let key = "image-\(images.count + 1)"
            let clean = ext.lowercased().filter { $0.isLetter || $0.isNumber }
            let size = DocxImport.pixelSize(of: data)
            images[key] = DocxExport.Image(data: data, fileExtension: clean.isEmpty ? "png" : clean, pixelSize: size)
            return .init(asset: key, pixelSize: size)
        }
        if let first = doc.blocks.first, first.type == .title, first.text.isEmpty { doc.blocks.removeFirst() }
        let data = DocxExport.docx(from: doc) { block in block.asset.flatMap { images[$0] } }
        return Output(fileExtension: "docx", data: data, images: [])
    }

    /// Markdown from the Word file at `url`, with its pictures as `image-N.<ext>` files beside it. A Word title becomes
    /// the `#` heading; with none, no heading is added.
    public static func markdown(fromWordAt url: URL) throws -> Output {
        var names: [String: String] = [:]
        var images: [Output.Image] = []
        let doc = try DocxImport.document(at: url, fallbackTitle: "") { data, ext in
            let clean = ext.lowercased().filter { $0.isLetter || $0.isNumber }
            let key = "asset-\(images.count + 1)"
            let name = "image-\(images.count + 1).\(clean.isEmpty ? "png" : clean)"
            names[key] = name
            images.append(.init(name: name, data: data))
            return .init(asset: key, pixelSize: DocxImport.pixelSize(of: data))
        }
        let text = MarkdownExport.markdown(from: doc) { block in block.asset.flatMap { names[$0] } }
        // Pictures the text no longer points to (a deleted suggestion's) are not written.
        let used = Set(doc.withoutSuggestions.blocks.compactMap { $0.asset.flatMap { names[$0] } })
        return Output(fileExtension: "md", data: Data(text.utf8), images: images.filter { used.contains($0.name) })
    }

    // MARK: Folder access

    /// Whether the Markdown file at `url` points to images in its folder that this process may not read (a sandboxed
    /// app was given the file, not its folder). Missing files do not count: asking for the folder would not help.
    public static func imagesNeedFolderAccess(markdownAt url: URL) -> Bool {
        // The size first: a huge file is refused by the conversion, never read whole here.
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= TextImportLimits.maxMarkdownBytes,
              let data = try? Data(contentsOf: url), data.count <= TextImportLimits.maxMarkdownBytes,
              data.range(of: Data("![".utf8)) != nil else { return false }
        var refs: [String] = []
        _ = MarkdownImport.document(from: String(decoding: data, as: UTF8.self)) { ref in
            refs.append(ref)
            return nil
        }
        let folder = url.deletingLastPathComponent()
        return refs.contains { ref in
            guard let file = localPath(ref, in: folder) else { return false }
            return isDenied(file)
        }
    }

    /// The file a local image reference names inside `folder` (or below it), without reading it; nil for a web
    /// address, an absolute path or one that climbs out.
    static func localPath(_ ref: String, in folder: URL) -> URL? {
        guard !ref.contains("://") else { return nil }
        var path = ref.removingPercentEncoding ?? ref
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.hasPrefix("/"), !path.lowercased().hasPrefix("file:"), let rel = ZipArchive.safePath(path) else { return nil }
        return folder.appending(path: rel)
    }

    /// True when the file's details cannot be read for lack of permission (the sandbox says EPERM, a folder EACCES).
    /// A symbolic link is not followed: the import refuses links that leave the folder, so asking would not help.
    static func isDenied(_ file: URL) -> Bool {
        var info = stat()
        if lstat(file.path, &info) == 0 { return (info.st_mode & S_IFMT) == S_IFREG && access(file.path, R_OK) != 0 }
        return errno == EPERM || errno == EACCES
    }

    // MARK: Staging

    /// What `stage` wrote: `item` for the save panel to copy, inside `folder` (remove it when the panel closes).
    public struct Staged: Sendable {
        public var item: URL
        public var folder: URL
    }

    /// Writes `output` into a new folder inside `scratch`: the file (`<name>.<ext>`) or, for Markdown with images, a
    /// folder `<name> (Markdown)` holding `<name>.md` and the images (a name of its own, so saving it beside the Word
    /// file does not meet a folder of the same name). Every byte is written before this returns; on a failure the
    /// new folder is removed and nothing is returned.
    public static func stage(_ output: Output, name: String, in scratch: URL) throws -> Staged {
        let base = scratch.appending(path: "convert-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        do {
            let clean = cleanName(name)
            if output.images.isEmpty {
                let file = base.appending(path: "\(clean).\(output.fileExtension)")
                try output.data.write(to: file, options: .atomic)
                return Staged(item: file, folder: base)
            }
            let folder = base.appending(path: "\(clean) (Markdown)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for image in output.images {
                guard let rel = ZipArchive.safePath(image.name), !rel.contains("/") else { continue }
                try image.data.write(to: folder.appending(path: rel), options: .atomic)
            }
            try output.data.write(to: folder.appending(path: "\(clean).\(output.fileExtension)"), options: .atomic)
            return Staged(item: folder, folder: base)
        } catch {
            try? FileManager.default.removeItem(at: base)
            throw error
        }
    }

    /// A file name without path separators or a leading dot, at most 200 bytes (room for ` (Markdown)` and the
    /// extension in 255); "Converted" when nothing is left.
    public static func cleanName(_ name: String) -> String {
        var out = name.map { $0 == "/" || $0 == ":" || $0 == "\\" || $0.isNewline ? "-" : String($0) }.joined()
        func trim() {
            out = out.trimmingCharacters(in: .whitespaces)
            while out.hasPrefix(".") { out.removeFirst(); out = out.trimmingCharacters(in: .whitespaces) }
        }
        trim()
        while out.utf8.count > 200 { out.removeLast() }
        trim()
        return out.isEmpty ? "Converted" : out
    }
}
