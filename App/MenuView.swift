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
                    Label("Tar opp \(model.selected?.name ?? "")", systemImage: "record.circle.fill").foregroundStyle(.red).font(.headline)
                    Spacer()
                    Text(model.elapsed(since: start)).monospacedDigit()
                }
                TrackRow(name: "App", status: model.status.app)
                TrackRow(name: "Meg", status: model.status.mic)
                Button { model.stop() } label: { Label("Stopp opptak", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                    .controlSize(.large).buttonStyle(.borderedProminent).tint(.red)
            } else {
                Picker("App", selection: $model.selected) {
                    Text("Velg app").tag(TargetApp?.none)
                    ForEach(model.apps, id: \.self) { app in
                        Text(model.playing.contains(app) ? "\(app.name) (spiller lyd)" : app.name).tag(TargetApp?.some(app))
                    }
                }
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
            HStack {
                Button("Opptak …") { open("recordings") }
                Button("Modeller …") { open("models") }
                Button("Stemmer …") { open("voices") }
                Button("Lydprosesser …") { open("diagnostics") }
                Button("Om …") { open("about") }
                Spacer()
                Button("Avslutt") { NSApp.terminate(nil) }
            }
            .buttonStyle(.link)
        }
        .padding(16)
        .frame(width: 440)
        .onAppear { if model.recordingSince == nil { model.refreshApps() } }
    }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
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
