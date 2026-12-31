import SwiftUI

struct AboutView: View {
    @State private var updater = Updater.shared
    private let licenses = Bundle.main.url(forResource: "Tredjepartslisenser", withExtension: "txt")

    var body: some View {
        @Bindable var updater = updater
        Form {
            Section {
                LabeledContent("Versjon", value: Updater.version)
                if Updater.isEnabled {
                    Toggle("Se etter nye versjoner automatisk", isOn: $updater.checksAutomatically)
                    Button("Se etter oppdateringer …") { updater.check() }
                } else {
                    Text("Dette er et utviklingsbygg og oppdateres ikke automatisk.").foregroundStyle(.secondary)
                }
            } footer: {
                Text("Nye versjoner hentes fra GitHub, og signaturen kontrolleres før de installeres. Lyd, tekst og stemmeprofiler sendes aldri.")
                    .foregroundStyle(.secondary)
            }
            if let licenses {
                Section { Button("Vis lisenser for programvaren appen bygger på") { NSWorkspace.shared.open(licenses) } }
            }
        }
        .formStyle(.grouped)
        .onAppear { updater.refresh() }
    }
}
