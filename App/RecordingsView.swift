import ReferatCore
import SwiftUI

struct RecordingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var deleting: SessionInfo?
    @State private var deletingAudio: SessionInfo?

    var body: some View {
        NavigationSplitView {
            List(model.sessions, selection: $selection) { s in
                VStack(alignment: .leading) {
                    HStack(spacing: 4) {
                        Text(s.startedAt.formatted(date: .abbreviated, time: .shortened))
                        if !s.hasAudio { Image(systemName: "speaker.slash").font(.caption).foregroundStyle(.secondary).help("Lyden er slettet").accessibilityLabel("Lyden er slettet") }
                    }
                    Text("\(s.app.name) · \(s.duration.map(AppModel.format) ?? "ikke klargjort")\(s.recovered ? " · gjenopprettet" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .contextMenu {
                    if s.state == .ready, s.hasAudio {
                        Button("Slett bare lyden …", role: .destructive) { deletingAudio = s }.disabled(model.isQueued(s.id))
                    }
                    Button("Flytt til papirkurven …", role: .destructive) { deleting = s }
                }
            }
            .frame(minWidth: 230)
        } detail: {
            if let s = model.sessions.first(where: { $0.id == selection }) {
                if s.state == .ready { SessionView(session: s, directory: model.store.directory(s.id)).id(s.id) }
                else {
                    ContentUnavailableView {
                        Label("Opptaket er ikke klargjort", systemImage: "waveform.badge.exclamationmark")
                    } actions: {
                        Button("Prøv igjen") { Task { await model.finalize([s]) } }.disabled(model.busy != nil || model.recordingSince != nil)
                    }
                }
            } else { ContentUnavailableView("Velg et opptak", systemImage: "waveform") }
        }
        .onAppear { model.reload() }
        .confirmationDialog("Slette lyden fra møtet?", isPresented: .init(get: { deletingAudio != nil }, set: { if !$0 { deletingAudio = nil } }), presenting: deletingAudio) { s in
            Button("Slett lyden", role: .destructive) { model.deleteAudio(s) }
        } message: { s in
            Text(model.store.transcripts(for: s.id).isEmpty
                 ? "Møtet er ikke transkribert, så ingenting av innholdet blir igjen. Dette kan ikke angres."
                 : "Teksten beholdes, men møtet kan ikke spilles av eller transkriberes på nytt. Dette kan ikke angres.")
        }
        .confirmationDialog("Flytte opptaket til papirkurven?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Flytt til papirkurven", role: .destructive) { if let d = deleting { model.trash(d) } }
        }
    }
}
