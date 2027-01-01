import CoreAudio
import Darwin
import Foundation

public struct TargetApp: Hashable, Codable, Sendable {
    public var name: String
    public var bundleID: String
    public var path: String
    public init(name: String, bundleID: String, path: String) {
        self.name = name; self.bundleID = bundleID; self.path = path
    }

    /// Møte i rommet: ingen app, og alle som snakker er på mikrofonsporet.
    /// Lagres som en vanlig app, så eldre versjoner fortsatt kan lese opptaket.
    public static let microphone = TargetApp(name: "Bare mikrofon", bundleID: "no.hellem.referat.mikrofon", path: "")
    public var isMicrophone: Bool { bundleID == Self.microphone.bundleID }
    /// Sporene et opptak av denne kilden består av.
    public var tracks: [Track] { isMicrophone ? [.mic] : Track.allCases }
}

/// En prosess Core Audio kjenner til.
public struct AudioProcess: Identifiable, Hashable, Sendable {
    public var id: AudioObjectID
    public var pid: pid_t
    public var bundleID: String
    public var path: String
    /// Ytterste .app som eier prosessen, direkte eller via ansvarlig prosess.
    public var ownerPaths: [String]
    public var isPlaying: Bool

    public func belongs(to app: TargetApp) -> Bool { ownerPaths.contains(app.path) }

    public static func all() -> [AudioProcess] {
        ((try? HAL.ids(HAL.system, kAudioHardwarePropertyProcessObjectList)) ?? []).compactMap { id in
            guard let pid = try? HAL.get(id, kAudioProcessPropertyPID, pid_t(-1)), pid > 0 else { return nil }
            let path = executablePath(pid)
            var owners: [String] = []
            for p in [path, responsiblePID(pid).map(executablePath) ?? ""] {
                if let o = outermostApp(in: p), !owners.contains(o) { owners.append(o) }
            }
            return AudioProcess(id: id, pid: pid, bundleID: HAL.string(id, kAudioProcessPropertyBundleID) ?? "",
                                path: path, ownerPaths: owners,
                                isPlaying: ((try? HAL.get(id, kAudioProcessPropertyIsRunningOutput, UInt32(0))) ?? 0) != 0)
        }
    }

    /// "/Applications/X.app/Contents/Frameworks/Helper.app/…" → "/Applications/X.app"
    public static func outermostApp(in path: String) -> String? {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            parts.append(part)
            if part.hasSuffix(".app") { return "/" + parts.joined(separator: "/") }
        }
        return nil
    }

    static func executablePath(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }

    /// Systemtjenester som WebKits lydprosess ligger utenfor appen som bruker dem. macOS vet hvem
    /// som er ansvarlig, men funksjonen er ikke offentlig. Mangler den, brukes bare filstien.
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(s, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    static func responsiblePID(_ pid: pid_t) -> pid_t? {
        guard let r = responsible?(pid), r > 0, r != pid else { return nil }
        return r
    }
}
