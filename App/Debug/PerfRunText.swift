import NibMarkdown
import NibPerf
import UIKit

#if DEBUG
/// DEBUG counters the Markdown note and text document editors add to while a `-NibPerfRun` plan types (PerfRun.swift).
@MainActor
enum PerfCounters {
    static var restyledUnits = 0
    static var restyledBlocks = 0
    static var edits = 0
    static var fragments = 0
    static func reset() { restyledUnits = 0; restyledBlocks = 0; edits = 0; fragments = 0 }
}

/// The typing and scrolling steps of `-NibPerfRun` for Markdown notes and text documents.
@MainActor
enum PerfRunText {
    static func register() {
        PerfRun.extraSteps["type"] = { args in await type(args) }
        PerfRun.extraSteps["scroll"] = { args in await scroll(args) }
        PerfRun.extraSteps["tablerows"] = { _ in tableRows() }
        PerfRun.extraSteps["caretafter"] = { args in
            guard let tv = textView() else { return ["error": "no text view"] }
            let r = (tv.textStorage.string as NSString).range(of: args.joined(separator: " "))
            guard r.location != NSNotFound else { return ["error": "not found"] }
            tv.becomeFirstResponder()
            tv.selectedRange = NSRange(location: r.location + r.length, length: 0)
            try? await Task.sleep(for: .milliseconds(300))
            return ["caret": r.location + r.length]
        }
        PerfRun.extraSteps["spellmark"] = { args in await spellMark(args.joined(separator: " ")) }
        PerfRun.extraSteps["menuundo"] = { _ in
            // Edit > Undo, as the Mac's Cmd-Z reaches it (`SpellMarkTextView.undoFromMenu`); the simulator's Cmd-Z
            // goes to UIKit's own Undo instead. Reports the text after it.
            guard let tv = textView() as? SpellMarkTextView else { return ["error": "no text view"] }
            tv.undoFromMenu(nil)
            try? await Task.sleep(for: .milliseconds(800))
            return ["text": tv.textStorage.string]
        }
        PerfRun.extraSteps["keys"] = { args in
            // `~` is Delete (Backspace), `^` is Return.
            for c in args.joined(separator: " ") {
                let ch = c == "~" ? "\u{7f}" : c == "^" ? "\r" : String(c)
                let key = c == "~" ? "delete" : c == "^" ? "return" : c == " " ? "space" : ch
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.main.async {
                        MacProbe.postEvent(type: 10, chars: ch, key: key, mods: 0)
                        MacProbe.postEvent(type: 11, chars: ch, key: key, mods: 0)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { done.resume() }
                    }
                }
            }
            return [:]
        }
    }

    /// `tablerows`: every line that starts with a pipe, its laid-out line count (a grid row is one line: a row of a wide
    /// table is one line as tall as its wrapped cells), which of them are wrapped to fit the column (`MDTableWrap`) and
    /// how tall, and whether the container reports itself simple (it always should).
    static func tableRows() -> [String: Any] {
        guard let tv = textView(), let tlm = tv.textLayoutManager else { return ["error": "no note"] }
        var pipeLines: [Int] = []
        var wrapped: [Bool] = []
        var heights: [Double] = []
        var widths: [Double] = []
        var tops: [Double] = []
        var stacked: [Bool] = []
        // A card's cells (the phone): the middle of each cell's first line, from the row's top.
        var cellMids: [[Double]] = []
        let ns = tv.textStorage.string as NSString
        var at = 0
        while at < ns.length {
            let line = ns.lineRange(for: NSRange(location: at, length: 0))
            if ns.character(at: line.location) == 124, let loc = tlm.location(tlm.documentRange.location, offsetBy: line.location),
               let end = tlm.location(loc, offsetBy: 1), let r = NSTextRange(location: loc, end: end) {
                tlm.ensureLayout(for: r)
                let f = tlm.textLayoutFragment(for: loc)
                pipeLines.append(f?.textLineFragments.count ?? -1)
                // Wrapped: one row layout over the whole line (an edit that left part of it unwrapped is not).
                let content = NSRange(location: line.location, length: line.length - (ns.character(at: NSMaxRange(line) - 1) == 10 ? 1 : 0))
                var whole = NSRange()
                let row = tv.textStorage.attribute(.mdTableWrap, at: line.location, longestEffectiveRange: &whole, in: content) as? MDTableWrap.Row
                wrapped.append(row != nil && whole == content)
                heights.append(Double(f?.layoutFragmentFrame.height ?? -1))
                tops.append(Double(tv.textContainerInset.top + (f?.layoutFragmentFrame.minY ?? 0)))
                widths.append(Double(row.map { ($0.bars.last ?? 0) - ($0.bars.first ?? 0) } ?? 0))
                stacked.append(row?.stacked ?? false)
                let top = Double(f?.textLineFragments.first?.typographicBounds.minY ?? 0)
                cellMids.append(row?.cells.map { c in Double(c.lines.first.map { ($0.top + $0.bottom) / 2 } ?? 0) + top } ?? [])
            }
            at = NSMaxRange(line)
        }
        // Tops and the column's left edge in the text view's coordinates (a UI test taps inside the rows from them).
        return ["pipeLines": pipeLines, "wrapped": wrapped, "heights": heights, "wrappedWidths": widths, "tops": tops,
                "stacked": stacked, "cellMids": cellMids,
                "columnX": Double(tv.textContainerInset.left + tv.textContainer.lineFragmentPadding),
                "contentOffsetY": Double(tv.contentOffset.y),
                "column": tv.textContainer.size.width - 2 * tv.textContainer.lineFragmentPadding,
                "simple": tv.textContainer.isSimpleRectangularTextContainer, "length": tv.textStorage.length]
    }

    /// `spellmark <text>`: once the note holds `<text>`, what the Mac's spelling checker does to the word around it (the
    /// simulator has no such checker): the same characters again, as they are, with a checker mark, as an undo step of
    /// its own ("Replace"). The caret stays. Reports the word. As on the Mac, the storage then fixes the paragraph's
    /// style up to its line break.
    static func spellMark(_ needle: String) async -> [String: Any] {
        for _ in 0..<300 {
            if let tv = textView(), tv.textStorage.string.contains(needle) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let tv = textView(), let m = tv.undoManager else { return ["error": "no text view"] }
        let ns = tv.textStorage.string as NSString
        let hit = ns.range(of: needle)
        guard hit.location != NSNotFound else { return ["error": "not found"] }
        func inWord(_ i: Int) -> Bool { UnicodeScalar(ns.character(at: i)).map(CharacterSet.alphanumerics.contains) ?? false }
        var lo = hit.location, hi = NSMaxRange(hit)
        while lo > 0, inWord(lo - 1) { lo -= 1 }
        while hi < ns.length, inWord(hi) { hi += 1 }
        let r = NSRange(location: lo, length: hi - lo)
        let word = ns.substring(with: r)
        let storage = tv.textStorage
        let old = storage.attributedSubstring(from: r)
        let marked = NSMutableAttributedString(attributedString: old)
        marked.addAttribute(NSAttributedString.Key("NSTextChecked"), value: true, range: NSRange(location: 0, length: marked.length))
        let caret = tv.selectedRange
        m.beginUndoGrouping()
        storage.replaceCharacters(in: r, with: marked)
        m.registerUndo(withTarget: storage) { $0.replaceCharacters(in: r, with: old) }
        m.setActionName("Replace")
        m.endUndoGrouping()
        tv.selectedRange = caret
        return ["word": word, "range": [r.location, r.length]]
    }

    /// The open editor's text view: a Markdown note's or a text document's.
    static func textView() -> UITextView? {
        var views = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map { $0 as UIView }
        while !views.isEmpty {
            let v = views.removeFirst()
            if let tv = v as? UITextView, tv.window != nil,
               tv.accessibilityIdentifier == "mdnote.text" || tv.accessibilityIdentifier == "textdoc.text" { return tv }
            views += v.subviews
        }
        return nil
    }

    /// `type <count> <end|middle|start>`: `count` letters (a space every 6th) as real AppKit key presses at that
    /// place, one every 60 ms. Main-thread CPU per key covers the key, the edit, restyling, layout and drawing.
    static func type(_ args: [Substring]) async -> [String: Any] {
        guard let tv = textView() else { return ["error": "no text view"] }
        let n = Int(args.first ?? "40") ?? 40
        let place = args.count > 1 ? String(args[1]) : "end"
        tv.becomeFirstResponder()
        let length = (tv.textStorage.string as NSString).length
        var loc = place == "start" ? 0 : place == "middle" ? length / 2 : length
        // Middle: the end of that line, so the typing lands in a paragraph, not inside markup.
        if place == "middle" {
            let s = tv.textStorage.string as NSString
            loc = NSMaxRange(s.lineRange(for: NSRange(location: loc, length: 0))) - 1
        }
        // Here: where the caret is (after `caretafter`, inside a table cell for example).
        if place == "here" { loc = tv.selectedRange.location }
        tv.selectedRange = NSRange(location: max(0, loc), length: 0)
        tv.scrollRangeToVisible(tv.selectedRange)
        _ = await PerfRun.settle(from: CACurrentMediaTime(), cpu0: PerfRun.mainCPU(), quiet: 0.4)
        PerfCounters.reset()
        var perKey: [Double] = []
        var syncKey: [Double] = []
        let letters = Array("abcdefghij")
        let t0 = CACurrentMediaTime()
        for i in 0..<n {
            let ch = i % 6 == 5 ? " " : String(letters[i % letters.count])
            let c0 = PerfRun.mainCPU()
            let s0 = CACurrentMediaTime()
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async {
                    MacProbe.postEvent(type: 10, chars: ch, key: ch == " " ? "space" : ch, mods: 0)
                    MacProbe.postEvent(type: 11, chars: ch, key: ch == " " ? "space" : ch, mods: 0)
                    syncKey.append((CACurrentMediaTime() - s0) * 1000)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { done.resume() }
                }
            }
            perKey.append(PerfRun.mainCPU() - c0)
        }
        let total = (CACurrentMediaTime() - t0) * 1000
        let sorted = perKey.sorted(), sync = syncKey.sorted()
        func p(_ v: [Double], _ q: Double) -> Double { Perf.percentile(v, q) }
        return ["keys": n, "place": place, "length": length,
                "cpuPerKeyMedianMs": p(sorted, 0.5), "cpuPerKeyP95Ms": p(sorted, 0.95), "cpuPerKeyMaxMs": sorted.last ?? 0,
                "keyEventWallMedianMs": p(sync, 0.5), "keyEventWallP95Ms": p(sync, 0.95),
                "restyledUnitsPerKey": Double(PerfCounters.restyledUnits) / Double(max(1, PerfCounters.edits)),
                "restyledBlocksPerKey": Double(PerfCounters.restyledBlocks) / Double(max(1, PerfCounters.edits)),
                "fragmentsPerKey": Double(PerfCounters.fragments) / Double(max(1, n)),
                "edits": PerfCounters.edits, "wallMs": total, "footprintMB": PerfRun.footprintMB()]
    }

    /// `scroll <steps> <points>`: moves the editor's scroller `points` down per frame-sized step (16 ms), then back
    /// to the top. Main-thread CPU per step; steps over 8 ms of CPU count as at risk of a missed 120 Hz frame.
    static func scroll(_ args: [Substring]) async -> [String: Any] {
        guard let tv = textView() else { return ["error": "no text view"] }
        // A text document in page view scrolls its page scroller, not the text view.
        var scroller: UIScrollView = tv
        var v: UIView? = tv.superview
        while let s = v {
            if let sv = s as? UIScrollView, sv.accessibilityIdentifier == "textdoc.pageScroller" { scroller = sv }
            v = s.superview
        }
        let steps = Int(args.first ?? "300") ?? 300
        let dy = CGFloat(Double(args.count > 1 ? String(args[1]) : "60") ?? 60)
        scroller.setContentOffset(.zero, animated: false)
        _ = await PerfRun.settle(from: CACurrentMediaTime(), cpu0: PerfRun.mainCPU(), quiet: 0.4)
        PerfCounters.reset()
        var per: [Double] = []
        for _ in 0..<steps {
            let c0 = PerfRun.mainCPU()
            let maxY = max(0, scroller.contentSize.height - scroller.bounds.height)
            scroller.contentOffset.y = min(maxY, scroller.contentOffset.y + dy)
            try? await Task.sleep(for: .milliseconds(16))
            per.append(PerfRun.mainCPU() - c0)
            if scroller.contentOffset.y >= maxY { break }
        }
        let sorted = per.sorted()
        return ["steps": per.count, "points": dy, "contentHeight": scroller.contentSize.height,
                "cpuPerStepMedianMs": Perf.percentile(sorted, 0.5), "cpuPerStepP95Ms": Perf.percentile(sorted, 0.95),
                "cpuPerStepMaxMs": sorted.last ?? 0, "stepsOver8ms": per.filter { $0 > 8 }.count,
                "fragments": PerfCounters.fragments, "footprintMB": PerfRun.footprintMB()]
    }
}
#endif
