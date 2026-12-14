import UIKit

/// Print for every kind: the document's PDF (the same file its Export as PDF writes) in the system print UI. A popover
/// from the Share button on the iPad, a sheet on the iPhone, the system print panel on the Mac. The PDF is a temporary
/// file; nothing in the library changes.
@MainActor
enum PrintSheet {
    /// The id of a kind's Print item in its Share menu (UI tests find it by this).
    static let itemID = "share.print"

    /// The Share menu's Print item: its own section at the end of the menu.
    static func menuSection(_ run: @escaping () -> Void) -> UIMenu {
        UIMenu(options: .displayInline, children: [UIAction.nib(itemID, "Print", image: NibIcon.image("printer"), handler: run)])
    }

    /// Shows the print UI for `pdf`. `anchor`: where the iPad's popover points (the Share button); without one, or
    /// one not on screen (the Mac's File > Print, a bar too narrow for Share), it points at the middle of the window.
    static func present(_ pdf: URL, jobName: String, from anchor: UIView?) {
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = jobName
        info.outputType = .general
        // A wide first page (a whiteboard, a landscape notebook page) prints across the paper: the Mac's panel otherwise
        // keeps portrait and cuts the sides off.
        if let page = CGPDFDocument(pdf as CFURL)?.page(at: 1) {
            let box = page.getBoxRect(.cropBox)
            let quarter = page.rotationAngle % 180 != 0
            info.orientation = (quarter ? box.height > box.width : box.width > box.height) ? .landscape : .portrait
        }
        controller.printInfo = info
        controller.printingItem = pdf
        if let anchor, anchor.window != nil, !anchor.isHidden, anchor.alpha > 0 {
            controller.present(from: anchor.bounds, in: anchor, animated: true)
        } else if let view = LibraryExport.topController()?.view {
            controller.present(from: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), in: view, animated: true)
        } else {
            controller.present(animated: true)
        }
    }

    /// A new temporary folder for one print's PDF.
    static func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "print-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
