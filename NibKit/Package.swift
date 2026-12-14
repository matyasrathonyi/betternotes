// swift-tools-version: 6.2
import PackageDescription

var products: [Product] = [
    .library(name: "NibFormat", targets: ["NibFormat"]),
    .library(name: "NibStore", targets: ["NibStore"]),
    .library(name: "NibRender", targets: ["NibRender"]),
    .library(name: "NibEditing", targets: ["NibEditing"]),
    .library(name: "NibInk", targets: ["NibInk"]),
    .library(name: "NibShapes", targets: ["NibShapes"]),
    .library(name: "NibSearch", targets: ["NibSearch"]),
    .library(name: "NibPerf", targets: ["NibPerf"]),
    .library(name: "NibStroke", targets: ["NibStroke"]),
    // The Favorites summary the app writes for the Home Screen widget. Foundation only: the widget links it
    // instead of NibStore, which would copy the whole store into the extension.
    .library(name: "NibWidgetData", targets: ["NibWidgetData"]),
    // Nib's own ink file (`.nibink`, docs/FORMAT.md section 15): the codec only, no PencilKit.
    .library(name: "NibInkFile", targets: ["NibInkFile"]),
    // Main-thread hang detector (App/System/FieldHang.swift): suspends the main thread and walks its frames.
    .library(name: "NibHangProbe", targets: ["NibHangProbe"]),
    // Offline ink detectors and the field log decoder. Not linked into the app.
    .library(name: "NibInkLab", targets: ["NibInkLab"]),
    .executable(name: "nib-ink-check", targets: ["nib-ink-check"]),
    // A library import's plan, progress, report and journal, and the engine protocol the app imports through.
    .library(name: "NibImportModel", targets: ["NibImportModel"]),
    // The import's user-facing texts and log names (one file). Foundation only.
    .library(name: "NibImportWording", targets: ["NibImportWording"]),
    // Onboarding: the demo player's state machine, failure ladder and loop policy (no AVKit).
    .library(name: "NibDemoPlayback", targets: ["NibDemoPlayback"]),
    // First-run onboarding: the import summary's model (App/Onboarding/SummaryScreen.swift shows it).
    .library(name: "NibOnboarding", targets: ["NibOnboarding"]),
    // Onboarding tips: when a tip shows (rules, trigger counters, ledger, launch arguments). No UIKit.
    .library(name: "NibTips", targets: ["NibTips"]),
    // Text documents on pages: Core Text measuring, page breaks and PDF drawing off screen (no UIKit).
    .library(name: "NibTextLayout", targets: ["NibTextLayout"]),
    // Text documents in and out as Markdown and Word (.docx). Foundation only.
    .library(name: "NibTextExchange", targets: ["NibTextExchange"]),
    // The share extension's hand-off to the app through the App Group (Share/). Foundation only:
    // the extension links this and nothing of the store.
    .library(name: "NibShareInbox", targets: ["NibShareInbox"]),
    .library(name: "NibMarkdown", targets: ["NibMarkdown"]),
    .library(name: "NibVault", targets: ["NibVault"]),
    // Quick Look (system search part 3): what Finder's and Files' preview and thumbnail extensions draw. Never
    // NibStore: the extensions stay small.
    .library(name: "NibQuickLook", targets: ["NibQuickLook"]),
]

