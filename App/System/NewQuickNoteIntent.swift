import AppIntents
import Foundation

/// New Quick Note: opens Betternotes on a new, empty Markdown note in the library's Inbox folder with the
/// keyboard up. Shortcuts, Spotlight and Siri run it from the app's App Shortcuts; the Control Center and Lock Screen
/// control (`QuickNoteControl` in Widgets/) runs it too, so this file is in both targets (Apple: a control's intent
/// that opens the app is part of the app and the widget extension, and runs in the app). Only the app does the work:
/// the widget extension's copy compiles without it (`NIB_WIDGETS`).
nonisolated struct NewQuickNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "New Quick Note"
    static let description = IntentDescription("Opens a new Markdown note in Betternotes, ready to type.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        #if !NIB_WIDGETS
        SystemRequests.shared.pending = .quickNote
        #endif
        return .result()
    }
}
