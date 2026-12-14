import UIKit
import NibStroke

/// The tool's own shadow on the page while the Apple Pencil hovers: the held tool's silhouette, projected from the
/// Pencil's pose as Apple's own apps cast theirs. The model, the tools' 3D outlines and every number are in `ToolShadowModel` (NibStroke); this file
/// only puts it on screen.
///
/// One container layer in the page canvas (never the Metal surface), its origin at the tip and turned to the azimuth.
/// It holds `bandCount` copies of the outline as path shadows, each blurred as much as the shadow is at one distance from
/// the tip and masked to its alpha there (`ToolShadowModel.mask`, a quarter strength at most), so the shadow is crisp at
/// the tip and softer along the barrel. The container is rasterised with its own mask (the far-end fade) and its opacity
/// (the strength over the bands' scale): the bands join at fine precision and the faint result is quantised once, so the
/// page shows clean 1-level steps, not speckle or ripples (an earlier version drew six faint layers, each quantised
/// on its own). A hover
/// sample moves and turns the container; the outline is rebuilt only when the altitude (half a degree) or the roll (one
/// degree) changes, the bands only when the height or the altitude does; while the Pencil touches, coarser and off the
/// main thread. Nothing runs at rest.
typealias ToolSilhouette = ToolShadowTool

/// The Pencil's pose for one hover sample (canvas coordinates).
struct PencilPose: Equatable {
    var point: CGPoint
    /// 0 at the glass, 1 at the top of the hover range.
    var z: CGFloat
    /// Radians; nil without a Pencil Pro.
    var roll: Double?
    /// Direction the barrel points from the tip, in the canvas (radians, y down).
    var azimuth: CGFloat
    /// 0 lying flat, pi/2 upright.
    var altitude: CGFloat

    /// A right hander's resting pose (barrel toward the lower right, about 50 degrees up), for samples without one.
    static let restAzimuth: CGFloat = 0.6
    static let restAltitude: CGFloat = 0.9
}

@MainActor
final class ToolShadowLayer {
    nonisolated static let bandCount = 6
    /// Holds the bands: its origin is the tip, its x axis the barrel's direction on the page.
    let layer = CALayer()
    private var bands: [CALayer] = []
    private var masks: [CAGradientLayer] = []
    /// The far-end fade, the container's mask.
    private let fadeMask = CAGradientLayer()
    private(set) var silhouette: ToolShadowTool?
    /// The pose the outline and the bands were last built for (raw values: a rebuild needs a whole step of change, so a
    /// value jittering on a step's edge does not rebuild every sample).
    private var shapeKey = (altitude: -1.0, roll: 0.0)
    private var bandKey = (altitude: -1.0, z: -1.0)
    static let altitudeStep = Double.pi / 360, rollStep = Double.pi / 180, zStep = 0.01, opacityStep = 0.0005
    static let contactAltitudeStep = Double.pi / 120, contactRollStep = Double.pi / 60
    /// Outline rebuilds (test hooks: what a stroke costs).
    private(set) var rebuilds = 0
    private var bounds = CGRect.null
    /// Shown count and the last placement (test hooks and the field log): the visible length (points), the azimuth, the
    /// blur at the tip and at the barrel (sigma, points) and the strength.
    private(set) var shownCount = 0
    private(set) var drawn = (length: CGFloat(0), angle: CGFloat(0), blur: CGFloat(0), barrelBlur: CGFloat(0), opacity: Float(0))

    init() {
        let none: [String: CAAction] = ["position": NSNull(), "transform": NSNull(), "opacity": NSNull(), "hidden": NSNull(),
                                        "shadowPath": NSNull(), "shadowRadius": NSNull(), "shadowOpacity": NSNull(), "bounds": NSNull(),
                                        "frame": NSNull(), "colors": NSNull(), "locations": NSNull(), "sublayerTransform": NSNull(),
                                        "anchorPoint": NSNull()]
        layer.actions = none
        layer.isHidden = true
        layer.zPosition = 999   // under the hover preview's mark (1000), over the page
        layer.bounds = .zero
        // The six masked shadows are drawn once into a bitmap and reused while the Pencil only moves and turns (the
        // container's own position and rotation keep the cache); it is redrawn when the outline or the bands change. The
        // strength is the container's opacity, applied when the bitmap is composited (no redraw).
        layer.shouldRasterize = true
        layer.rasterizationScale = max(UITraitCollection.current.displayScale, 2)
        fadeMask.actions = none
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        layer.mask = fadeMask
        for _ in 0..<Self.bandCount {
            let band = CALayer()
            band.actions = none
            band.shadowColor = UIColor.black.cgColor
            band.shadowOffset = .zero
            band.shadowOpacity = 1
            let mask = CAGradientLayer()
            mask.actions = none
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            band.mask = mask
            layer.addSublayer(band)
            bands.append(band)
            masks.append(mask)
        }
    }

