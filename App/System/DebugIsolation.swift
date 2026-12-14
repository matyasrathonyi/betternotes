import Foundation
import NibEditing

/// DEBUG: with `-NibStorageRoot <name>` (a test library), per-user state that lives outside the
/// library (New Notebook defaults, saved templates) is kept apart per test library, so a UI test
/// starts from the defaults and never sees another run's templates. Release: always empty.
enum DebugIsolation {
    nonisolated static let suffix: String = {
        #if DEBUG
        if let root = LaunchArguments.testLibrary(in: ProcessInfo.processInfo.arguments) {
            return "-" + root.replacingOccurrences(of: "/", with: "_")
        }
        #endif
        return ""
    }()
}

extension TextToolDefaults {
    /// The Text tool's saved defaults (Pin Text Tool, Save as Default), kept per test library
    /// under `-NibStorageRoot`, like the other per-user state here. A tap on Pin Text Tool is saved at
    /// once, and a simulator left pinned by one run failed later runs: a pinned tool formats through
    /// its sub-bar (no floating `text.format` bar, BoardObjectsUITests.testTextBoxOnBoard) and shows
    /// no pin coach (PageSwipeAndCoachFlagsUITests.testCoachesOnForgetsSavedClosedFlags).
    static var appKey: String { "editorTextTool" + DebugIsolation.suffix }
}
