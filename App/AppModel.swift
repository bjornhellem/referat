import AppKit
import AVFoundation
import ReferatCore
import ReferatTranscription

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let store = RecordingStore()
    private(set) var apps: [TargetApp] = []
    private(set) var playing: Set<TargetApp> = []
    var selected: TargetApp?
    private(set) var status = RecordingStatus()
    private(set) var recordingSince: Date?
    private(set) var now = Date.now
    private(set) var sessions: [SessionInfo] = []
    /// Tekst mens et opptak klargjøres.
    private(set) var busy: String?
    var error: String?

    private var engine: RecordingEngine?
    private var session: SessionInfo?
    private var starting = false
    private var activity: NSObjectProtocol?
    private var clock: Timer?
    private let panel = RecordingPanel()

    // MARK: Transkribering
    struct Job { var sessionID: String; var model: SpeechModel?; var progress: Double; var label: String }
    let modelStore = ModelStore()
    /// Modellen som brukes for hvert språk når valget er automatisk.
    var preferred: [SpokenLanguage: SpeechModel] = [
        .norwegian: AppModel.savedModel(.norwegian) ?? SpeechModel.all[0],
        .english: AppModel.savedModel(.english) ?? SpeechModel.all[2],
    ] {
        didSet { for (l, m) in preferred { UserDefaults.standard.set(m.id, forKey: "model-\(l.rawValue)") } }
    }
    private static func savedModel(_ l: SpokenLanguage) -> SpeechModel? {
        SpeechModel.all.first { $0.id == UserDefaults.standard.string(forKey: "model-\(l.rawValue)") }
    }
    var canTranscribe: Bool { hasSupport && preferred.values.contains(where: installed.contains) }
    /// nil betyr at språket velges ut fra lyden.
    var language: SpokenLanguage? = UserDefaults.standard.string(forKey: "language").flatMap(SpokenLanguage.init) {
        didSet { UserDefaults.standard.set(language?.rawValue, forKey: "language") }
    }
    private(set) var installed: Set<SpeechModel> = []
    private(set) var downloads: [SpeechModel: Double] = [:]
    private(set) var transcribing: Job?
    private(set) var hasSupport = false
    /// 0…1 mens hjelpemodellene lastes ned alene.
    private(set) var supportDownload: Double?
    /// Økes når et resultat er lagret, så åpne visninger leser på nytt.
    private(set) var transcriptVersion = 0
    private var downloadTasks: [SpeechModel: Task<Void, Never>] = [:]
    private var queue: [(info: SessionInfo, model: SpeechModel?, language: SpokenLanguage?, speakers: Int?)] = []
    private var worker: Task<Void, Never>?

    var canStart: Bool { selected != nil && recordingSince == nil && !starting }

    private init() { sessions = store.list(); refreshModels() }

    func elapsed(since start: Date) -> String { Self.format(max(0, now.timeIntervalSince(start))) }

    static func format(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    func refreshApps() {
        let processes = AudioProcess.all()
        let own = Bundle.main.bundleIdentifier
        apps = NSWorkspace.shared.runningApplications.compactMap { a in
            guard a.activationPolicy == .regular, a.bundleIdentifier != own, let url = a.bundleURL else { return nil }
            return TargetApp(name: a.localizedName ?? url.deletingPathExtension().lastPathComponent,
                             bundleID: a.bundleIdentifier ?? "", path: url.path)
        }
        playing = Set(apps.filter { app in processes.contains { $0.isPlaying && $0.belongs(to: app) } })
        func rank(_ a: TargetApp) -> Int { a.bundleID.hasPrefix("com.microsoft.teams") ? 0 : playing.contains(a) ? 1 : 2 }
        apps.sort { (rank($0), $0.name.lowercased()) < (rank($1), $1.name.lowercased()) }
        if selected.map({ !apps.contains($0) }) ?? true {
            selected = apps.first { rank($0) == 0 } ?? apps.first { rank($0) == 1 }
        }
    }

    func start() async {
        guard canStart, let app = selected else { return }
        starting = true
        defer { starting = false }
        error = nil
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            error = "Referat mangler tilgang til mikrofonen. Gi tilgang i Systeminnstillinger → Personvern og sikkerhet → Mikrofon."
            return
        }
        do {
            let free = try URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage ?? .max
            guard free > 3_000_000_000 else { throw ReferatError("For lite ledig disk. Et opptak trenger minst 3 GB.") }
            let info = try store.create(app: app)
            let engine = try RecordingEngine(app: app, directory: store.directory(info.id)) { status in
                Task { @MainActor in AppModel.shared.received(status, for: info.id) }
            }
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Møteopptak")
            self.engine = engine
            session = info
            status = RecordingStatus()
            now = .now
            recordingSince = info.startedAt
            engine.start()
            let timer = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { AppModel.shared.now = .now } }
            RunLoop.main.add(timer, forMode: .common)
            clock = timer
            panel.show(model: self)
        } catch { self.error = error.localizedDescription }
    }

    private func received(_ status: RecordingStatus, for id: String) {
        guard session?.id == id else { return }
        if let fatal = status.fatal {
            stop()
            error = fatal
        } else if status != self.status { self.status = status }
    }

    func stop() {
        guard let info = endRecording() else { return }
        Task { await finalize([info]) }
    }

    /// Stopper og skriver ferdig råfilene. Justeringen kjøres separat.
    private func endRecording() -> SessionInfo? {
        guard let engine, var info = session else { return nil }
        engine.stop()
        clock?.invalidate(); clock = nil
        panel.close()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        self.engine = nil; session = nil; recordingSince = nil
        info.state = .recorded
        do { try store.save(info) } catch { self.error = error.localizedDescription }
        return info
    }

    func stopForTermination() { _ = endRecording() }

    func systemDidWake() { engine?.systemDidWake() }

    func recoverInterrupted() {
        let pending = store.list().filter { $0.state != .ready }
        if !pending.isEmpty { Task { await finalize(pending) } }
    }

    func finalize(_ list: [SessionInfo]) async {
        let store = store
        for info in list {
            busy = "Klargjør opptaket …"
            do { _ = try await Task.detached(priority: .userInitiated) { try store.finalize(info) }.value }
            catch { self.error = "Kunne ikke klargjøre opptaket: \(error.localizedDescription) Råfilene er beholdt." }
        }
        busy = nil
        reload()
        for info in sessions where list.contains(where: { $0.id == info.id }) && info.state == .ready {
            if canTranscribe { transcribe(info, with: nil) }
        }
    }

    func reload() { sessions = store.list() }

    func trash(_ info: SessionInfo) {
        guard info.id != session?.id else { return }
        cancelTranscription(of: info.id)
        do { try store.trash(info) } catch { self.error = error.localizedDescription }
        reload()
    }
}

