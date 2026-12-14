import Foundation
import Metal
import QuartzCore
import UIKit

/// The engine's calls into the ink instruments that are not ledger records: the drawable ring and the
/// field recorder's per-frame state. Empty in builds without NIB_INK.
///
/// Every call is generic: a ledger layer (`InkFrameLedger.makeLayer`, any kind) and the content id its
/// present carries. No engine class is named here, so a new display path adopts the instruments by
/// calling these, and deleting an old path needs no edit in the instrument files.
nonisolated enum InkInstrumentHooks {
    #if NIB_INK
    /// A GPU layer encoded its frame into `texture` (any thread, in the frame's command buffer). The
    /// drawable ring copies it in the same command buffer; the seam defect is injected here.
    /// `region`: the frame's pixel size when it fills only the top-left part of `texture`.
    static func encoded(_ texture: MTLTexture, region: (width: Int, height: Int)? = nil, layer: InkFrameLedger.Layer,
                        content: UInt64, in cb: MTLCommandBuffer) {
        if InkDefects.on(.seam) { InkSeamInjector.cut(texture, in: cb) }
        InkDrawableRing.shared?.capture(texture, region: region, layer: layer, content: content, in: cb)
    }

    /// That frame's ledger present was written (`sequence` is what `InkFrameLedger.present` returned).
    static func drawablePresented(layer: InkFrameLedger.Layer, content: UInt64, sequence: UInt64) {
        InkDrawableRing.shared?.presented(layer: layer, content: content, sequence: sequence)
    }

    /// A view-backed layer presented frame `content` (main thread, after its ledger present): the field
    /// log's per frame state, and in dump-all runs a CPU render of its layer tree into the ring.
    @MainActor static func surfacePresented(_ surface: any InkInstrumentedSurface, content: UInt64) {
        InkFieldRecorder.shared?.surfaceFrame(surface, content: content)
        InkDrawableRing.shared?.captureSurface(surface, content: content)
    }
    #else
    @inline(__always) static func encoded(_ texture: MTLTexture, region: (width: Int, height: Int)? = nil, layer: InkFrameLedger.Layer,
                                          content: UInt64, in cb: MTLCommandBuffer) {}
    @inline(__always) static func drawablePresented(layer: InkFrameLedger.Layer, content: UInt64, sequence: UInt64) {}
    @inline(__always) @MainActor static func surfacePresented(_ surface: any InkInstrumentedSurface, content: UInt64) {}
    #endif
}

/// A view-backed ink layer the instruments can describe per frame and render on the CPU (a Core
/// Animation layer tree: the drawable ring cannot copy it from the GPU). Any view adopts it in its own
/// file; the instruments never name the view's class.
@MainActor protocol InkInstrumentedSurface: AnyObject {
    /// The ledger layer id this view presents as.
    var instrumentLedgerLayerID: UInt32 { get }
    /// The layer tree to render for a ring frame; nil when it cannot be rendered on the CPU (Metal).
    var instrumentCaptureLayer: CALayer? { get }
    /// Screen pixels per screen point of the window it is in.
    var instrumentDisplayScale: CGFloat { get }
    /// Screen points per page point.
    var instrumentScale: CGFloat { get }
    /// Page bounds (page points) of everything it shows now; the ring renders this box (plus a margin).
    var instrumentStrokeBounds: CGRect { get }
    /// The per frame state for the field log (wire record `wetState`).
    var instrumentFrameState: InkSurfaceFrameState { get }
}

/// One frame of a view-backed ink layer, as the field log stores it (record kind 19, `wetState`; the
/// layout is fixed: NibInkLab decodes it).
struct InkSurfaceFrameState {
    var viewFrame: CGRect = .null
    var rootPosition: CGPoint = .zero
    /// Page points to the view's points (the root's sublayer transform).
    var sublayerTransform: CGAffineTransform = .identity
    var contentsScale: CGFloat = 0
    var lineWidth: CGFloat = 0
    var chunks = 0
    var tail = 0
    var chunkBounds: CGRect = .null
    var tailBounds: CGRect = .null
    var strokes = 0
    var visible: CGRect = .null
    var scale: CGFloat = 0
    /// The view layer's own transform, translation in page points.
    var layerTransform: CGAffineTransform = .identity
    var windowOrigin: CGPoint = .zero
}
