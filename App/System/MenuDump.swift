#if DEBUG
import Foundation
import UIKit
import NibEditing

/// Debug builds: the built menu bar as `MenuBarAudit.Leaf`s, written as JSON to the path after `-NibMenuDump`, and
/// the items that come from neither command table logged (`MenuBarAudit.strays`).
@MainActor
enum MenuDump {
    static func write(_ builder: UIMenuBuilder) {
        guard let path = UserDefaults.standard.string(forKey: "NibMenuDump"), !path.isEmpty,
              let root = builder.menu(for: .root) else { return }
        var leaves: [MenuBarAudit.Leaf] = []
        walk(root, path: [], into: &leaves)
        let strays = MenuBarAudit.strays(leaves)
        NSLog("NibMenuDump: %d items, %d from neither table: %@", leaves.count, strays.count,
              strays.map { "\($0.path.joined(separator: " > ")) > \($0.title) [\($0.action)]" }.joined(separator: "; "))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(leaves).write(to: URL(fileURLWithPath: path))
    }

    private static func walk(_ menu: UIMenu, path: [String], into out: inout [MenuBarAudit.Leaf]) {
        let here = menu.title.isEmpty || menu.identifier == .root ? path : path + [menu.title]
        for child in menu.children {
            if let m = child as? UIMenu {
                walk(m, path: here, into: &out)
            } else if let c = child as? UICommand {
                let key = c as? UIKeyCommand
                out.append(MenuBarAudit.Leaf(path: here, title: c.title, action: NSStringFromSelector(c.action),
                                             input: key?.input, modifiers: modifiers(key?.modifierFlags ?? []),
                                             hidden: c.attributes.contains(.hidden)))
            } else if let a = child as? UIAction {
                out.append(MenuBarAudit.Leaf(path: here, title: a.title, action: "", input: nil, modifiers: 0,
                                             hidden: a.attributes.contains(.hidden)))
            }
        }
    }

    private static func modifiers(_ f: UIKeyModifierFlags) -> Int {
        var m: EditorShortcut.Modifiers = []
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.alternate) { m.insert(.option) }
        if f.contains(.control) { m.insert(.control) }
        return m.rawValue
    }
}
#endif
