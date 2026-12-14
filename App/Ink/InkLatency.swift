import UIKit
import QuartzCore
import Metal
import os
import Synchronization
import NibStroke

/// Ink latency: time from a touch's hardware timestamp to the moment a frame that can show it is on
/// screen (`MTLDrawable.presentedTime`), per stroke, for Nib's engine and for PencilKit, measured the
/// same way. Active with `-NibInkTiming` (engine, any build) and, in DEBUG, `-NibInkLatencyProbe`
/// (every `CAMetalLayer`, which is how PencilKit's live ink is seen).
///
/// Inputs:
/// - `noteTouch(_:timestamp:)` from every touch path on a page (TouchObserver for PencilKit tools, the
///   ink recognizer for the engine). Calls with the same timestamps from both are harmless.
/// - `enginePresented(newestTouch:presentedTime:)` from the engine renderer's `onPresented`.
/// - The probe: `-[CAMetalLayer nextDrawable]` is exchanged for a wrapper that tags each drawable with
///   the newest touch timestamp the app had seen when the drawable was taken (only while a pen is down)
///   and adds a presented handler. Nib's own ink layer is tagged `engine-probe` (registered with
///   `registerEngineLayer(_:)` or recognised by its delegate class name), every other Metal layer
///   `pencilkit`.
///
/// For each touch timestamp only the first presented frame counts (frames redrawn without new input do
/// not inflate the numbers). When the pen lifts, one line per source:
/// `[ink] latency <engine|engine-probe|pencilkit> p50 X ms p90 Y ms max Z ms (n frames)` and
/// `[ink] latency touch->main p50 X ms max Y ms (n events)`, plus a `latency-raw` line with every value
/// (stdout only) for pooled statistics.
///
/// Limits: the probe's tag is what the main thread had seen when
/// the layer asked for a drawable, not what the renderer actually encoded; presentedTime is when the
/// frame reached the display pipeline as reported by Core Animation (WindowServer composition on the
/// Mac and panel scan-out are not in it); a presentedTime of 0 means the drawable was dropped or the
/// platform does not report it, and those frames are counted, not timed. The iOS simulator SDK has no
/// presented handlers at all: there every source reports `unsupported`.
enum InkLatency {
    nonisolated static let isEnabled: Bool = ProcessInfo.processInfo.arguments.contains("-NibInkTiming")
        || probeRequested

    /// UserDefaults key of Ink Lab > Measure Ink Latency (DEBUG).
    nonisolated static let settingKey = "inkLabMetrics"

