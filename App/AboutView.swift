import SwiftUI

struct AboutView: View {
    @Environment(\.openWindow) private var openWindow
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
            Section {
                Button("Lydprosesser …") { openWindow(id: "diagnostics") }
                if let licenses {
                    Button("Lisenser for programvaren appen bygger på") { NSWorkspace.shared.open(licenses) }
                }
            } footer: {
                Text("«Lydprosesser» viser hvilke apper macOS melder at bruker lyd, og er til hjelp hvis en app ikke blir tatt opp.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { updater.refresh() }
    }
}
