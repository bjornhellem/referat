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
}

public struct RecordingStore: Sendable {
    public let root: URL

    public init(root: URL = .applicationSupportDirectory.appending(path: "Referat/Opptak")) { self.root = root }

    public func directory(_ id: String) -> URL { root.appending(path: id, directoryHint: .isDirectory) }

    public func create(app: TargetApp, now: Date = .now) throws -> SessionInfo {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HHmmss"
        let info = SessionInfo(id: f.string(from: now) + "_" + UUID().uuidString.prefix(4), startedAt: now, app: app, state: .recording)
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
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { try? d.decode(SessionInfo.self, from: Data(contentsOf: $0.appending(path: "session.json"))) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    /// Lager de justerte sporene. Råfilene beholdes, så dette kan gjentas.
    public func finalize(_ info: SessionInfo, progress: (Double) -> Void = { _ in }) throws -> SessionInfo {
        var i = info
        if i.state == .recording { i.recovered = true }
        i.state = .recorded
        try save(i)
        i.duration = try AlignedRenderer.render(directory: directory(i.id), progress: progress)
        i.state = .ready
        try save(i)
        return i
    }

    public func trash(_ info: SessionInfo) throws {
        try FileManager.default.trashItem(at: directory(info.id), resultingItemURL: nil)
    }
}
