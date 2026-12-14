import UIKit
import NibFormat
import NibInk
import NibInkFile
import NibStroke

/// Note Replay: while a recording plays with Replay on, every page on screen shows
/// the strokes written so far in the recording at full strength and those still to come faded;
/// strokes not written during the recording are shown as they are. The link is each stroke's own
/// creation time mapped through the recording's spans (FORMAT.md section 12). The real canvas is only
/// made transparent (never given a different drawing), so the notebook can never save a replay
/// frame; ink written meanwhile still lands in the model and shows when replay ends.
/// Nib's own ink engine draws on the slot's `surface`, so that layer is hidden too, or its
/// strokes stayed on screen in full and nothing seemed to replay. The strokes and their
/// times come from the page's model (`EditorPage.ink`, its creation dates), drawn with `EngineInk.image`.
@MainActor
final class NoteReplay {
    private weak var editor: EditorViewController?
    private var recording: AudioRecording?
    /// Per page: audio time of each stroke (nil: not linked), for the drawing it was computed from.
    private var times: [PageID: (dates: [Date], times: [Double?])] = [:]
    /// Per slot: the page and number of revealed strokes it shows, to redraw only on a change.
    private var shown: [ObjectIdentifier: (page: PageID, revealed: Int, size: CGSize)] = [:]
    private var overlays: [ObjectIdentifier: UIImageView] = [:]
    private var canvases = NSHashTable<UIView>.weakObjects()
    private var engineLayers = NSHashTable<UIView>.weakObjects()
    private var lastFollowed: PageID?
    private var renderGeneration = 0
    /// One render at a time (overlapping renders on background threads were a suspect for the black
    /// patches seen during replay).
    private var renderTask: Task<Void, Never>?
    private(set) var isActive = false

    init(editor: EditorViewController) {
        self.editor = editor
    }

    /// Called on every playback change. Starts, updates or ends replay.
    func update() {
        let p = AudioPlayback.shared
        guard let editor, let session = editor.session, let r = p.recording, p.notebookID == session.notebookID,
              p.replay, p.isLoaded, editor.view.window != nil else {
            end()
            return
        }
        if recording?.id != r.id { end(); recording = r; times = [:]; lastFollowed = nil }
        isActive = true
        let t = p.currentTime
        // Follow the page being written on while playing (timeline dots).
        if p.isPlaying, let page = r.page(atAudio: t), page != lastFollowed {
            lastFollowed = page
            if let i = session.index(of: page), i != editor.stack.currentIndex { editor.stack.scrollTo(page: i, animated: true) }
        }
        for id in editor.stack.livePageIDs {
            guard let slot = editor.stack.slot(for: id), let i = session.index(of: id) else { continue }
            let page = session.pages[i]
            guard let drawing = page.ink else { continue }
            let pageTimes = strokeTimes(id, drawing: drawing, recording: r)
            let revealed = pageTimes.reduce(0) { $0 + (($1 ?? -1) <= t ? 1 : 0) }
            let key = ObjectIdentifier(slot)
            if !canvases.contains(slot.canvas) { canvases.add(slot.canvas) }
            slot.canvas.alpha = 0
            if !engineLayers.contains(slot.surface) { engineLayers.add(slot.surface) }
            slot.surface.alpha = 0
            let size = slot.bounds.size
            if let s = shown[key], s.page == id, s.revealed == revealed, s.size == size { continue }
            shown[key] = (id, revealed, size)
            render(slot: slot, key: key, drawing: drawing, times: pageTimes, t: t, pageSize: CGSize(width: page.size.w, height: page.size.h))
        }
    }

    private func strokeTimes(_ id: PageID, drawing: NibDrawing, recording r: AudioRecording) -> [Double?] {
        if let c = times[id], c.dates == drawing.dates { return c.times }
        let list = drawing.dates.map { r.audioTime(for: $0) }
        times[id] = (drawing.dates, list)
        return list
    }

    private func render(slot: PageSlotView, key: ObjectIdentifier, drawing: NibDrawing, times: [Double?], t: Double, pageSize: CGSize) {
        let overlay = overlays[key] ?? {
            let v = UIImageView()
            v.isUserInteractionEnabled = false
            v.accessibilityIdentifier = "audio.replay.overlay"
            overlays[key] = v
            return v
        }()
        if overlay.superview !== slot { slot.insertSubview(overlay, aboveSubview: slot.canvas) }
        overlay.frame = slot.bounds
        // Strokes still to come sit on their own layer at 20% (re-inking them with a
        // translucent colour rendered as black, pixelated blobs; the strokes are now drawn as they are).
        let future = overlay.subviews.first as? UIImageView ?? {
            let v = UIImageView()
            v.isUserInteractionEnabled = false
            v.alpha = 0.2
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.addSubview(v)
            return v
        }()
        future.frame = overlay.bounds
        var past: [EngineStroke] = [], coming: [EngineStroke] = []
        past.reserveCapacity(drawing.count)
        for (s, time) in zip(drawing.strokes, times) {
            if let time, time > t { coming.append(s) } else { past.append(s) }
        }
        let pastDrawing = past, futureDrawing = coming
        let screen = slot.window?.screen.scale ?? 2
        // Page points to slot points, capped so a deep zoom does not make huge images.
        let pointsPerPagePoint = pageSize.width > 0 ? slot.bounds.width / pageSize.width : 1
        let scale = min(pointsPerPagePoint * screen, 4096 / max(pageSize.width, pageSize.height, 1))
        renderGeneration += 1
        let generation = renderGeneration
        overlay.tag = generation
        let rect = CGRect(origin: .zero, size: pageSize)
        let previous = renderTask
        renderTask = Task.detached(priority: .userInitiated) {
            await previous?.value
            // Nib Ink strokes as Nib draws them (`EngineInk.image`, as the export does).
            func render(_ d: [EngineStroke]) -> UIImage? {
                guard !d.isEmpty, let ink = EngineInk.image(of: d, rect: rect, scale: scale) else { return nil }
                return UIImage(cgImage: ink, scale: scale, orientation: .up)
            }
            let pastImage = render(pastDrawing), futureImage = render(futureDrawing)
            let (a, b) = (pastImage, futureImage)
            await MainActor.run { [weak overlay, weak future] in
                guard let overlay, overlay.tag == generation else { return }
                overlay.image = a
                future?.image = b
            }
        }
    }

    /// Replay off, playback closed or the editor left: the real canvases come back.
    func end() {
        guard isActive || !overlays.isEmpty else { recording = nil; return }
        isActive = false
        for v in overlays.values { v.removeFromSuperview() }
        overlays = [:]
        shown = [:]
        for c in canvases.allObjects { c.alpha = 1 }
        canvases.removeAllObjects()
        for l in engineLayers.allObjects { l.alpha = 1 }
        engineLayers.removeAllObjects()
        recording = nil
        times = [:]
        lastFollowed = nil
    }
}
