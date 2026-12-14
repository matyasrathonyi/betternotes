import Foundation
import UniformTypeIdentifiers

/// The caps on what one share may carry. The text and image caps are the text importer's (`TextImportLimits` in
/// NibTextExchange; a package test keeps them equal); PDFs and Word files are capped by the share's total.
public enum ShareLimits {
    /// Shared text, and a Markdown file (`TextImportLimits.maxMarkdownBytes`).
    public static let maxTextBytes = 4 << 20
    /// One image (`TextImportLimits.maxImageBytes`).
    public static let maxImageBytes: UInt64 = 50 << 20
    /// Everything one share copies (`TextImportLimits.maxTotalImageBytes`).
    public static let maxShareBytes: UInt64 = 512 << 20
    /// Files in one share (the extension's activation rule offers Betternotes for up to 20 images or 10 files).
    public static let maxFiles = 20
    /// `share.json`: the text plus room for JSON escapes.
    static let maxRecordBytes = 3 * maxTextBytes + (64 << 10)
    /// A title made from the text's first line.
    public static let maxSuggestedTitle = 60
}

/// The files Betternotes takes from the share sheet, by kind; everything else is refused with a line in the sheet.
public enum ShareFileKind: String, Codable, Sendable {
    case pdf, image, markdown, word

    public static func of(_ type: UTType) -> ShareFileKind? {
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if let word = wordType, type.conforms(to: word) { return .word }
        if let markdown = markdownType, type.conforms(to: markdown) { return .markdown }
        return nil
    }

    public static func of(fileExtension ext: String) -> ShareFileKind? {
        switch ext.lowercased() {
        case "docx": return .word
        case "md", "markdown", "mdown", "mkd": return .markdown
        default: return UTType(filenameExtension: ext).flatMap(of)
        }
    }

    var maxBytes: UInt64 {
        switch self {
        case .image: ShareLimits.maxImageBytes
        case .markdown: UInt64(ShareLimits.maxTextBytes)
        case .pdf, .word: ShareLimits.maxShareBytes
        }
    }

    var preferredExtension: String {
        switch self {
        case .pdf: "pdf"
        case .image: "jpg"
        case .markdown: "md"
        case .word: "docx"
        }
    }

    static let wordType = UTType("org.openxmlformats.wordprocessingml.document")
    /// Nil where the system does not declare Markdown (the app imports the type; the extension falls back on the
    /// file extension).
    static let markdownType = UTType("net.daringfireball.markdown")
}

/// Reads what the share sheet handed over (`NSExtensionItem` attachments) into a draft: files are copied as files
/// (never decoded, so photos cost no memory), text and a web link are kept for the record. Only the providers the
/// system gave are read; a file URL is copied only when it is itself one of those items.
public final class ShareItemLoader: @unchecked Sendable {
    /// One copied file.
    public struct File: Sendable, Equatable {
        public var name: String
        public var kind: ShareFileKind
    }

    public struct Result: Sendable, Equatable {
        public var text: String?
        public var url: String?
        public var urlTitle: String?
        /// Copied files and their kinds, in order.
        public var files: [File]
        /// Items that were refused, with the reason (shown when nothing at all could be taken).
        public var refused: [ShareError]

        public var isEmpty: Bool { files.isEmpty && (text ?? "").isEmpty && url == nil }

        /// Text or a link handed over beside files: the app adds only the files (one item per file, or one notebook
        /// for the images), so the sheet says so. Nil when nothing is left out.
        public var leftOut: String? {
            guard !files.isEmpty else { return nil }
            let hasText = !(text ?? "").isEmpty
            switch (hasText, url != nil) {
            case (true, true): return "The text and the link are not added, only the files."
            case (true, false): return "The text is not added, only the files."
            case (false, true): return "The link is not added, only the files."
            case (false, false): return nil
            }
        }

        /// Several images: one notebook. Otherwise one item per file.
        public var summary: String {
            let images = files.filter { $0.kind == .image }.count
            if files.isEmpty { return url != nil ? "Link" : "Text" }
            if images == files.count { return images == 1 ? "1 image" : "\(images) images, one notebook" }
            return files.count == 1 ? "1 file" : "\(files.count) files"
        }

        /// The suggested name for the title field.
        public var suggestedTitle: String {
            if let first = files.first {
                return (first.name as NSString).deletingPathExtension
            }
            return ShareRecord(text: text, url: url, urlTitle: urlTitle).resolvedTitle
        }
    }

