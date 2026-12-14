import SwiftUI
import UIKit

// DEBUG only: Release and field builds leave this scene out (app size).
#if DEBUG

/// DEBUG: `-NibInkAnimationDebug <asset>` opens Nib on one onboarding drawing instead of the library, to judge a
/// drawing and the player. `<asset>` is a bundle drawing's name or an absolute path to any `.nibink` file.
///
/// - `-NibInkAnimationProgress <0...1|auto>`: progress mode at that value; `auto` steps it by a tenth every 0.8 s.
/// - `-NibInkAnimationRepeats`: the banner's repeating scribble.
/// - `-NibInkAnimationCompare`: the display core and the Core Graphics renderer side by side.
/// - `-NibInkAnimationPath surface|image`: the renderer (InkAnimationView.defaultPath).
/// - `-NibInkAnimationResizeEvery <seconds>`: the stage switches between full width and a narrow column on that period
///   (a window resize or rotation as the view sees it: its bounds change while it plays).
/// - `-NibInkAnimationStill`: the still picture (`InkStill`) of the same drawing beside it, with its render time.
/// - `-NibAppearance light|dark` as everywhere.
///
/// Replay removes the drawing from the window and adds it again (a reappearance). Release builds never show it.
struct InkAnimationDebugScene: View {
    static var asset: String? {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-NibInkAnimationDebug"), i + 1 < a.count { return a[i + 1] }
        #endif
        return nil
    }

    let asset: String
    @State private var generation = 0
    @State private var progress: Double?
    @State private var auto = false
    @State private var repeats = ProcessInfo.processInfo.arguments.contains("-NibInkAnimationRepeats")
    @State private var meter = ""
    @State private var reduceMotion = InkAnimationView.reduceMotion
    private let compare = ProcessInfo.processInfo.arguments.contains("-NibInkAnimationCompare")
    private let still = ProcessInfo.processInfo.arguments.contains("-NibInkAnimationStill")
    @State private var stillMeter = ""
    private let ticker = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()
    @State private var narrow = false
    private let resizeEvery: Double? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-NibInkAnimationResizeEvery"), i + 1 < a.count else { return nil }
        return Double(a[i + 1])
    }()
    private let resizer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    @State private var resizeClock = 0.0

    init(asset: String) {
        self.asset = asset
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-NibInkAnimationProgress"), i + 1 < a.count {
            _auto = State(initialValue: a[i + 1] == "auto")
            _progress = State(initialValue: a[i + 1] == "auto" ? 0 : Double(a[i + 1]))
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                stage(nil)
                if compare { stage(.image) }
                if still {
                    VStack(spacing: 6) {
                        InkStill(asset, accessibilityLabel: "Still drawing \(asset)")
                            .accessibilityIdentifier("inkAnimation.still")
                        Text("still").font(.caption).foregroundStyle(.secondary)
                    }
                    .task {
                        try? await Task.sleep(for: .seconds(1))
                        stillMeter = InkStillCache.lastRender
                    }
                }
            }
            .id(generation)
            .frame(maxWidth: narrow ? 360 : .infinity, maxHeight: narrow ? 420 : .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
        }
        .padding(24)
        .background(Color(uiColor: .systemBackground))
        .onReceive(resizer) { _ in
            guard let every = resizeEvery, every > 0 else { return }
            resizeClock += 0.1
            if resizeClock >= every { resizeClock = 0; narrow.toggle() }
        }
        .onReceive(ticker) { _ in
            guard auto, let p = progress else { return }
            progress = p >= 1 ? 1 : min(p + 0.1, 1)
        }
    }

    private func stage(_ path: InkAnimationView.Path?) -> some View {
        VStack(spacing: 6) {
            InkAnimation(asset, palette: .lineWash(asset), progress: progress,
                         repeats: repeats,
                         accessibilityLabel: "Onboarding drawing \(asset)", path: path) {
                meter = InkAnimationView.lastMeter
            }
            .accessibilityIdentifier("inkAnimation.\(path?.rawValue ?? "default")")
            .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.25),
                                                                       style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            Text((path ?? InkAnimationView.defaultPath).rawValue).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button("Replay") { generation += 1; if auto { progress = 0 } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("inkAnimation.replay")
                Toggle("Repeats", isOn: $repeats).fixedSize()
                #if DEBUG
                Toggle("Reduce Motion", isOn: Binding(get: { reduceMotion }, set: { on in
                    reduceMotion = on
                    InkAnimationView.debugReduceMotion = on
                    NotificationCenter.default.post(name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
                })).fixedSize()
                    .accessibilityIdentifier("inkAnimation.reduceMotion")
                #endif
                if let p = progress {
                    Stepper("Progress \(Int((p * 100).rounded())) %", value: Binding(
                        get: { p }, set: { progress = min(max($0, 0), 1) }), in: 0...1, step: 0.1).fixedSize()
                    Toggle("Auto", isOn: $auto).fixedSize()
                }
            }
            Text(meter.isEmpty ? " " : meter).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityIdentifier("inkAnimation.meter")
            if still {
                Text(stillMeter.isEmpty ? " " : stillMeter).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("inkAnimation.stillMeter")
            }
        }
    }
}
#endif
