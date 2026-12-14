import SwiftUI
import NibStroke
import UniformTypeIdentifiers
import NibEditing
import NibPerf

/// Troubleshooting > Advanced > `Debug Mode`, Nib's offline version: a switch that records
/// timings of Nib's own work and `Export Diagnostic Data`, a plain text report the user can look at
/// and share. Nib sends nothing.
struct DebugModeSettingsView: View {
    let store: LibraryStore
    let storage: StorageSession?
    @State private var enabled = DebugMode.isEnabled

    var body: some View {
        List {
            #if DEBUG
            InkLabSection()
            #endif
            Section {
                Toggle("Debug Mode", isOn: $enabled)
                    .accessibilityIdentifier("debugMode.toggle")
                    .onChange(of: enabled) { _, on in DebugMode.isEnabled = on }
            } footer: {
                Text("Records how long Betternotes takes to launch, open notebooks and draw thumbnails on this device, for the diagnostic report. Nothing leaves this device unless you share it.")
            }
            Section {
                ShareLink(item: DiagnosticReport(text: DiagnosticReport.make(store: store, storage: storage)),
                          preview: SharePreview("Betternotes Diagnostic Data")) {
                    Text("Export Diagnostic Data").frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("debugMode.export")
            } footer: {
                Text("A text file with the app and system versions, free space, library counts and the recorded timings. It contains no notebook titles or contents.")
            }
        }
        .settingsPage("Debug Mode")
    }
}

/// The Debug Mode switch, kept in UserDefaults and applied at launch (`PerfHarness.start`).
enum DebugMode {
    static let key = "debugModeEnabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            Perf.isRecording = newValue || ProcessInfo.processInfo.arguments.contains("-NibPerfLog")
        }
    }
}

/// `Export Diagnostic Data`: the report as a `.txt` file in the share sheet.
struct DiagnosticReport: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { report in
            let dir = FileManager.default.temporaryDirectory.appending(path: "Diagnostics-\(UUID().uuidString)",
                                                                       directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appending(path: "Betternotes Diagnostic Data.txt")
            try Data(report.text.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }

    /// Versions, device, storage, counts, settings (without custom words) and the timing table.
    @MainActor static func make(store: LibraryStore, storage: StorageSession?, date: Date = .now) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let free = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        var prefs = EditorPreferences.current
        prefs.customWords = []
        let prefsJSON = (try? JSONEncoder().encode(prefs)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
        var lines = [
            "Betternotes Diagnostic Data",
            "Date: \(date.ISO8601Format())",
            "App: \(version) (\(build))",
            "System: \(os)",
            "Device: \(model), \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : UIDevice.current.userInterfaceIdiom == .mac ? "Mac" : "iPhone")",
            "Low Power Mode: \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")",
            "Thermal state: \(ProcessInfo.processInfo.thermalState.rawValue)",
            "Free space: \(free ?? "?")",
            "Storage: \(storage?.mode?.rawValue ?? "?")",
            "Notebooks: \(store.items.filter(\.isNotebook).count)",
            "Folders: \(store.items.filter(\.isFolder).count)",
            "Recently Deleted: \(store.trashItems.count)",
            "Debug Mode: \(DebugMode.isEnabled ? "on" : "off")",
            "",
            "Settings:",
            prefsJSON,
            "",
            "Timings (ms):",
        ]
        lines.append(Perf.isRecording ? Perf.report() : "Turn on Debug Mode, use Betternotes, then export again to include timings.")
        return lines.joined(separator: "\n")
    }
}

#if DEBUG
/// DEBUG builds only (the ink harness): switches for testing on an iPad. Each
/// takes effect the next time Nib opens (close it in the app switcher, then open it again).
struct InkLabSection: View {
    @AppStorage("inkLabRecord") private var record = false
    @AppStorage("inkLabMetrics") private var metrics = false
    @AppStorage("inkLiveImmediate") private var immediate = false
    @AppStorage("inkPacerResync") private var resync = false

    var body: some View {
        Section {
            Toggle("Record Pencil Input", isOn: $record)
                .accessibilityIdentifier("inklab.record")
            Toggle("Measure Ink Latency", isOn: $metrics)
                .accessibilityIdentifier("inklab.metrics")
            Toggle("Restart Pacer After a Stall", isOn: $resync)
                .accessibilityIdentifier("inklab.resync")
            Toggle("Immediate Presentation", isOn: $immediate)
                .accessibilityIdentifier("inklab.immediate")
        } header: {
            Text("Ink Lab")
        } footer: {
            Text("Debug builds only. Changes apply the next time Nib opens. Recordings and latency reports are saved in Nib's Application Support folder (InkRecordings, InkRuns).")
        }
    }
}
#endif
