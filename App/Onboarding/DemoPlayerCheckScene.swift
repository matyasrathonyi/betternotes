import AVFoundation
import NibDemoPlayback
import SwiftUI

// DEBUG only: Release and field builds leave this scene out (app size).
#if DEBUG

/// DEBUG: `-NibDemoPlayerCheck` opens Nib on the demo player alone instead of the library, for an iPad check of the
/// points Apple does not document. Release builds never show it.
///
/// Shows the clip in a card, the guide screen's main button exactly as `DemoPresentation` asks for it, a play and pause
/// button, a rebuild button (shuts the player down and makes a new one), and a readout: state machine (with PiP
/// possibility: notYet, possible, busyElsewhere, notAvailable), loop mode and count, and `diagnosticLine` every
/// 0.5 s (category, mix, other audio, isPictureInPicturePossible, layer attached, window, ready, rate). The event log
/// carries seconds since the player was built; the same lines go to the unified log (subsystem
/// com.matyasrathonyi.nib, category DemoPlayer).
///
/// Switches (also read by the real guide screen): `-NibDemoLoop looper|seek|once`, `-NibDemoMix YES|NO`,
/// `-NibDemoAutoPiP YES|NO`, `-NibDemoMuteInline YES|NO`. `-NibDemoVideo <absolute path>` plays another file.
struct DemoPlayerCheckScene: View {
    static var isRequested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-NibDemoPlayerCheck")
        #else
        false
        #endif
    }

    @State private var player = DemoPlayerCheckScene.makePlayer()
    @State private var audio = ""
    @State private var restores = 0
    private let ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    static func makePlayer() -> DemoPlayer {
        let a = ProcessInfo.processInfo.arguments
        var url = DemoPlayer.bundledVideoURL
        if let i = a.firstIndex(of: "-NibDemoVideo"), i + 1 < a.count { url = URL(fileURLWithPath: a[i + 1]) }
        return DemoPlayer(videoURL: url, posterTime: 0.75)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) { card; controls.frame(width: 360) }
            VStack(spacing: 20) { card; controls }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
        .onAppear { wire(player) }
        .onReceive(ticker) { _ in audio = player.diagnosticLine }
    }

    private var card: some View {
        // The video card stays mounted; the other visuals cover it (DemoPlayer's contract with the guide screen).
        ZStack {
            DemoVideoCard(player: player)
            switch player.presentation.visual {
            case .video:
                EmptyView()
            case .pictureInPictureInk:
                Text("In the small window").font(.title3).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground))
            case .drawnFallback:
                Text("Drawn fallback (video cannot play)").font(.title3).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground))
            }
        }
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .frame(minWidth: 320, maxWidth: 820)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityIdentifier("demoCheck.card")
    }

    private var controls: some View {
        let p = player.presentation
        let s = player.state
        return VStack(alignment: .leading, spacing: 12) {
            Text(p.bodyText).font(.body)
            switch p.mainButton {
            case .hidden:
                EmptyView()
            case .watch(let enabled), .showStepsHere(let enabled):
                Button(p.mainButtonTitle ?? "") { player.mainButtonTapped() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!enabled)
                    .accessibilityIdentifier("demoCheck.main")
            }
            HStack {
                Button(s.isPlaying ? "Pause inline" : "Play inline") {
                    s.isPlaying ? player.pauseInline() : player.playInline()
                }
                .buttonStyle(.bordered)
                Button("Rebuild player") {
                    player.shutDown()
                    let next = Self.makePlayer()
                    wire(next)
                    player = next
                }
                .buttonStyle(.bordered)
            }
            if let note = p.note { Text(note).foregroundStyle(.red).font(.footnote) }
            Divider()
            Group {
                Text("phase \(String(describing: s.phase)) | support \(String(describing: s.support)) | possibility \(String(describing: s.possibility))")
                Text("video \(String(describing: s.video)) | playing \(s.isPlaying ? "yes" : "no") | session \(s.sessionActive ? "active" : "off") | category \(s.categoryPrepared ? "prepared" : "untouched")")
                Text("loop \(player.activeLoopMode.rawValue) (asked \(player.config.loopMode.rawValue)) | loops \(player.loopCount) | restores \(restores)")
                Text("mix \(player.config.mixWithOthers ? "YES" : "NO") | autoPiP \(player.config.startsAutomaticallyFromInline ? "YES" : "NO") | muteInline \(player.config.mutesInline ? "YES" : "NO")")
                Text(audio)
            }
            .font(.footnote.monospaced())
            ScrollView {
                Text(player.log.suffix(24).joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
        }
    }

    private func wire(_ p: DemoPlayer) {
        p.onRestore = {
            restores += 1
            return true
        }
    }
}
#endif
