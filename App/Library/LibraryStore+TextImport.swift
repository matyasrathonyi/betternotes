import CryptoKit
import Foundation
import NibFormat
import NibStore
import NibTextExchange
import UniformTypeIdentifiers

/// Markdown (`.md`, `.markdown`) and Word (`.docx`) files become text documents (NibTextExchange reads them), from
/// Import in Files, the share sheet and "Open in" alike. Images in a Word file are copied into the document; images a
/// Markdown file points to are copied when the file can be read (a sibling of a file opened from Files usually cannot,
/// and stays a link).
extension LibraryStore {
    /// Imports one Markdown or Word file as a text document in `folder`. Returns its URL.
    func importTextFile(from source: URL, in folder: String) async -> URL? {
        let title = source.deletingPathExtension().lastPathComponent
        let isWord = source.pathExtension.lowercased() == "docx"
        FieldPerf.beginCreate(isWord ? "docxImport" : "markdownImport", keepsKind: true)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            // Coordinated, so a file in iCloud Drive or another provider is downloaded first; parsed off the main thread.
            let read = try await io.read(source, timeout: .seconds(120)) { u in
                try Self.readTextFile(u, isWord: isWord, title: title)
            }
            FieldPerf.mark("read")
            let gather = await gathered()
            let name = title.isEmpty ? (isWord ? "Imported Document" : "Imported Markdown") : title
            let pkg = try await TextDocumentPackage.create(in: folderURL(folder), title: read.document.title.isEmpty ? name : read.document.title,
                                                           document: read.document, assets: read.assets, root: root,
                                                           gather: gather, knownNames: knownNames(in: folder),
                                                           createdBy: Self.createdBy)
            let url = await pkg.url
            let manifest = await pkg.manifest
            await made(url, id: manifest.id, title: manifest.title, waitsForEditor: true)
            return url
        } catch DocxImport.Failure.notAWordDocument {
            errorMessage = "\u{201C}\(source.lastPathComponent)\u{201D} is not a Word document."
            return nil
        } catch DocxImport.Failure.tooLarge, MarkdownImport.Failure.tooLarge {
            errorMessage = "\u{201C}\(source.lastPathComponent)\u{201D} is too large to import."
            return nil
        } catch DocxImport.Failure.damaged {
            errorMessage = "\u{201C}\(source.lastPathComponent)\u{201D} is damaged and could not be read."
            return nil
        } catch {
            report(error)
            return nil
        }
    }

    /// The document and the image files for its `assets/` folder.
    nonisolated static func readTextFile(_ url: URL, isWord: Bool, title: String) throws -> (document: TextDocument, assets: [String: Data]) {
        var assets: [String: Data] = [:]
        func store(_ data: Data, ext: String) -> MarkdownImport.ResolvedImage? {
            let clean = ext.lowercased().filter { $0.isLetter || $0.isNumber }
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let path = "\(NibFormat.assetsFolder)/\(hex).\(clean.isEmpty ? "png" : clean)"
            assets[path] = data
            return .init(asset: path, pixelSize: DocxImport.pixelSize(of: data))
        }
        if isWord {
            let doc = try DocxImport.document(at: url, fallbackTitle: title) { data, ext in store(data, ext: ext) }
            return (doc, assets)
        }
        // Images next to the Markdown file or below it only (MarkdownImport.localImage).
        let doc = try MarkdownImport.document(at: url, fallbackTitle: title) { data, ext in store(data, ext: ext) }
        return (doc, assets)
    }
}

extension UTType {
    /// Word documents (system declared).
    static let wordDocument = UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") ?? .data
    /// Markdown (Config/Info.plist imports the type for systems that do not declare it).
    static let markdownText = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}