    /// `contact`: the Pencil is on the glass and the sample comes with a touch event. The outline then rebuilds only
    /// after `contactAltitudeStep` or `contactRollStep` of change (a hand writing turns the Pencil by a degree here and
    /// there; each rebuild redraws the rasterised bands), and it is built off the main thread (`buildInBackground`)
    /// while the shadow keeps its current outline, so a touch only moves and turns the cached bitmap.
    func show(_ tool: ToolShadowTool, pose: PencilPose, contact: Bool = false) {
        // Samples without tilt (a Pencil that reports none) take the resting pose.
        let altitude = pose.altitude > 0.001 ? Double(pose.altitude) : Double(PencilPose.restAltitude)
        let z = Double(min(max(pose.z, 0), 1))
        let opacity = ToolShadowModel.opacity(altitude: altitude, zOffset: z)
        guard opacity > 0.0005 else { return hide() }
        let roll = tool.turnsWithRoll ? pose.roll ?? 0 : 0
        let altitudeStep = contact ? Self.contactAltitudeStep : Self.altitudeStep
        let rollStep = contact ? Self.contactRollStep : Self.rollStep
        let shapeStale = tool != silhouette || abs(altitude - shapeKey.altitude) >= altitudeStep || abs(roll - shapeKey.roll) >= rollStep
        let bandStale = abs(altitude - bandKey.altitude) >= altitudeStep || abs(z - bandKey.z) >= Self.zStep
        if contact, tool == silhouette, !bounds.isNull, shapeStale || bandStale {
            buildInBackground(tool, altitude: altitude, roll: roll, z: z, shape: shapeStale)
        } else if shapeStale || bandStale {
            generation &+= 1
            if shapeStale { applyShape(tool, altitude: altitude, roll: roll, path: ToolShadowModel.outline(tool, altitude: altitude, roll: roll)) }
            bandKey = (altitude, z)
            placeBands(Self.bandValues(altitude: altitude, z: z))
        }
        let o = Float((opacity / Self.opacityStep).rounded() * Self.opacityStep)
        let groupOpacity = Float(Double(o) / ToolShadowModel.bandScale)
        if layer.opacity != groupOpacity { layer.opacity = groupOpacity }
        layer.position = pose.point
        layer.setAffineTransform(CGAffineTransform(rotationAngle: pose.azimuth))
        drawn.angle = pose.azimuth
        drawn.opacity = o
        if layer.isHidden { layer.isHidden = false; shownCount += 1 }
    }

    private func applyShape(_ tool: ToolShadowTool, altitude: Double, roll: Double, path: CGPath) {
        rebuilds += 1
        silhouette = tool
        shapeKey = (altitude, roll)
        bounds = path.boundingBoxOfPath
        for band in bands { band.shadowPath = path }
    }

    /// Bumped by every build on the main thread: a background build started before it is stale and is dropped.
    private var generation = 0
    private var building = false
    private static let builder = DispatchQueue(label: "com.matyasrathonyi.nib.toolshadow", qos: .userInteractive)

    /// What a background build hands back (a CGPath is immutable).
    private struct Built: @unchecked Sendable {
        var path: CGPath?
        var bands: BandValues
    }

