#if DEBUG
import UIKit

/// DEBUG only: probe steps for pointer and trackpad checks. Events come from outside (the
/// `macinput` tool posts real CGEvents to this process); these steps tell the tool where to aim and read back what the
/// events did.
///
/// - `geometry`: the key window's content in global screen points (top-left origin), the factor from app points to
///   screen points, the window's app-point size and its window number (events posted to a process carry it, as
///   the window server's hit test would): `geometry x y w h factor appW appH titlebar t window n`.
/// - `scrollstate`: every visible scroll view in the key window larger than 120 x 120 app points: class,
///   accessibility identifier, frame in window points, content offset, content size, zoom scale (min, max), a scale
///   transform on its superviews, and the selected range of a text view.
@MainActor
enum MacProbeScroll {
    static func geometry() -> String {
        guard let ui = keyUIWindow() else { return "geometry: no UIWindow" }
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return "geometry: no NSApplication" }
        let visible = windows.filter { ($0.value(forKey: "isVisible") as? Bool) == true }
        let key = app.value(forKey: "keyWindow") as? NSObject
        func area(_ w: NSObject) -> CGFloat { let f = rect(w, "frame"); return f.width * f.height }
        guard let window = key.flatMap({ k in visible.contains(k) ? k : nil }) ?? visible.max(by: { area($0) < area($1) }),
              let content = window.value(forKey: "contentView") as? NSObject
        else { return "geometry: no NSWindow" }
        let frame = rect(window, "frame")
        let contentFrame = rect(content, "frame")  // in the window's coordinates, bottom-left origin
        guard let screens = (NSClassFromString("NSScreen") as? NSObject.Type)?.value(forKey: "screens") as? [NSObject],
              let primary = screens.first else { return "geometry: no screen" }
        let screenHeight = rect(primary, "frame").height
        let factor = contentFrame.width / max(ui.bounds.width, 1)
        // The UIWindow fills the content view from its top: global top-left of the content.
        let x = frame.minX + contentFrame.minX
        let top = frame.minY + contentFrame.maxY
        let y = screenHeight - top
        // The UIWindow may sit below a title bar inside the content view: its height in screen points tells.
        let uiHeight = ui.bounds.height * factor
        let offset = contentFrame.height - uiHeight
        let number = (window.value(forKey: "windowNumber") as? Int) ?? 0
        return String(format: "geometry %.1f %.1f %.1f %.1f %.5f %.1f %.1f titlebar %.1f window %d", x, y + offset,
                      contentFrame.width, uiHeight, factor, ui.bounds.width, ui.bounds.height, offset, number)
    }

    static func scrollState() -> String {
        guard let ui = keyUIWindow() else { return "scrollstate: no window" }
        var out: [String] = []
        var views: [UIView] = (ui.windowScene?.windows ?? [ui]).filter { !$0.isHidden }
        while let v = views.first {
            views.removeFirst()
            guard !v.isHidden, v.alpha > 0.01 else { continue }
            if let s = v as? UIScrollView, s.window != nil, s.bounds.width >= 120, s.bounds.height >= 120 {
                let f = s.convert(s.bounds, to: nil)
                var line = String(format: "%@ id=%@ frame=%.0f,%.0f,%.0fx%.0f offset=%.1f,%.1f size=%.0fx%.0f zoom=%.4f(%.3f-%.3f) inset=%.0f,%.0f,%.0f,%.0f",
                                  String(describing: type(of: s)), s.accessibilityIdentifier ?? "-",
                                  f.minX, f.minY, f.width, f.height, s.contentOffset.x, s.contentOffset.y,
                                  s.contentSize.width, s.contentSize.height, s.zoomScale, s.minimumZoomScale,
                                  s.maximumZoomScale, s.adjustedContentInset.top, s.adjustedContentInset.left,
                                  s.adjustedContentInset.bottom, s.adjustedContentInset.right)
                var up = s.superview
                while let u = up, !(u is UIWindow) {
                    if !u.transform.isIdentity { line += String(format: " scaled=%.4f", u.transform.a); break }
                    up = u.superview
                }
                if let t = s as? UITextView {
                    line += " selection=\(t.selectedRange.location),\(t.selectedRange.length) first=\(t.isFirstResponder)"
                }
                out.append(line)
            }
            views += v.subviews
        }
        return "scrollstate \(out.count)\n" + out.joined(separator: "\n")
    }

    /// `scrollers`: every visible scroll view's scroll indicators (UIKit's private subviews whose class name says
    /// indicator or scroller): class, frame in window points, alpha, and the part of it no ancestor clips (`seen`).
    static func scrollers() -> String {
        // Every window of every scene: Settings is a sheet with its own window.
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard !windows.isEmpty else { return "scrollers: no window" }
        var out: [String] = []
        var views: [UIView] = windows
        // Presented sheets (Settings): their views, whether or not the system gave them a window of the scene.
        for w in windows {
            var top = w.rootViewController
            while let next = top?.presentedViewController {
                top = next
                if next.view.window.map({ !windows.contains($0) }) ?? true { views.append(next.view) }
            }
        }
        while let v = views.first {
            views.removeFirst()
            guard !v.isHidden, v.alpha > 0.01 else { continue }
            if let s = v as? UIScrollView, s.window != nil, s.bounds.width >= 10, s.bounds.height >= 60 {
                let f = s.convert(s.bounds, to: nil)
                var line = String(format: "%@ id=%@ frame=%.0f,%.0f,%.0fx%.0f offset=%.1f size=%.0f v=%d h=%d",
                                  String(describing: type(of: s)), s.accessibilityIdentifier ?? "-",
                                  f.minX, f.minY, f.width, f.height, s.contentOffset.y, s.contentSize.height,
                                  s.showsVerticalScrollIndicator ? 1 : 0, s.showsHorizontalScrollIndicator ? 1 : 0)
                // Its recognisers: class, enabled, touch types, the pan's minimum touches.
                for g in s.gestureRecognizers ?? [] {
                    let pan = (g as? UIPanGestureRecognizer).map { " min=\($0.minimumNumberOfTouches)" } ?? ""
                    let types = g.allowedTouchTypes.map { "\($0.intValue)" }.joined(separator: "/")
                    line += "\n  g \(type(of: g)) on=\(g.isEnabled ? 1 : 0) types=\(types)\(pan) state=\(g.state.rawValue)"
                }
                for sub in s.subviews {
                    let name = String(describing: type(of: sub))
                    for g in sub.gestureRecognizers ?? [] where name.localizedCaseInsensitiveContains("scroller") {
                        line += "\n  scroller g \(type(of: g)) on=\(g.isEnabled ? 1 : 0) types=\(g.allowedTouchTypes.map { "\($0.intValue)" }.joined(separator: "/"))"
                    }
                    guard name.localizedCaseInsensitiveContains("indicator") || name.localizedCaseInsensitiveContains("scroller")
                    else { continue }
                    let r = sub.convert(sub.bounds, to: nil)
                    // What the ancestors that clip leave of it.
                    var seen = r
                    var up: UIView? = sub.superview
                    while let u = up {
                        if u.clipsToBounds || u is UIWindow { seen = seen.intersection(u.convert(u.bounds, to: nil)) }
                        up = u.superview
                    }
                    line += String(format: "\n  %@ frame=%.1f,%.1f,%.1fx%.1f alpha=%.2f hidden=%d seen=%.1f,%.1f,%.1fx%.1f",
                                   name, r.minX, r.minY, r.width, r.height, sub.alpha, sub.isHidden ? 1 : 0,
                                   seen.isNull ? 0 : seen.minX, seen.isNull ? 0 : seen.minY,
                                   seen.isNull ? 0 : seen.width, seen.isNull ? 0 : seen.height)
                }
                out.append(line)
            }
            views += v.subviews
        }
        return "scrollers \(out.count)\n" + out.joined(separator: "\n")
    }

    /// `watchjumps`: logs (NSLog, `[NibProbe] jump`) the call stack of each scroll of the key window's text views
    /// that no drag or deceleration made (its first step, at most one per half second), to find what scrolls a
    /// document away.
    static func watchJumps() -> String {
        DocumentTextView.logsScrollRequests = true
        guard let ui = keyUIWindow() else { return "watchjumps: no window" }
        var views: [UIView] = [ui], n = 0
        while let v = views.first {
            views.removeFirst()
            if let t = v as? UITextView, t.bounds.height > 120 {
                jumpWatches.append(t.observe(\.contentOffset, options: [.old, .new]) { tv, change in
                    // The first step of each scroll the user's fingers or wheel did not make (one per half second).
                    guard let a = change.oldValue, let b = change.newValue, abs(b.y - a.y) > 2,
                          !tv.isDragging, !tv.isDecelerating, CACurrentMediaTime() - lastJump > 0.5 else { return }
                    lastJump = CACurrentMediaTime()
                    NSLog("[NibProbe] jump %.0f -> %.0f\n%@", a.y, b.y, Thread.callStackSymbols.prefix(30).joined(separator: "\n"))
                })
                n += 1
            }
            views += v.subviews
        }
        return "watchjumps \(n)"
    }
    nonisolated(unsafe) private static var jumpWatches: [NSKeyValueObservation] = []
    nonisolated(unsafe) private static var lastJump: CFTimeInterval = 0

    /// The largest window of the key scene (the document window, not a menu's).
    private static func keyUIWindow() -> UIWindow? {
        let scene = MacMenu.keyWindowScene() ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first { $0.activationState != .unattached }
        return scene?.windows.filter { !$0.isHidden }.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    private static func rect(_ o: NSObject, _ key: String) -> CGRect {
        (o.value(forKey: key) as? NSValue)?.cgRectValue ?? .zero
    }
}
#endif