// MARK: - Modeller og transkribering
extension AppModel {
    func refreshModels() {
        installed = Set(SpeechModel.all.filter(modelStore.isInstalled))
        hasSupport = modelStore.hasSupport
    }

    func downloadSupport() {
        guard supportDownload == nil else { return }
        supportDownload = 0
        let store = modelStore
        Task {
            do { try await store.downloadSupport { p in Task { @MainActor in
                if AppModel.shared.supportDownload != nil { AppModel.shared.supportDownload = p }
            } } }
            catch { self.error = "Kunne ikke laste ned hjelpemodellene: \(error.localizedDescription)" }
            supportDownload = nil
            refreshModels()
        }
    }

    func download(_ model: SpeechModel) {
        guard downloadTasks[model] == nil else { return }
        downloads[model] = 0
        let store = modelStore
        downloadTasks[model] = Task {
            do {
                try await store.download(model) { p in Task { @MainActor in
                    if AppModel.shared.downloads[model] != nil { AppModel.shared.downloads[model] = p }
                } }
            } catch {
                if !Task.isCancelled { self.error = "Kunne ikke laste ned \(model.name): \(error.localizedDescription)" }
            }
            downloads[model] = nil; downloadTasks[model] = nil
            refreshModels()
        }
    }

    func cancelDownload(_ model: SpeechModel) { downloadTasks[model]?.cancel() }

    func remove(_ model: SpeechModel) {
        guard transcribing == nil else { return }
        do { try modelStore.remove(model) } catch { self.error = error.localizedDescription }
        refreshModels()
    }

    func isQueued(_ id: String) -> Bool { transcribing?.sessionID == id || queue.contains { $0.info.id == id } }

    func transcribe(_ info: SessionInfo, with model: SpeechModel?, speakers: Int? = nil) {
        queue.append((info, model, language, speakers))
        if worker == nil { runQueue() }
    }

    func cancelTranscription() { queue.removeAll(); worker?.cancel() }

    private func cancelTranscription(of id: String) {
        queue.removeAll { $0.info.id == id }
        if transcribing?.sessionID == id { worker?.cancel() }
    }

    /// Én jobb om gangen. Modellen frigjøres når jobben er ferdig.
    private func runQueue() {
        worker = Task {
            while !Task.isCancelled, !queue.isEmpty {
                let (info, model, language, speakers) = queue.removeFirst()
                transcribing = Job(sessionID: info.id, model: model, progress: 0, label: "Forbereder …")
                let processor = MeetingProcessor(recordings: store, models: modelStore)
                let preferred = preferred
                let work = Task.detached(priority: .userInitiated) {
                    _ = try await processor.run(info.id, model: model, preferred: preferred, language: language, speakers: speakers) { stage, p in
                        let label = switch stage {
                        case .preparing: "Forbereder …"
                        case .echo: "Fjerner ekko …"
                        case .speakers: "Finner talere …"
                        case .loading: "Laster talemodell …"
                        case .transcribing: "Transkriberer …"
                        }
                        Task { @MainActor in
                            AppModel.shared.transcribing?.label = label
                            AppModel.shared.transcribing?.progress = p
                        }
                    }
                }
                do { try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() } }
                catch { if !(error is CancellationError) { self.error = "Transkriberingen feilet: \(error.localizedDescription)" } }
                transcriptVersion += 1
                transcribing = nil
            }
            worker = nil
            if !queue.isEmpty { runQueue() }
        }
    }
}
