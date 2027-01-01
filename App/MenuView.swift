import ReferatCore
import SwiftUI

struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var updater = Updater.shared

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            if let start = model.recordingSince {
                HStack {
                    Label(inRoom ? "Tar opp mikrofonen" : "Tar opp \(model.selected?.name ?? "")", systemImage: "record.circle.fill").foregroundStyle(.red).font(.headline)
                    Spacer()
                    Text(model.elapsed(since: start)).monospacedDigit()
                }
                if !inRoom { TrackRow(name: "App", status: model.status.app) }
                TrackRow(name: inRoom ? "Lyd" : "Meg", status: model.status.mic)
                Button { model.stop() } label: { Label("Stopp opptak", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                    .controlSize(.large).buttonStyle(.borderedProminent).tint(.red)
            } else {
                Picker("Kilde", selection: $model.selected) {
                    Text("Velg kilde").tag(TargetApp?.none)
                    Text("Bare mikrofon (møte i rommet)").tag(TargetApp?.some(.microphone))
                    Divider()
                    ForEach(model.apps, id: \.self) { app in
                        Text(model.playing.contains(app) ? "\(app.name) (spiller lyd)" : app.name).tag(TargetApp?.some(app))
                    }
                }
                Toggle("Fjern bakgrunnsstøy", isOn: $model.removeNoise)
                    .help("Demper støy og løfter fram svake stemmer etter opptaket. Originallyden beholdes, og du kan endre valget for hvert møte.")
                Button { Task { await model.start() } } label: { Label("Start opptak", systemImage: "record.circle").frame(maxWidth: .infinity) }
                    .controlSize(.large).buttonStyle(.borderedProminent).disabled(!model.canStart)
            }
            if let busy = model.busy { HStack { ProgressView().controlSize(.small); Text(busy).foregroundStyle(.secondary) } }
            if let job = model.transcribing {
                HStack {
                    ProgressView(value: job.progress) { Text(job.label).font(.caption).foregroundStyle(.secondary) }
                    Button("Avbryt") { model.cancelTranscription() }.controlSize(.small)
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if updater.waiting {
                Text("Oppdateringen installeres når opptak og transkribering er ferdig.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let version = updater.available {
                Button { updater.check() } label: { Label("Versjon \(version) er klar …", systemImage: "arrow.down.circle") }
            }
            Divider()
            VStack(spacing: 0) {
                MenuRow(title: "Opptak", symbol: "list.bullet") { open("recordings") }
                MenuRow(title: "Innstillinger", symbol: "gearshape") { open("settings") }
            }
            .padding(.horizontal, -8)
            Divider()
            VStack(spacing: 0) {
                MenuRow(title: "Avslutt", symbol: "power") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, -8)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { if model.recordingSince == nil { model.refreshApps() } }
    }

    private var inRoom: Bool { model.selected?.isMicrophone == true }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }
}

/// En rad som ser ut som i en vanlig Mac-meny.
private struct MenuRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
                Text(title)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
    }
}

private struct TrackRow: View {
    let name: String
    let status: TrackStatus

    /// −60 dB til 0 dB som 0…1.
    private var level: Double { status.level > 0 ? max(0, min(1, 1 + 20 * log10(Double(status.level)) / 60)) : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name).frame(width: 36, alignment: .leading)
                ProgressView(value: level).tint(.green).accessibilityLabel("Lydnivå \(name)")
            }
            if let m = status.message {
                Label(m, systemImage: status.isWarning ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.caption).foregroundStyle(status.isWarning ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
