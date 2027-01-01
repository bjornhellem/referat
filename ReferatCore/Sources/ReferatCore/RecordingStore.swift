import Foundation

public struct SessionInfo: Codable, Identifiable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case recording, recorded, ready }
    public var id: String
    public var startedAt: Date
    public var app: TargetApp
    public var state: State
    public var duration: Double?
    /// Opptaket ble avbrutt av et krasj og gjenopprettet.
    public var recovered = false
    /// Brukeren har unntatt møtet fra automatisk sletting av lyd.
    public var keepAudio: Bool?
    /// Brukeren har valgt å fjerne bakgrunnsstøy i dette møtet.
    public var removeNoise: Bool?
    /// Satt når lydfilene er slettet. Teksten finnes fortsatt.
    public var audioDeletedAt: Date?
    public var hasAudio: Bool { audioDeletedAt == nil }
}

public struct RecordingStore: Sendable {
    public let root: URL

    public init(root: URL = .applicationSupportDirectory.appending(path: "Referat/Opptak")) { self.root = root }

    public func directory(_ id: String) -> URL { root.appending(path: id, directoryHint: .isDirectory) }

    public func create(app: TargetApp, removeNoise: Bool = false, now: Date = .now) throws -> SessionInfo {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HHmmss"
        var info = SessionInfo(id: f.string(from: now) + "_" + UUID().uuidString.prefix(4), startedAt: now, app: app, state: .recording)
        if removeNoise { info.removeNoise = true }
        try FileManager.default.createDirectory(at: directory(info.id), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try save(info)
        return info
    }

    public func save(_ info: SessionInfo) throws {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(info).write(to: directory(info.id).appending(path: "session.json"), options: .atomic)
    }

    public func list() -> [SessionInfo] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { info($0.lastPathComponent) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func info(_ id: String) -> SessionInfo? {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try? d.decode(SessionInfo.self, from: Data(contentsOf: directory(id).appending(path: "session.json")))
    }

    /// Lager de justerte sporene. Råfilene beholdes, så dette kan gjentas.
    public func finalize(_ info: SessionInfo, progress: (Double) -> Void = { _ in }) throws -> SessionInfo {
        var i = info
        if i.state == .recording { i.recovered = true }
        i.state = .recorded
        try save(i)
        i.duration = try AlignedRenderer.render(directory: directory(i.id), tracks: i.app.tracks, progress: progress)
        i.state = .ready
        try save(i)
        return i
    }

    private func audioFiles(_ id: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory(id), includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
            .filter { $0.pathExtension == "caf" || $0.lastPathComponent.hasSuffix("-gain.json") }
    }

    /// Plassen lydfilene tar på disken.
    public func audioBytes(_ id: String) -> Int {
        ((try? audioFiles(id)) ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
    }

    /// Sletter lydfilene for godt. Møtet merkes først når alle er borte, så et avbrudd kan gjentas.
    @discardableResult
    public func deleteAudio(_ info: SessionInfo, now: Date = .now) throws -> SessionInfo {
        guard info.state == .ready else { throw ReferatError("Lyden kan ikke slettes før opptaket er klargjort") }
        for f in try audioFiles(info.id) { try FileManager.default.removeItem(at: f) }
        var i = info
        i.audioDeletedAt = now
        try save(i)
        return i
    }

    public func trash(_ info: SessionInfo) throws {
        try FileManager.default.trashItem(at: directory(info.id), resultingItemURL: nil)
    }
}
