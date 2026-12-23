import ReferatCore
import SwiftUI

/// Viser hvilke prosesser som bruker lyd, og hvilken app Referat knytter dem til.
struct DiagnosticsView: View {
    @State private var processes: [AudioProcess] = []

    var body: some View {
        Table(processes) {
            TableColumn("Spiller") { Text($0.isPlaying ? "Ja" : "") }.width(50)
            TableColumn("PID") { Text(String($0.pid)) }.width(60)
            TableColumn("Bundle-ID", value: \.bundleID)
            TableColumn("Tilhører") { Text($0.ownerPaths.map { URL(filePath: $0).lastPathComponent }.joined(separator: ", ")) }
            TableColumn("Program") { Text($0.path).help($0.path) }
        }
        .toolbar {
            Button("Kopier", systemImage: "doc.on.doc") {
                let text = processes.map { "\($0.isPlaying ? "SPILLER" : "-")\t\($0.pid)\t\($0.bundleID)\t\($0.ownerPaths.joined(separator: ","))\t\($0.path)" }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text.joined(separator: "\n"), forType: .string)
            }
        }
        .task {
            while !Task.isCancelled {
                processes = AudioProcess.all().sorted { ($0.isPlaying ? 0 : 1, $0.pid) < ($1.isPlaying ? 0 : 1, $1.pid) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
