import ReferatCore
import ReferatTranscription
import SwiftUI

enum SettingsTab: Hashable { case general, models, voices, about }

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            Tab("Lydfiler", systemImage: "waveform", value: SettingsTab.general) { AudioFilesView() }
            Tab("Modeller", systemImage: "square.and.arrow.down", value: SettingsTab.models) { ModelsView() }
            Tab("Stemmer", systemImage: "person.2", value: SettingsTab.voices) { VoicesView() }
            Tab("Om", systemImage: "info.circle", value: SettingsTab.about) { AboutView() }
        }
        .frame(minWidth: 520, minHeight: 420)
    }
}

/// Hvor lenge lyden beholdes.
private struct AudioFilesView: View {
    /// Et valg som ville slettet lyd med en gang, og derfor må bekreftes.
    private struct Pending { var days: Int; var count: Int; var bytes: Int }
    @Environment(AppModel.self) private var model
    @State private var pending: Pending?
    @State private var bytes = 0

    var body: some View {
        Form {
            Section {
                Picker("Slett lyden automatisk", selection: .init(get: { model.audioRetention }, set: choose)) {
                    Text("Aldri").tag(Int?.none)
                    ForEach(AudioRetention.choices, id: \.self) { Text("Etter \($0) dager").tag(Int?.some($0)) }
                }
                LabeledContent("Lydfilene bruker", value: bytes.formatted(.byteCount(style: .file)))
            } footer: {
                Text("Fristen regnes fra siste transkribering. Lyden slettes for godt, og møtet kan da ikke spilles av eller transkriberes på nytt. Teksten beholdes. Lyden slettes aldri automatisk fra møter uten transkribert tekst, eller møter du har merket med «Behold lyden».")
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Vis opptakene i Finder") { NSWorkspace.shared.open(model.store.root) }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.reload(); measure() }
        .onChange(of: model.sessions) { measure() }
        .confirmationDialog(title, isPresented: .init(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { p in
            Button("Slett lyden nå", role: .destructive) { model.setAudioRetention(p.days) }
            Button("Avbryt", role: .cancel) {}
        } message: { p in
            Text("Det er over \(p.days) dager siden transkriberingen. Lydfilene tar \(p.bytes.formatted(.byteCount(style: .file))). Teksten beholdes. Dette kan ikke angres. Avbryt hvis du først vil merke noen av dem med «Behold lyden» i Opptak-vinduet.")
        }
    }

    private var title: String {
        let n = pending?.count ?? 0
        return n == 1 ? "Slette lyden fra 1 møte nå?" : "Slette lyden fra \(n) møter nå?"
    }

    private func choose(_ days: Int?) {
        guard let days else { model.setAudioRetention(nil); return }
        let expiring = model.audioExpiring(after: days)
        if expiring.isEmpty { model.setAudioRetention(days) }
        else { pending = Pending(days: days, count: expiring.count, bytes: expiring.reduce(0) { $0 + model.store.audioBytes($1.id) }) }
    }

    private func measure() { bytes = model.sessions.reduce(0) { $0 + model.store.audioBytes($1.id) } }
}
