import ReferatCore
import SwiftUI

struct RecordingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var deleting: SessionInfo?

    var body: some View {
        NavigationSplitView {
            List(model.sessions, selection: $selection) { s in
                VStack(alignment: .leading) {
                    Text(s.startedAt.formatted(date: .abbreviated, time: .shortened))
                    Text("\(s.app.name) · \(s.duration.map(AppModel.format) ?? "ikke klargjort")\(s.recovered ? " · gjenopprettet" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .contextMenu { Button("Flytt til papirkurven …", role: .destructive) { deleting = s } }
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
        .confirmationDialog("Flytte opptaket til papirkurven?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Flytt til papirkurven", role: .destructive) { if let d = deleting { model.trash(d) } }
        }
    }
}
