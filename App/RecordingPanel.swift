import SwiftUI

/// Flytende merke som er synlig selv om menylinjeikonet er skjult bak hakket eller av Bartender.
@MainActor
final class RecordingPanel {
    private var panel: NSPanel?

    func show(model: AppModel) {
        let p = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: Badge().environment(model))
        p.contentView = view
        p.setContentSize(view.fittingSize)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.isMovableByWindowBackground = true
        if let f = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.maxX - p.frame.width - 16, y: f.maxY - p.frame.height - 12))
        }
        p.orderFrontRegardless()
        panel = p
    }

    func close() { panel?.close(); panel = nil }

    private struct Badge: View {
        @Environment(AppModel.self) private var model
        var body: some View {
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 10, height: 10)
                Text("Opptak \(model.recordingSince.map(model.elapsed) ?? "")").monospacedDigit()
                if model.status.app.isWarning || model.status.mic.isWarning {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Åpne Referat i menylinjen for detaljer")
                }
                Spacer(minLength: 0)
                Button("Stopp") { model.stop() }.controlSize(.small)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(width: 230)
            .background(.regularMaterial, in: Capsule())
        }
    }
}
