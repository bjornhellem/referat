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

    // MARK: Innstillinger og sletting av lyd
    var settingsTab = SettingsTab.general
    /// Dager lyden beholdes etter transkribering. nil: slettes aldri automatisk.
    private(set) var audioRetention = UserDefaults.standard.object(forKey: "audioRetentionDays") as? Int
    /// Valget nye opptak får. Kan endres for hvert møte etterpå.
    var removeNoise = UserDefaults.standard.bool(forKey: "removeNoise") { didSet { UserDefaults.standard.set(removeNoise, forKey: "removeNoise") } }
    /// Møtet som renses nå, utenom transkribering.
    private(set) var cleaning: (id: String, progress: Double)?
    private var cleaner: Task<Void, Never>?
    /// Møtet som er åpent i vinduet. Lyden slettes ikke mens brukeren ser på det.
    var openSession: String?

    // MARK: Stemmeprofiler
    let voiceStore = VoiceProfileStore()
    private(set) var profiles: [VoiceProfile] = []
    /// Satt når profilfilen finnes, men ikke kan leses.
    private(set) var profileError: String?
    /// Likheten som kreves før et navn foreslås.
    var voiceThreshold = UserDefaults.standard.object(forKey: "voiceThreshold") as? Double ?? VoiceMatcher.defaultThreshold {
        didSet { UserDefaults.standard.set(voiceThreshold, forKey: "voiceThreshold") }
    }

    func loadProfiles() {
        do { profiles = try voiceStore.all().sorted { $0.name.localizedCompare($1.name) == .orderedAscending }; profileError = nil }
        catch { profiles = []; profileError = error.localizedDescription }
    }

    func voices(in id: String, transcript: Transcript?) async throws -> [String: Voice] {
        let p = MeetingProcessor(recordings: store, models: modelStore)
        return try await Task.detached(priority: .userInitiated) { try await p.voices(id, transcript: transcript) }.value
    }

    /// Lagrer avtrykket og kobler taleren til profilen. Kalles bare når brukeren har bekreftet hvem det er.
    /// `profile: nil` oppretter en ny person og krever samtykke.
    func confirm(speaker: String, in id: String, voice: Voice, profile: VoiceProfile?, name: String = "", consent: VoiceConsent? = nil) throws {
        guard var a = store.analysis(for: id) else { throw ReferatError("Fant ikke talerne i opptaket") }
        let person: VoiceProfile
        if let profile { try voiceStore.confirm(profile.id, voice: voice, sessionID: id); person = profile }
        else {
            guard let consent else { throw ReferatError("Stemmen kan ikke lagres uten samtykke") }
            person = try voiceStore.create(name: name, consent: consent, voice: voice, sessionID: id)
        }
        defer { loadProfiles() }
        a.names[speaker] = person.name
        a.people = (a.people ?? [:]).merging([speaker: person.id]) { $1 }
        do { try store.save(a, for: id) } catch {
            if profile == nil { try? voiceStore.delete(person.id) } else { try? voiceStore.removePrint(person.id, sessionID: id) }
            throw error
        }
    }

    /// Brukeren tok feil: fjerner møtets avtrykk fra profilen og navnet fra taleren.
    func unlink(speaker: String, in id: String) throws {
        guard var a = store.analysis(for: id), let person = a.people?[speaker] else { return }
        try voiceStore.removePrint(person, sessionID: id)
        defer { loadProfiles() }
        a.people?[speaker] = nil
        a.names[speaker] = nil
        try store.save(a, for: id)
    }

    func renameProfile(_ id: UUID, to name: String) {
        do { try voiceStore.rename(id, to: name) } catch { profileError = error.localizedDescription; return }
        loadProfiles()
    }

    /// nil sletter alle. Navn i transkripsjoner blir stående, men koblingen til profilen fjernes.
    func deleteProfile(_ id: UUID?) {
        do {
            if let id { try voiceStore.delete(id) } else { try voiceStore.deleteAll() }
            for s in store.list() {
                guard var a = store.analysis(for: s.id), let people = a.people else { continue }
                let left = id == nil ? [:] : people.filter { $0.value != id }
                guard left.count != people.count else { continue }
                a.people = left.isEmpty ? nil : left
                try store.save(a, for: s.id)
            }
            loadProfiles()
        } catch { loadProfiles(); profileError = "Slettingen ble ikke fullført: \(error.localizedDescription)" }
        transcriptVersion += 1
    }

    /// Sann når en omstart ville avbrutt et opptak eller arbeid med et møte.
    var isWorking: Bool { recordingSince != nil || starting || busy != nil || worker != nil || cleaner != nil }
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
        if selected.map({ !$0.isMicrophone && !apps.contains($0) }) ?? true {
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
            let info = try store.create(app: app, removeNoise: removeNoise)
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
        // Ellers kan neste nettmøte bli tatt opp uten lyden til de andre.
        if info.app.isMicrophone { selected = nil }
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

    private var inUse: Set<String> { Set([session?.id, openSession, transcribing?.sessionID, cleaning?.id].compactMap { $0 } + queue.map(\.info.id)) }

    /// Møtene som mister lyden med en gang hvis fristen settes til `days`.
    func audioExpiring(after days: Int) -> [SessionInfo] { store.expiredAudio(days: days, except: inUse) }

    func setAudioRetention(_ days: Int?) {
        audioRetention = days
        UserDefaults.standard.set(days, forKey: "audioRetentionDays")
        deleteExpiredAudio()
    }

    func deleteExpiredAudio() {
        guard let days = audioRetention else { return }
        for s in store.expiredAudio(days: days, except: inUse) { deleteAudio(s) }
    }

    func audioDeadline(_ info: SessionInfo) -> Date? {
        audioRetention.flatMap { AudioRetention.deadline(info, transcripts: store.transcripts(for: info.id), days: $0) }
    }

    func deleteAudio(_ info: SessionInfo) {
        guard info.id != session?.id, !isQueued(info.id), cleaning?.id != info.id else { return }
        do { try store.deleteAudio(info) } catch { self.error = "Kunne ikke slette lyden: \(error.localizedDescription)" }
        reload()
    }

    func setKeepAudio(_ keep: Bool, for id: String) {
        guard var info = store.list().first(where: { $0.id == id }), info.state == .ready else { return }
        info.keepAudio = keep ? true : nil
        do { try store.save(info) } catch { self.error = error.localizedDescription }
        reload()
    }

    func setRemoveNoise(_ on: Bool, for id: String) {
        guard var info = store.list().first(where: { $0.id == id }), info.state == .ready else { return }
        info.removeNoise = on ? true : nil
        do { try store.save(info) } catch { self.error = error.localizedDescription }
        reload()
        if on { cleanAudio(info) }
    }

    /// Lager den rensede lyden når den mangler. Ett møte om gangen; er møtet i kø, gjør transkriberingen det.
    func cleanAudio(_ info: SessionInfo) {
        guard info.removeNoise == true, info.hasAudio, cleaner == nil, !isQueued(info.id), !store.hasCleanAudio(info) else { return }
        cleaning = (info.id, 0)
        let store = store
        cleaner = Task {
            let work = Task.detached(priority: .userInitiated) {
                try store.cleanAudio(info) { p in Task { @MainActor in
                    if AppModel.shared.cleaning?.id == info.id { AppModel.shared.cleaning?.progress = p }
                } }
            }
            do { try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() } }
            catch {
                // Uten renset lyd skal valget ikke se ut som om det virker.
                if store.info(info.id) != nil { setRemoveNoise(false, for: info.id) }
                if !(error is CancellationError) { self.error = "Kunne ikke fjerne støy: \(error.localizedDescription)" }
            }
            cleaning = nil; cleaner = nil
            transcriptVersion += 1
        }
    }

    func cancelCleaning() { cleaner?.cancel() }

    func trash(_ info: SessionInfo) {
        guard info.id != session?.id else { return }
        if cleaning?.id == info.id { cancelCleaning() }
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
        guard info.hasAudio, cleaning?.id != info.id else { return }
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
                        case .noise: "Fjerner støy …"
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