var targets: [Target] = [
    .target(name: "NibFormat"),
    .target(name: "NibStore", dependencies: ["NibFormat", "NibInkFile", "NibMarkdown"]),
    .target(name: "NibRender", dependencies: ["NibFormat"]),
    .target(name: "NibEditing", dependencies: ["NibFormat", "NibStore", "NibShapes", "NibInkFile", "NibStroke",
                                               "NibImportWording"]),
    .target(name: "NibInk", dependencies: ["NibStroke", "NibInkFile"]),
    .target(name: "NibStroke"),
    .target(name: "NibWidgetData"),
    .target(name: "NibInkFile", dependencies: ["NibStroke"]),
    .target(name: "NibHangProbe"),
    .target(name: "NibInkLab", dependencies: ["NibStroke"]),
    .executableTarget(name: "nib-ink-check", dependencies: ["NibInkLab", "NibStroke"]),
    .target(name: "NibShapes"),
    .target(name: "NibImportModel", dependencies: ["NibStore"]),
    .target(name: "NibImportWording"),
    .target(name: "NibSearch", dependencies: ["NibFormat"]),
    .target(name: "NibDemoPlayback", dependencies: ["NibImportWording"]),
    .target(name: "NibOnboarding", dependencies: ["NibImportModel", "NibImportWording"]),
    .target(name: "NibTips"),
    .target(name: "NibTextLayout", dependencies: ["NibFormat"]),
    .target(name: "NibTextExchange", dependencies: ["NibFormat", "NibMarkdown"]),
    .target(name: "NibShareInbox"),
    .target(name: "NibMarkdown"),
    .target(name: "NibVault", dependencies: ["NibMarkdown"]),
    .target(name: "NibPerf", dependencies: ["NibFormat", "NibStore", "NibRender"]),
    .target(name: "NibQuickLook", dependencies: ["NibFormat", "NibRender"]),
    .testTarget(name: "NibQuickLookTests", dependencies: ["NibQuickLook", "NibFormat"]),
    .testTarget(name: "NibFormatTests", dependencies: ["NibFormat"]),
    .testTarget(name: "NibMarkdownTests", dependencies: ["NibMarkdown", "NibEditing"]),
    .testTarget(name: "NibVaultTests", dependencies: ["NibVault", "NibMarkdown"]),
    .testTarget(name: "NibTextExchangeTests", dependencies: ["NibTextExchange", "NibFormat", "NibMarkdown", "NibTextLayout"], exclude: ["Fixtures"]),
    .testTarget(name: "NibStoreTests", dependencies: ["NibStore", "NibFormat", "NibMarkdown", "NibInkFile", "NibStroke"]),
    .testTarget(name: "NibRenderTests", dependencies: ["NibRender", "NibFormat"]),
    .testTarget(name: "NibEditingTests", dependencies: ["NibEditing", "NibFormat", "NibStore", "NibShapes", "NibInkFile",
                                                       "NibStroke"]),
    .testTarget(name: "NibInkTests", dependencies: ["NibInk", "NibShapes", "NibEditing", "NibStroke", "NibInkFile",
                                                    "NibStore", "NibFormat"]),
    .testTarget(name: "NibStrokeTests", dependencies: ["NibStroke"], exclude: ["Fixtures"]),
    .testTarget(name: "NibInkFileTests", dependencies: ["NibInkFile", "NibStroke"]),
    .testTarget(name: "NibInkLabTests", dependencies: ["NibInkLab", "NibStroke"]),
    .testTarget(name: "NibShapesTests", dependencies: ["NibShapes"]),
    .testTarget(name: "NibOnboardingTests", dependencies: ["NibOnboarding", "NibImportModel"]),
    .testTarget(name: "NibImportModelTests", dependencies: ["NibImportModel"]),
    .testTarget(name: "NibSearchTests", dependencies: ["NibSearch", "NibFormat", "NibStore", "NibInkFile", "NibStroke"]),
    .testTarget(name: "NibDemoPlaybackTests", dependencies: ["NibDemoPlayback"]),
    .testTarget(name: "NibTipsTests", dependencies: ["NibTips"]),
    .testTarget(name: "NibTextLayoutTests", dependencies: ["NibTextLayout", "NibFormat"]),
    .testTarget(name: "NibWidgetDataTests", dependencies: ["NibWidgetData"]),
    .testTarget(name: "NibShareInboxTests", dependencies: ["NibShareInbox", "NibTextExchange", "NibFormat"]),
    .testTarget(name: "NibPerfTests", dependencies: ["NibPerf", "NibFormat", "NibStore", "NibRender"]),
]


let package = Package(
    name: "NibKit",
    platforms: [.iOS(.v26), .macCatalyst(.v26), .macOS(.v26)],
    products: products,
    targets: targets
)
