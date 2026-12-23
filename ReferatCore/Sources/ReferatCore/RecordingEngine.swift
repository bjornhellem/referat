import CoreAudio
import Foundation

public struct TrackStatus: Equatable, Sendable {
    public var level: Float = 0
    public var message: String?
    public var isWarning = false

    public init(level: Float = 0, message: String? = nil, isWarning: Bool = false) {
        self.level = level; self.message = message; self.isWarning = isWarning
    }
}

public struct RecordingStatus: Equatable, Sendable {
    public var app = TrackStatus()
    public var mic = TrackStatus()
    /// Satt når opptaket måtte stoppes, f.eks. ved full disk.
    public var fatal: String?

    public init(app: TrackStatus = .init(), mic: TrackStatus = .init(), fatal: String? = nil) {
        self.app = app; self.mic = mic; self.fatal = fatal
    }
}

/// Styrer ett opptak. All tilstand eies av `queue`. Sporene er uavhengige:
/// faller ett ut, fortsetter det andre mens det første kobles til på nytt.
public final class RecordingEngine: @unchecked Sendable {
    private struct Live { var capture: DeviceCapture; var writer: SegmentWriter; var tap: ProcessTap?; var listeners: [PropertyListener] }

    private let queue = DispatchQueue(label: "no.referat.recording", qos: .userInitiated)
    private let app: TargetApp
    private let directory: URL
    private let log: TimelineLog
    private let recordMic: Bool
    private let onStatus: @Sendable (RecordingStatus) -> Void

    private var live: [Track: Live] = [:]
    private var index: [Track: Int] = [:]
    private var retryAt: [Track: UInt64] = [:]
    private var failure: [Track: String] = [:]
    private var timer: DispatchSourceTimer?
    private var listeners: [PropertyListener] = []
    private var processes: [AudioProcess] = []
    private var lastScan: UInt64 = 0
    private var silenceRebuilt = false
    private var fatal: String?
    private var stopped = false

    /// `recordMic: false` brukes bare av testverktøyet.
    public init(app: TargetApp, directory: URL, recordMic: Bool = true, onStatus: @escaping @Sendable (RecordingStatus) -> Void) throws {
        self.app = app; self.directory = directory; self.recordMic = recordMic; self.onStatus = onStatus
        log = try TimelineLog(url: directory.appending(path: "timeline.jsonl"))
    }