    /// `-NibInkLatencyProbe`, or the Ink Lab switch, in a DEBUG build.
    nonisolated static let probeRequested: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-NibInkLatencyProbe")
            || UserDefaults.standard.bool(forKey: settingKey)
        #else
        false
        #endif
    }()

    /// A pen is down on a page (any source).
    nonisolated static var isPenDown: Bool { state.withLock { $0.penDown } }

    nonisolated static let signposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "ink")

    nonisolated enum Source: String, Sendable, CaseIterable {
        case engine
        case engineProbe = "engine-probe"
        case pencilKit = "pencilkit"
    }

    nonisolated struct Frame: Sendable {
        var stroke: Int
        var source: Source
        var touch: TimeInterval
        var presented: CFTimeInterval
        /// The stroke's first touch (for the climb within the stroke).
        var began: TimeInterval
    }

    nonisolated struct LayerInfo: Sendable {
        var source: Source
        var name: String
    }

    nonisolated struct State: Sendable {
        var penDown = false
        var stroke = 0
        var began: TimeInterval = 0
        var newestTouch: TimeInterval = 0
        var ended: TimeInterval = 0
        var touchToMain: [Double] = []
        /// Touch-to-main delays of ended strokes not yet reported (a next stroke may have begun).
        var endedTouchToMain: [Int: [Double]] = [:]
        var endedAt: [Int: TimeInterval] = [:]
        var frames: [Frame] = []
        var layers: [ObjectIdentifier: LayerInfo] = [:]
        var engineLayers: Set<ObjectIdentifier> = []
        /// Strokes the engine drew; every other stroke is PencilKit's.
        var engineOwned: Set<Int> = []
        var probeInstalled = false
        var interval: OSSignpostIntervalState?
    }

    nonisolated static let state = Mutex(State())

    // MARK: Inputs

    /// A touch on a page reached the main thread. `timestamp` is the newest (coalesced) sample's.
    @MainActor
    static func noteTouch(_ phase: UITouch.Phase, timestamp: TimeInterval) {
        guard isEnabled else { return }
        installProbeIfRequested()
        let now = CACurrentMediaTime()
        var finished: Int?
        state.withLock { s in
            switch phase {
            case .began:
                // Both touch paths report the same began: start one stroke.
                if s.penDown && s.began == timestamp { return }
                s.penDown = true
                s.stroke += 1
                s.began = timestamp
                s.newestTouch = timestamp
                s.touchToMain = [now - timestamp]
                s.interval = signposter.beginInterval("ink stroke")
            case .moved, .stationary:
                guard s.penDown else { return }
                if timestamp > s.newestTouch {
                    s.newestTouch = timestamp
                    s.touchToMain.append(now - timestamp)
                }
            default:
                guard s.penDown else { return }
                if timestamp > s.newestTouch {
                    s.newestTouch = timestamp
                    s.touchToMain.append(now - timestamp)
                }
                s.penDown = false
                if let i = s.interval { signposter.endInterval("ink stroke", i) }
                s.interval = nil
                s.ended = timestamp
                s.endedTouchToMain[s.stroke] = s.touchToMain
                s.endedAt[s.stroke] = timestamp
                finished = s.stroke
            }
        }
        if let finished {
            // Presented handlers of the last frames arrive a few frames later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { InkMainTrace.measure("latency.report") { report(stroke: finished) } }
        }
    }

    /// The engine renderer presented a frame that showed input up to `newestTouch`.
    nonisolated static func enginePresented(newestTouch: TimeInterval, presentedTime: CFTimeInterval) {
        guard isEnabled, newestTouch > 0 else { return }
        record(.engine, touch: newestTouch, presented: presentedTime)
    }

    /// The stroke that just began is drawn by the engine (its recogniser took the touch). Called after
    /// `noteTouch(.began, ...)`; the run report attributes frames by owner.
    nonisolated static func markEngineStroke() {
        guard isEnabled else { return }
        state.withLock { s in
            guard s.penDown else { return }
            s.engineOwned.insert(s.stroke)
            if s.engineOwned.count > 512 { s.engineOwned = s.engineOwned.filter { $0 > s.stroke - 256 } }
        }
    }

    /// Every Metal layer the probe has seen, by source: its class, delegate, drawable size and settings
    /// (the run report stores them so an unknown layer can be identified from the JSON).
    nonisolated static var layerNames: [String: [String]] {
        state.withLock { s in
            var out: [String: [String]] = [:]
            for info in s.layers.values { out[info.source.rawValue, default: []].append(info.name) }
            return out.mapValues { Array(Set($0)).sorted() }
        }
    }

    /// Nib's ink layer, so the probe labels its frames `engine-probe` rather than `pencilkit`.
    nonisolated static func registerEngineLayer(_ layer: CALayer) {
        let id = ObjectIdentifier(layer)
        state.withLock { s in
            s.engineLayers.insert(id)
            s.layers[id] = nil
        }
    }

    nonisolated private static func record(_ source: Source, touch: TimeInterval, presented: CFTimeInterval) {
        let stroke = state.withLock { s -> Int in
            s.frames.append(Frame(stroke: s.stroke, source: source, touch: touch, presented: presented, began: s.began))
            // Keep memory bounded on long sessions: only recent strokes matter.
            if s.frames.count > 20_000 { s.frames.removeFirst(10_000) }
            return s.stroke
        }
        if presented > 0 {
            let ms = (presented - touch) * 1000
            signposter.emitEvent("ink present", "\(source.rawValue, privacy: .public) stroke \(stroke) \(ms, format: .fixed(precision: 2)) ms")
        }
    }

    // MARK: Probe (DEBUG)

    /// Installs the `nextDrawable` probe once when `-NibInkLatencyProbe` is on. Call at launch; the first
    /// touch also calls it.
    @MainActor
    static func installProbeIfRequested() {
        #if DEBUG
        guard probeRequested else { return }
        let install = state.withLock { s -> Bool in
            if s.probeInstalled { return false }
            s.probeInstalled = true
            return true
        }
        guard install else { return }
        let cls: AnyClass = CAMetalLayer.self
        guard let original = class_getInstanceMethod(cls, #selector(CAMetalLayer.nextDrawable)),
              let probe = class_getInstanceMethod(cls, #selector(CAMetalLayer.nib_latencyNextDrawable)) else {
            InkTiming.shared.emit("latency probe: nextDrawable not found, not installed")
            return
        }
        method_exchangeImplementations(original, probe)
        InkTiming.shared.emit("latency probe installed on -[CAMetalLayer nextDrawable]")
        #endif
    }

    #if DEBUG
    /// Called by the probe on whatever thread took the drawable.
    nonisolated static func tag(_ drawable: any CAMetalDrawable, layer: CAMetalLayer) {
        let id = ObjectIdentifier(layer)
        var newLayer: LayerInfo?
        let tagged = state.withLock { s -> (Source, TimeInterval)? in
            guard s.penDown, s.newestTouch > 0 else { return nil }
            let info: LayerInfo
            if let known = s.layers[id] {
                info = known
            } else {
                let delegateName = layer.delegate.map { String(describing: type(of: $0)) } ?? "nil"
                let engine = s.engineLayers.contains(id) || delegateName.contains("InkLayer")
                info = LayerInfo(source: engine ? .engineProbe : .pencilKit,
                                 name: "\(String(describing: type(of: layer))) delegate \(delegateName) \(Int(layer.drawableSize.width))x\(Int(layer.drawableSize.height)) maxDrawables \(layer.maximumDrawableCount) presentsWithTransaction \(layer.presentsWithTransaction)")
                s.layers[id] = info
                newLayer = info
            }
            return (info.source, s.newestTouch)
        }
        if let newLayer {
            let line = "latency probe: layer \(newLayer.source.rawValue) \(newLayer.name)"
            DispatchQueue.main.async { InkTiming.shared.emit(line) }
        }
        guard let tagged else { return }
        let source = tagged.0, touch = tagged.1
        #if targetEnvironment(simulator)
        // The simulator SDK has no presented handlers: counted as unpresented, reported unsupported.
        record(source, touch: touch, presented: 0)
        #else
        drawable.addPresentedHandler { d in
            record(source, touch: touch, presented: d.presentedTime)
        }
        #endif
    }
    #endif

    // MARK: Report

    /// Every stroke's first-presented latencies (ms) per source, and touch to main thread, pooled since
    /// launch, for UI tests on a device (`summary`, shown in the DEBUG status as `lat=`).
    @MainActor private static var pooled: [String: [Double]] = [:]

    /// `source:p50/p90/n` per source with values, joined by `|`; `-` before any.
    @MainActor static var summary: String {
        let parts = pooled.keys.sorted().compactMap { key -> String? in
            guard let v = pooled[key]?.sorted(), !v.isEmpty else { return nil }
            return String(format: "%@:%.1f/%.1f/%d", key, percentile(v, 0.5), percentile(v, 0.9), v.count)
        }
        return parts.isEmpty ? "-" : parts.joined(separator: "|")
    }

    @MainActor
    private static func report(stroke: Int) {
        let (frames, delays, ended, engineOwned) = state.withLock { s -> ([Frame], [Double], TimeInterval, Bool) in
            let f = s.frames.filter { $0.stroke == stroke }
            let owned = s.engineOwned.remove(stroke) != nil
            s.frames.removeAll { $0.stroke <= stroke }
            let delays = s.endedTouchToMain.removeValue(forKey: stroke) ?? []
            s.endedTouchToMain = s.endedTouchToMain.filter { $0.key > stroke }
            let end = s.endedAt.removeValue(forKey: stroke) ?? s.ended
            s.endedAt = s.endedAt.filter { $0.key > stroke }
            return (f, delays, end, owned)
        }
        let timing = InkTiming.shared
        var perSource: [String: [InkMetrics.LatencyFrame]] = [:]
        defer {
            let began = frames.first?.began ?? 0
            if began > 0 {
                InkRunReport.shared.addStroke(stroke, owner: engineOwned ? "engine" : "pencilkit", began: began,
                                              ended: max(ended, began), frames: perSource, touchToMain: delays)
            }
        }
        for source in Source.allCases {
            let mine = frames.filter { $0.source == source }
            guard !mine.isEmpty else { continue }
            // First presented frame per touch timestamp.
            var first: [TimeInterval: CFTimeInterval] = [:]
            var unpresented = 0
            for f in mine {
                guard f.presented > 0 else { unpresented += 1; continue }
                if let p = first[f.touch], p <= f.presented { continue }
                first[f.touch] = f.presented
            }
            let values = first.map { ($0.value - $0.key) * 1000 }.sorted()
            let began = mine.first?.began ?? 0
            perSource[source.rawValue] = first.map { InkMetrics.LatencyFrame(elapsed: $0.key - began, ms: ($0.value - $0.key) * 1000) }
                .sorted { $0.elapsed < $1.elapsed }
            guard !values.isEmpty else {
                timing.emit("latency \(source.rawValue) unsupported: presentedTime 0 for all \(mine.count) drawables (stroke \(stroke))")
                continue
            }
            timing.emit(String(format: "latency %@ p50 %.1f ms p90 %.1f ms max %.1f ms (%d frames, %d drawables, %d unpresented) stroke %d",
                               source.rawValue, percentile(values, 0.5), percentile(values, 0.9), values.last ?? 0,
                               values.count, mine.count, unpresented, stroke))
            if let key = InkLatencyAttribution.attributed(source: source.rawValue, owner: engineOwned ? "engine" : "pencilkit") {
                pooled[key, default: []] += values
            }
            print("[ink] latency-raw \(source.rawValue) stroke \(stroke) " + values.map { String(format: "%.2f", $0) }.joined(separator: ","))
        }
        if !delays.isEmpty {
            let d = delays.map { $0 * 1000 }.sorted()
            pooled["touch-main", default: []] += d
            timing.emit(String(format: "latency touch->main p50 %.1f ms max %.1f ms (%d events) stroke %d",
                               percentile(d, 0.5), d.last ?? 0, d.count, stroke))
            print("[ink] latency-raw touch->main stroke \(stroke) " + d.map { String(format: "%.2f", $0) }.joined(separator: ","))
        }
    }

    /// Nearest-rank percentile of sorted values.
    nonisolated static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p * Double(sorted.count)).rounded(.up)) - 1
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }
}

#if DEBUG
extension CAMetalLayer {
    /// After `installProbeIfRequested()` exchanged the two, this runs for `nextDrawable` and the call
    /// inside it reaches the original.
    @objc nonisolated dynamic func nib_latencyNextDrawable() -> (any CAMetalDrawable)? {
        let drawable = nib_latencyNextDrawable()
        if let drawable { InkLatency.tag(drawable, layer: self) }
        return drawable
    }
}
#endif
