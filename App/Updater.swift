import AppKit
import Sparkle

/// Oppdaterer appen fra GitHub med Sparkle. Reglene for signaturer står i Info.plist (project.yml).
/// Bare utgitte bygg har adressen satt; det daglige bygget skal ikke bytte ut seg selv.
@MainActor @Observable
final class Updater: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = Updater()

    /// Ny versjon funnet i bakgrunnen, vist i menyen i stedet for et vindu som dukker opp.
    private(set) var available: String?
    /// Oppdateringen er klar, men venter til opptak og transkribering er ferdig.
    private(set) var waiting = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController?

    static let isEnabled = !(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? "").isEmpty
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    var checksAutomatically = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != checksAutomatically else { return }
            updater.automaticallyChecksForUpdates = checksAutomatically
        }
    }

    func start() {
        guard Self.isEnabled, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        refresh()
    }

    /// Brukeren kan ha svart i Sparkles eget vindu siden sist.
    func refresh() { checksAutomatically = controller?.updater.automaticallyChecksForUpdates ?? false }

    func check() { controller?.updater.checkForUpdates() }

    // MARK: SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if updateCheck != .updates, AppModel.shared.isWorking {
            throw NSError(domain: "Referat", code: 1, userInfo: [NSLocalizedDescriptionKey: "Referat er opptatt med et møte."])
        }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard AppModel.shared.isWorking else { return false }
        waiting = true
        Task {
            while AppModel.shared.isWorking { try? await Task.sleep(for: .seconds(1)) }
            waiting = false
            installHandler()
        }
        return true
    }

    // MARK: SPUStandardUserDriverDelegate

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { available = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { available = nil }

    func standardUserDriverWillFinishUpdateSession() { available = nil }
}
