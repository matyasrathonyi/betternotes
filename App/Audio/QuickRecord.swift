import Foundation
import NibFormat
import NibTips

extension LibraryStore {
    /// `+ New > Quick Record`: a new notebook in the current folder, opened, recording at
    /// once. The notebook is named after the moment, like a voice memo, so a list of lectures
    /// sorts itself.
    func quickRecord(in folder: String, seam: EditorSeam) async {
        if AudioCenter.shared.state != .idle {
            errorMessage = "Betternotes records one clip at a time. Stop the current recording first."
            return
        }
        let title = "Quick Record " + Date().formatted(.dateTime.month(.abbreviated).day().hour().minute())
        let defaults = NotebookDefaults()
        guard let url = await createNotebook(title: title, cover: nil, defaults: defaults, in: folder) else { return }
        AudioCenter.shared.pendingAutoStart = url
        AppTips.center.used(.record) // tip 9: recording while writing is known (onboarding L3)
        open(url: url, in: seam)
    }
}
