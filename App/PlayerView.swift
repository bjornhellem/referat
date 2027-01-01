import AVFoundation
import Combine
import ReferatCore
import SwiftUI

@MainActor @Observable
final class Player {
    private var players: [Track: AVAudioPlayer] = [:]
    private(set) var isPlaying = false
    private(set) var error: String?
    var time: Double = 0
    var volume: [Track: Float] = [.app: 1, .mic: 1] { didSet { for (t, p) in players { p.volume = volume[t] ?? 1 } } }

    var duration: Double { players.values.map(\.duration).max() ?? 0 }

    /// Volum per spor gir bare mening når det er flere.
    var hasSeveralTracks: Bool { players.count > 1 }
    var hasAudio: Bool { !players.isEmpty }

    /// nil når lyden er slettet.
    init(directory: URL?, tracks: [Track] = Track.allCases, clean: Bool = false) {
        guard let directory else { return }
        do {
            for t in tracks {
                let p = try AVAudioPlayer(contentsOf: directory.appending(path: clean ? "\(t.rawValue)-clean.caf" : AlignedRenderer.alignedName(t)))
                p.prepareToPlay()
                players[t] = p
            }
        } catch { self.error = "Kunne ikke åpne lydfilene: \(error.localizedDescription)" }
    }

    /// Begge spor startes på samme tidspunkt i lydenhetens klokke, så de holder følge.
    func play() {
        guard let first = players.values.first, !isPlaying else { return }
        if time >= duration - 0.05 { time = 0 }
        let at = first.deviceCurrentTime + 0.15
        for p in players.values { p.currentTime = time; p.play(atTime: at) }
        isPlaying = true
    }

    func pause() {
        for p in players.values { p.pause() }
        isPlaying = false
    }

    func seek(_ t: Double) {
        let was = isPlaying
        pause(); time = t
        if was { play() }
    }

    func tick() {
        guard isPlaying, let p = players.values.first else { return }
        if p.isPlaying { time = p.currentTime } else { pause(); time = duration }
    }
}

struct PlayerView: View {
    let player: Player
    let directory: URL
    @State private var dragging: Double?
    private let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 12) {
            if let e = player.error { Text(e).foregroundStyle(.red) }
            HStack {
                Button { player.isPlaying ? player.pause() : player.play() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title).frame(width: 40, height: 32)
                }
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityLabel(player.isPlaying ? "Pause" : "Spill av")
                Slider(value: .init(get: { dragging ?? player.time }, set: { dragging = $0 }), in: 0...max(player.duration, 0.1)) { editing in
                    if !editing, let d = dragging { player.seek(d); dragging = nil }
                }
                .accessibilityLabel("Posisjon")
                Text("\(AppModel.format(dragging ?? player.time)) / \(AppModel.format(player.duration))").monospacedDigit()
            }
            if player.hasSeveralTracks {
                Grid(alignment: .leading) {
                    row("App", .app)
                    row("Meg", .mic)
                }
            }
            Button("Vis filer i Finder") { NSWorkspace.shared.activateFileViewerSelecting([directory]) }.buttonStyle(.link)
        }
        .padding(16)
        .onReceive(timer) { _ in player.tick() }
        .onDisappear { player.pause() }
    }

    private func row(_ name: String, _ track: Track) -> some View {
        GridRow {
            Text(name)
            Toggle("På", isOn: .init(get: { (player.volume[track] ?? 0) > 0 }, set: { player.volume[track] = $0 ? 1 : 0 }))
            Slider(value: .init(get: { player.volume[track] ?? 1 }, set: { player.volume[track] = $0 }), in: 0...1)
                .frame(width: 220).accessibilityLabel("Volum \(name)")
        }
    }
}
