import ReferatTranscription
import SwiftUI

struct ModelsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Talemodeller") {
                ForEach(SpeechModel.all) { m in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.name)
                            Text(m.detail).font(.callout).foregroundStyle(.secondary)
                            Text("\(m.engine.rawValue) · \(m.approximateBytes.formatted(.byteCount(style: .file))) · \(m.license)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let p = model.downloads[m] {
                            ProgressView(value: p).frame(width: 90).accessibilityLabel("Laster ned \(m.name)")
                            Button("Avbryt") { model.cancelDownload(m) }
                        } else if model.installed.contains(m) {
                            Button("Slett") { model.remove(m) }.disabled(model.transcribing != nil)
                        } else {
                            Button("Last ned") { model.download(m) }
                        }
                    }
                }
            }
            Section("Hjelpemodeller") {
                ForEach(SpeechModel.support) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.name)
                        if !m.detail.isEmpty { Text(m.detail).font(.callout).foregroundStyle(.secondary) }
                        Text(m.license).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let p = model.supportDownload { ProgressView(value: p) }
                else if !model.hasSupport { Button("Last ned hjelpemodellene (ca. 42 MB)") { model.downloadSupport() } }
            }
            Section {
                picker("Modell for norsk", .norwegian)
                picker("Modell for engelsk", .english)
                Picker("Språk", selection: $model.language) {
                    Text("Norsk eller engelsk, velg automatisk").tag(SpokenLanguage?.none)
                    Text("Norsk").tag(SpokenLanguage?.some(.norwegian))
                    Text("Engelsk").tag(SpokenLanguage?.some(.english))
                }
            } footer: {
                Text("Nye opptak transkriberes automatisk når modellene er lastet ned. Nettverk brukes bare til å hente modeller og nye versjoner av appen.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshModels() }
    }

    private func picker(_ title: String, _ language: SpokenLanguage) -> some View {
        Picker(title, selection: .init(get: { model.preferred[language] ?? SpeechModel.all[0] }, set: { model.preferred[language] = $0 })) {
            ForEach(SpeechModel.all) { Text(model.installed.contains($0) ? $0.name : "\($0.name) (ikke lastet ned)").tag($0) }
        }
    }
}