    let draft: ShareDraft

    public init(draft: ShareDraft) {
        self.draft = draft
    }

    /// Loads every attachment of `items`, in order.
    public func load(_ items: sending [NSExtensionItem]) async -> Result {
        var result = Result(files: [], refused: [])
        for item in items {
            let title = (item.attributedTitle?.string ?? item.attributedContentText?.string)
                .map { ShareRecord.oneLine($0) }.flatMap { $0.isEmpty ? nil : $0 }
            for provider in item.attachments ?? [] {
                await load(provider, itemTitle: title, into: &result)
            }
        }
        return result
    }

    func load(_ provider: NSItemProvider, itemTitle: String?, into result: inout Result) async {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        // A file of a kind Betternotes takes (a PDF, an image, a document), as a file.
        if let (type, kind) = types.lazy.compactMap({ t in ShareFileKind.of(t).map { (t, $0) } }).first {
            do {
                let copied = try await copyFile(from: provider, type: type, name: provider.suggestedName, kind: kind)
                result.files.append(File(name: copied, kind: kind))
            } catch let error as ShareError {
                result.refused.append(error)
            } catch {
                result.refused.append(.unsupported(provider.suggestedName ?? "this item"))
            }
            return
        }
        // A file URL handed over as the item itself (Files, some apps).
        if types.contains(where: { $0.conforms(to: .fileURL) }) {
            if let url = await loadURL(provider, type: .fileURL), url.isFileURL {
                guard let kind = ShareFileKind.of(fileExtension: url.pathExtension) else {
                    result.refused.append(.unsupported(url.lastPathComponent)); return
                }
                do {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let name = try draft.addFile(copying: url, name: url.lastPathComponent, kind: kind)
                    result.files.append(File(name: name, kind: kind))
                } catch let error as ShareError {
                    result.refused.append(error)
                } catch {
                    result.refused.append(.unsupported(url.lastPathComponent))
                }
            }
            return
        }
        // A web link.
        if types.contains(where: { $0.conforms(to: .url) }) {
            if let url = await loadURL(provider, type: .url), let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                if result.url == nil {
                    result.url = url.absoluteString
                    result.urlTitle = itemTitle
                }
            } else {
                result.refused.append(.nothingToAdd)
            }
            return
        }
        // Text.
        if types.contains(where: { $0.conforms(to: .plainText) || $0.conforms(to: .text) }) {
            guard let text = await loadText(provider) else { result.refused.append(.nothingToAdd); return }
            if text.utf8.count + (result.text?.utf8.count ?? 0) > ShareLimits.maxTextBytes {
                result.refused.append(.tooLarge("text")); return
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Some apps share a link as text as well; keep it once.
            if trimmed == result.url { return }
            if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
               url.host != nil, !trimmed.contains(where: \.isWhitespace), result.url == nil {
                result.url = trimmed
                result.urlTitle = itemTitle
                return
            }
            if !trimmed.isEmpty { result.text = [result.text, text].compactMap { $0 }.joined(separator: "\n\n") }
            return
        }
        result.refused.append(.unsupported(provider.suggestedName ?? "this item"))
    }

    /// The provider's file, copied into the draft inside the completion handler (the system deletes it afterwards).
    /// `name`: the provider's suggested name; without one (Photos gives none) the handed-over file's own name.
    private func copyFile(from provider: NSItemProvider, type: UTType, name: String?, kind: ShareFileKind) async throws -> String {
        let draft = self.draft
        let ext = type.preferredFilenameExtension ?? kind.preferredExtension
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<String, Error>) in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, error in
                guard let url else { done.resume(throwing: error ?? ShareError.unsupported(name ?? "this item")); return }
                // The draft is used from one share at a time; the copy happens here, before the file goes.
                let fileExt = url.pathExtension.isEmpty ? ext : url.pathExtension
                var base = name ?? url.deletingPathExtension().lastPathComponent
                if (base as NSString).pathExtension.lowercased() == fileExt.lowercased() {
                    base = (base as NSString).deletingPathExtension
                }
                do { done.resume(returning: try draft.addFile(copying: url, name: "\(base).\(fileExt)", kind: kind)) }
                catch { done.resume(throwing: error) }
            }
        }
    }

    private func loadURL(_ provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { (done: CheckedContinuation<URL?, Never>) in
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                done.resume(returning: (object as? NSURL) as URL?)
            }
        }
    }

    private func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                done.resume(returning: (object as? NSString) as String?)
            }
        }
    }
}
