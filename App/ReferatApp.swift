import ReferatCore
import SwiftUI

@main
struct ReferatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environment(model)
        } label: {
            if let start = model.recordingSince {
                Image(nsImage: Self.recordingIcon)
                Text(model.elapsed(since: start))
            } else {
                Image(systemName: model.busy == nil ? "waveform" : "hourglass")
            }
        }
        .menuBarExtraStyle(.window)

        Window("Opptak", id: "recordings") { RecordingsView().environment(model) }
            .defaultSize(width: 1000, height: 680)
            .defaultLaunchBehavior(.suppressed)
        Window("Modeller", id: "models") { ModelsView().environment(model) }
            .defaultSize(width: 580, height: 640)
            .defaultLaunchBehavior(.suppressed)
        Window("Stemmer", id: "voices") { VoicesView().environment(model) }
            .defaultSize(width: 560, height: 520)
            .defaultLaunchBehavior(.suppressed)
        Window("Om Referat", id: "about") { AboutView() }
            .defaultSize(width: 460, height: 420)
            .defaultLaunchBehavior(.suppressed)
        Window("Lydprosesser", id: "diagnostics") { DiagnosticsView() }
            .defaultSize(width: 820, height: 380)
            .defaultLaunchBehavior(.suppressed)
    }

    private static let recordingIcon: NSImage = {
        let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
        let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Opptak pågår")!
            .withSymbolConfiguration(config)!
        image.isTemplate = false
        return image
    }()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // To kopier samtidig ville tolket hverandres opptak som krasj.
        let me = NSRunningApplication.current
        if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!).contains(where: { $0 != me }) {
            exit(0)
        }
        AppModel.shared.recoverInterrupted()
        Updater.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.systemDidWake() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) { AppModel.shared.stopForTermination() }
}