    /// The outline and band values for a new pose, computed on `builder` and applied on the main thread in a later run
    /// loop turn (one at a time; a sample meanwhile that still differs starts the next).
    private func buildInBackground(_ tool: ToolShadowTool, altitude: Double, roll: Double, z: Double, shape: Bool) {
        guard !building else { return }
        building = true
        let started = generation
        Self.builder.async { [weak self] in
            let built = Built(path: shape ? ToolShadowModel.outline(tool, altitude: altitude, roll: roll) : nil,
                              bands: Self.bandValues(altitude: altitude, z: z))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.building = false
                    guard self.generation == started, self.silhouette == tool, !self.layer.isHidden else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    if let path = built.path { self.applyShape(tool, altitude: altitude, roll: roll, path: path) }
                    self.bandKey = (altitude, z)
                    self.placeBands(built.bands)
                    CATransaction.commit()
                }
            }
        }
    }

    struct BandValues: Sendable {
        var centres: [Double]
        var sigmas: [Double]
        var length: Double
    }

    nonisolated static func bandValues(altitude: Double, z: Double) -> BandValues {
        let (centres, sigmas) = ToolShadowModel.bands(altitude: altitude, zOffset: z, count: bandCount)
        return BandValues(centres: centres, sigmas: sigmas, length: ToolShadowModel.visibleLength(altitude: altitude, zOffset: z))
    }

    /// Each band's blur and its ramp along the length; the far-end fade on the container.
    private func placeBands(_ values: BandValues) {
        let centres = values.centres, sigmas = values.sigmas, length = values.length
        // Room for the widest band's blur on every side, so no mask edge cuts its tail.
        let margin = 4 * (sigmas.last ?? 0) * Self.radiusPerSigma + 4
        let frame = bounds.insetBy(dx: -margin, dy: -margin)
        guard frame.width > 1, frame.height > 1 else { return }
        // The container covers the bands (its bitmap when rasterised), its anchor at the tip (the local origin).
        layer.bounds = frame
        layer.anchorPoint = CGPoint(x: -frame.minX / frame.width, y: -frame.minY / frame.height)
        // The alphas are curved between band centres: eight stops per gap follow them.
        func locations(_ stops: [Double]) -> (stops: [Double], locations: [NSNumber]) {
            let s = Array(Set((stops + [Double(frame.minX), Double(frame.maxX)]).filter { $0 >= Double(frame.minX) && $0 <= Double(frame.maxX) })).sorted()
            return (s, s.map { NSNumber(value: ($0 - Double(frame.minX)) / Double(frame.width)) })
        }
        let ramp = locations(centres + zip(centres, centres.dropFirst()).flatMap { a, b in (1..<8).map { a + (b - a) * Double($0) / 8 } })
        for (i, band) in bands.enumerated() {
            band.shadowRadius = CGFloat(sigmas[i]) * Self.radiusPerSigma
            let mask = masks[i]
            mask.frame = frame
            mask.locations = ramp.locations
            mask.colors = ramp.stops.map { UIColor(white: 0, alpha: ToolShadowModel.mask(i, at: $0, centres: centres)).cgColor }
        }
        // The fade's two cubic halves, sampled finely enough that the linear gradient follows them.
        let pt = ToolShadowModel.pointsPerMM
        var fadeStops: [Double] = []
        for k in 0...10 { fadeStops.append(length - ToolShadowModel.fadeIn * pt * (1 - Double(k) / 10)) }
        for k in 1...14 { fadeStops.append(length + ToolShadowModel.fadeOut * pt * Double(k) / 14) }
        let fade = locations(fadeStops)
        fadeMask.frame = frame   // in the container's own coordinates, as the bands' masks
        fadeMask.locations = fade.locations
        fadeMask.colors = fade.stops.map { UIColor(white: 0, alpha: ToolShadowModel.fade(at: $0, length: length)).cgColor }
        drawn.length = CGFloat(length)
        drawn.blur = CGFloat(sigmas.first ?? 0)
        drawn.barrelBlur = CGFloat(sigmas.last ?? 0)
    }

    /// Core Animation's shadow radius for a Gaussian sigma (measured on the simulator render).
    /// DEBUG `-NibShadowRadiusPerSigma <v>` overrides it for that measurement.
    static let radiusPerSigma: CGFloat = {
        #if DEBUG
        if UserDefaults.standard.object(forKey: "NibShadowRadiusPerSigma") != nil { return CGFloat(UserDefaults.standard.double(forKey: "NibShadowRadiusPerSigma")) }
        #endif
        // Measured: a radius of 2 sigma came out twice as soft as the model, 1 sigma about 10 percent softer.
        return 0.9
    }()

    func hide() {
        guard !layer.isHidden else { return }
        layer.isHidden = true
    }

    var isShowing: Bool { !layer.isHidden }
}
