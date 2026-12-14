import UIKit
import NibStore

/// DEBUG counts of the objects one open notebook editor owns (tab memory leak fix). Each kind is a weak
/// table, so a count is the number of instances still alive. The `live` command of `debug.cmd` answers
/// `editors=..;stacks=..;sessions=..;slots=..;surfaces=..;closeWaits=..` (TabMemoryUITests; `closeWaits`: opens that
/// waited for a close of their notebook, ReopenDuringCloseUITests). Release builds record nothing.
@MainActor
enum LiveObjects {
    #if DEBUG
    private static var tables: [String: NSHashTable<AnyObject>] = [:]
    #endif

    static func add(_ kind: String, _ object: AnyObject) {
        #if DEBUG
        let table = tables[kind] ?? NSHashTable<AnyObject>.weakObjects()
        table.add(object)
        tables[kind] = table
        #endif
    }

    static func count(_ kind: String) -> Int {
        #if DEBUG
        return tables[kind]?.allObjects.count ?? 0
        #else
        return 0
        #endif
    }

    static var summary: String {
        let kinds = ["editors", "stacks", "sessions", "slots"]
        return kinds.map { "\($0)=\(count($0))" }.joined(separator: ";") + ";surfaces=\(InkSurfaceView.liveSurfaces.count)"
            + ";closeWaits=\(ClosingPackages.shared.waitCount)"
    }
}
