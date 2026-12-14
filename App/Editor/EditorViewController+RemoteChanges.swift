import Foundation
import NibFormat
import NibStore
import NibInkFile
import NibInk

extension EditorViewController {
    /// Page `id` takes input now, so a change made elsewhere is not shown on it yet (plan C1, `NotebookSession`):
    /// a stroke or erase is down on any page, a lift or erase has not reached the model yet, the pen or eraser is
    /// down in the Zoom Window pane, or a selection, a drag or a text edit is on the page.
    func takesInput(on id: PageID) -> Bool {
        if stack.isEngineDrawing || inkState.erase != nil || inkState.pending != nil || inkState.commit != nil { return true }
        if ZoomWindowController.openPane?.takesInput == true { return true }
        return objects.selection?.pageID == id || objects.drag?.pageID == id || objects.editing?.pageID == id
    }
}

#if DEBUG
extension EditorViewController {
    /// What the last `remote write` did (`remote state` reads it).
    private static var remoteHookState = "none"
    private static var remoteWrites = 0

    /// DEBUG `debug.cmd`, plan C1 (`RemoteChangeUITests`):
    /// - `remote write`: another device writes one stroke to the current page. The page's file is read without a
    ///   coordinator, the stroke appended, and the file written back through a coordinated write with no presenter,
    ///   as iCloud's download writes it. Not a second `NotebookPackage`: a coordinated read by anyone else makes this
    ///   notebook save first (`savePresentedItemChanges`), so an unsaved stroke here would already be in the file it
    ///   reads, and the conflict case could not happen (`aForeignReadSavesFirstAForeignWriteDoesNot`).
    /// - `remote save`: the session saves now (a conflict copy is made here when both changed the page).
    /// - `remote state` (or `remote` alone): `remote=<last write>;waiting=<pages waiting to be read again>`.
    func remoteDebugCommand(_ parts: [String]) -> String {
        guard let s = session else { return "no session" }
        switch parts.count > 1 ? parts[1] : "" {
        case "write":
            guard stack.currentIndex < s.pages.count else { return "no page" }
            let page = s.pages[stack.currentIndex]
            let id = page.id
            let kind = PageInkStorage.kind(page.paper)
            let url = notebookURL
            Self.remoteWrites += 1
            let y = 200 + Double(Self.remoteWrites) * 60
            let stroke = Self.testStroke(from: CGPoint(x: 140, y: y), to: CGPoint(x: 460, y: y), tools: tools)
            Self.remoteHookState = "writing"
            let path = Page.inkPath(for: id)
            Task.detached {
                let result: String
                do {
                    let file = url.appending(path: path)
                    var drawing = NibDrawing()
                    if let data = try? Data(contentsOf: file), !data.isEmpty { drawing = try PageInk.decode(data).model }
                    drawing = drawing.appending(stroke, createdAt: Date())
                    let bytes = PageInkStorage.encode(drawing, kind: kind)
                    try await PackageIO(label: "nib.debug.otherDevice").write(file) { u in
                        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true)
                        try bytes.write(to: u, options: .atomic)
                    }
                    result = "wrote=\(drawing.count)"
                } catch {
                    result = "error=\(error)"
                }
                await MainActor.run { Self.remoteHookState = result }
            }
            return "started"
        case "save":
            Task { await s.flush() }
            return "saving"
        default:
            return "remote=\(Self.remoteHookState);waiting=\(s.pendingRemote.count)"
        }
    }
}
#endif