    public func start() {
        queue.async { [self] in
            listeners = [
                PropertyListener(HAL.system, kAudioHardwarePropertyDefaultInputDevice, queue: queue) { [weak self] in
                    self?.restart(.mic, "Standard mikrofon ble byttet") },
                PropertyListener(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, queue: queue) { [weak self] in
                    self?.restart(.app, "Standard lydutgang ble byttet") },
                PropertyListener(HAL.system, kAudioHardwarePropertyProcessObjectList, queue: queue) { [weak self] in
                    self?.scanProcesses() },
            ]
            scanProcesses()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 0.2)
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    /// Etter dvale er lydenhetene ofte ugyldige.
    public func systemDidWake() {
        queue.async { [self] in Track.allCases.forEach { restart($0, "Maskinen våknet fra dvale") } }
    }

    /// Returnerer når alt er skrevet til disk.
    public func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            timer?.cancel(); timer = nil
            listeners = []
            Track.allCases.forEach(close)
            try? log.close()
        }
    }

    private func tick() {
        guard !stopped else { return }
        let now = HAL.nowNs()
        if now > lastScan + 2_000_000_000 { scanProcesses() }
        for track in Track.allCases where live[track] == nil && now >= retryAt[track] ?? 0 { open(track) }
        for track in Track.allCases {
            do { try live[track]?.writer.drain() }
            catch { fail(error); return }
        }
        // Appens lyd kan lovlig være stille; da overvåkes strømmen bare mens appen faktisk spiller.
        if let l = live[.mic], now > l.writer.lastPacketNs + 3_000_000_000 { restart(.mic, "Ingen data fra mikrofonen") }
        if let l = live[.app], isPlaying {
            if now > l.writer.lastPacketNs + 4_000_000_000 { restart(.app, "Ingen data fra appen") }
            else if appSilent(now), !silenceRebuilt { silenceRebuilt = true; restart(.app, "Bare stillhet fra appen") }
        }
        onStatus(RecordingStatus(app: appStatus(now), mic: micStatus(now), fatal: nil))
    }

    private var isPlaying: Bool { processes.contains(where: \.isPlaying) }
    private func appSilent(_ now: UInt64) -> Bool {
        guard isPlaying, let l = live[.app] else { return false }
        return now > l.writer.lastSoundNs + 15_000_000_000
    }

    private func appStatus(_ now: UInt64) -> TrackStatus {
        if let f = failure[.app] { return .init(message: f, isWarning: true) }
        guard let l = live[.app] else { return .init(message: "Venter på lyd fra \(app.name)") }
        if appSilent(now) || (silenceRebuilt && isPlaying && l.writer.peak == 0) {
            return .init(message: "Bare stillhet fra \(app.name). Er appen stille, er dette normalt. Hvis ikke: sjekk tillatelsen til lydopptak.",
                         isWarning: true)
        }
        return .init(level: l.writer.peak)
    }

    private func micStatus(_ now: UInt64) -> TrackStatus {
        if let f = failure[.mic] { return .init(message: f, isWarning: true) }
        guard let l = live[.mic] else { return .init(message: "Kobler til mikrofonen") }
        if now > l.writer.lastSoundNs + 5_000_000_000 {
            return .init(message: "Mikrofonen gir bare stillhet. Sjekk tillatelsen og valgt mikrofon.", isWarning: true)
        }
        return .init(level: l.writer.peak, message: HAL.name(l.capture.device))
    }

    private func scanProcesses() {
        guard !stopped else { return }
        lastScan = HAL.nowNs()
        processes = AudioProcess.all().filter { $0.belongs(to: app) }
        let ids = Set(processes.map(\.id))
        guard let tap = live[.app]?.tap, !ids.isEmpty, ids != tap.processes else { return }
        do {
            try tap.update(processes: ids)
            note("Følger \(ids.count) lydprosesser", .app)
        } catch { restart(.app, error.localizedDescription) }
    }

    private func open(_ track: Track) {
        if track == .mic && !recordMic { return }
        if track == .app && processes.isEmpty { return }
        do {
            var tap: ProcessTap?
            let device: AudioDeviceID
            if track == .app {
                tap = try ProcessTap(processes: Set(processes.map(\.id)))
                device = tap!.device
            } else {
                guard let d = HAL.defaultInput() else { throw ReferatError("Fant ingen mikrofon") }
                device = d
            }
            let capture = try DeviceCapture(device: device)
            let n = index[track, default: 0]
            let writer = try SegmentWriter(track: track, index: n, directory: directory, rate: capture.sampleRate, ring: capture.ring, log: log)
            index[track] = n + 1
            let changed = [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive].map { selector in
                PropertyListener(device, selector, queue: queue) { [weak self] in self?.deviceChanged(track) }
            }
            live[track] = Live(capture: capture, writer: writer, tap: tap, listeners: changed)
            do { try capture.start() } catch { close(track); throw error }
            failure[track] = nil
            note("Startet \(track == .mic ? HAL.name(device) : app.name), \(Int(capture.sampleRate)) Hz", track)
        } catch {
            failure[track] = error.localizedDescription
            retryAt[track] = HAL.nowNs() + 2_000_000_000
        }
    }

    private func deviceChanged(_ track: Track) {
        guard let l = live[track] else { return }
        let rate = try? HAL.get(l.capture.device, kAudioDevicePropertyNominalSampleRate, Float64(0))
        let alive = (try? HAL.get(l.capture.device, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) ?? 0
        if alive == 0 || rate != l.capture.sampleRate { restart(track, "Lydenheten endret seg") }
    }

    /// Lukker segmentet og åpner et nytt litt senere, så enheten rekker å bli klar.
    private func restart(_ track: Track, _ reason: String) {
        guard !stopped, live[track] != nil else { return }
        note(reason, track)
        close(track)
        retryAt[track] = HAL.nowNs() + 300_000_000
    }

    private func close(_ track: Track) {
        guard let l = live.removeValue(forKey: track) else { return }
        l.capture.stop()
        do { try l.writer.close() } catch { if !stopped { fail(error) } }
        l.tap?.destroy()
    }

    private func fail(_ error: Error) {
        guard fatal == nil else { return }
        fatal = "Kunne ikke skrive opptaket: \(error.localizedDescription)"
        onStatus(RecordingStatus(fatal: fatal))
    }

    private func note(_ text: String, _ track: Track) { try? log.append(.note(text, track: track, hostNs: HAL.nowNs())) }
}
