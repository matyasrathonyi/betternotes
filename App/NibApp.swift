import SwiftUI
import NibStore

@main
struct NibApp: App {
    @State private var storage = StorageSession()
    /// Quick actions and the external display scene for Presentation Mode arrive
    /// through the scene configuration it returns (App/System/SystemRequests.swift).
    @UIApplicationDelegateAdaptor(NibAppDelegate.self) private var appDelegate

    init() {
        InkCoreSelfTest.runIfRequested() // `-NibInkCoreTest <dir>`, DEBUG only (display core)
        InkNibSelfTest.runIfRequested() // `-NibInkNibTest <dir>`, DEBUG and NIB_INK (elliptical nib, GPU against CPU twin)
        InkTightQuadsTest.runIfRequested() // `-NibInkTightQuadsTest <dir>`, DEBUG and NIB_INK (tight quads, pixel identity)
        InkMaskSelfTest.runIfRequested() // `-NibInkMaskTest <dir>`, DEBUG and NIB_INK (eraser masks, GPU against CPU twins)
        InkLatency.installProbeIfRequested() // `-NibInkLatencyProbe`, DEBUG only
        InkHighlightTest.installIfRequested() // `-NibHighlightTest show|auto`, DEBUG only (highlighter)
        InkFramePacer.watchTextInput() // text input anywhere in the process ends immediate presentation
        // InkMetalWarmup starts once the library is shown (LibraryPerf) or an editor loads, whichever is first: built
        // from here it delayed the library's first frame on the simulator.
        InkGraphitePass.startLoading() // the graphite pass builds off the main thread from launch
        #if NIB_INK
        InkFieldStream.shared?.start() // the always-on field recorder (DEBUG and field builds)
        FieldHang.start() // always-on main-thread hang detector: `hang` events in the field log
        #endif
        LaunchTrace.mark("launch.appInit")
        FieldPerf.installSaveTiming()
        FieldPerf.installForegroundTiming()
        TapClock.install()
        EnergyFieldReport.start() // NIB_INK: an `energyIdle` field event when something keeps the display awake at rest
        EnergyProbe.install() // `-NibEnergyProbe`, DEBUG: the element `debug.energy` for the idle UI tests
        MacMenu.prepare() // the Mac menu bar's command methods; window tabbing off (before any window)
        MacWindows.prepare() // Mac: the windows open at quit come back with their documents
        NibPalette.installAppearance() // the switch green on every UISwitch and Toggle
        #if DEBUG
        // `-NibCoaches on` starts coach tests clean on any device: a closed Text tool hint or
        // a shown Pin or Highlight coach saved on a real iPad would otherwise keep them hidden.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-NibCoaches"), i + 1 < args.count, args[i + 1] == "on" {
            Lessons.restore()
        }
        DrawTimingLog.startStallWatch() // `-NibLogDrawTimes`: shape draw times and main thread stalls
        NarrowWindow.installIfRequested() // `-NibNarrowWindow <points>`: a Split View width on a headless simulator
        MacProbe.installIfRequested() // `-NibProbeDir <dir>`: scripted shots and menu dumps of this copy (Mac checks)
        DebugTrigger.start() // `notifyutil -p nib.debug.<pid>`: a panel or `tap:<id>` on demand (Mac screenshots)
        #endif
        PointerMenuTracker.installEverywhere() // the Mac: the app's own popup and context menus (`PointerMenu`)
        MacTabRing.install() // the Mac: Tab and Shift-Tab move a focus ring through the window's controls
        PerfHarness.start()
    }

    /// DEBUG only: `-NibAppearance light|dark` forces the appearance, for screenshots on a Mac
    /// without changing the system setting.
    static var forcedColorScheme: ColorScheme? {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "NibAppearance") {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
        #else
        return nil
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let asset = InkAnimationDebugScene.asset { // `-NibInkAnimationDebug <asset>` (onboarding)
                InkAnimationDebugScene(asset: asset)
                    .preferredColorScheme(Self.forcedColorScheme)
            } else if DemoPlayerCheckScene.isRequested { // `-NibDemoPlayerCheck` (onboarding)
                DemoPlayerCheckScene()
                    .preferredColorScheme(Self.forcedColorScheme)
            } else {
                StorageGate(storage: storage)
                    .preferredColorScheme(Self.forcedColorScheme)
            }
            #else
            StorageGate(storage: storage)
                .preferredColorScheme(Self.forcedColorScheme)
            #endif
        }
        .commands {
            AppCommands()
            // Edit > Find, Spelling and Grammar, Substitutions, Transformations, Speech: the system's own items, which the
            // text views and editors answer (the Mac; `MacMenu.build` leaves them out elsewhere).
            TextEditingCommands()
            // Cmd-W closes the open notebook instead of the whole window (see EditorMenu). The Mac's Close Tab and
            // Close Window are document commands (`MacMenu`).
            CommandGroup(replacing: .saveItem) {
                if !InputStyleMode.isPointerFirst {
                    Button("Close") { EditorMenu.close() }
                        .keyboardShortcut("w")
                }
            }
        }
        #if targetEnvironment(macCatalyst)
        // Mac: Settings in a window of its own (`SettingsWindow`), asked for by its activity.
        WindowGroup(id: SettingsWindow.role) {
            SettingsWindowRoot(storage: storage)
                .preferredColorScheme(Self.forcedColorScheme)
        }
        .handlesExternalEvents(matching: [SettingsWindow.activityType])
        #endif
    }
}
