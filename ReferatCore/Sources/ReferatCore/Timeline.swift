import Foundation

public enum Track: String, Codable, CaseIterable, Sendable { case app, mic }

/// Én linje i timeline.jsonl. Loggen skrives fortløpende og binder rammer i hver
/// lydfil til den felles vertsklokken (nanosekunder).
public struct TimelineEvent: Codable, Equatable {
    public enum Kind: String, Codable { case segment, anchor, note }
    public var kind: Kind
    public var track: Track?
    public var file: String?
    public var rate: Double?
    public var frame: Int64?
    public var hostNs: UInt64?
    /// Ankeret kommer rett etter et hull i lyden.
    public var jump: Bool?
    public var text: String?

    public static func segment(_ track: Track, file: String, rate: Double) -> Self {
        .init(kind: .segment, track: track, file: file, rate: rate)
    }
    public static func anchor(file: String, frame: Int64, hostNs: UInt64, jump: Bool) -> Self {
        .init(kind: .anchor, file: file, frame: frame, hostNs: hostNs, jump: jump ? true : nil)
    }
    public static func note(_ text: String, track: Track?, hostNs: UInt64) -> Self {
        .init(kind: .note, track: track, hostNs: hostNs, text: text)
    }
}

public final class TimelineLog {
    private let handle: FileHandle
    private let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e
    }()

    public init(url: URL) throws {
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
    }

    public func append(_ event: TimelineEvent) throws {
        var line = try encoder.encode(event)
        line.append(0x0A)
        try handle.write(contentsOf: line)
    }

    public func close() throws { try handle.synchronize(); try handle.close() }

    /// Ødelagte linjer (typisk siste linje etter et krasj) hoppes over.
    public static func read(_ url: URL) throws -> [TimelineEvent] {
        let decoder = JSONDecoder()
        return try Data(contentsOf: url).split(separator: 0x0A).compactMap { try? decoder.decode(TimelineEvent.self, from: $0) }
    }
}

/// Velger når et anker skal logges, og oppdager hull.
public struct AnchorTracker {
    static let jumpToleranceNs: Double = 30_000_000
    static let intervalNs: UInt64 = 1_000_000_000
    let rate: Double
    private var expected: Double?
    private var lastAnchor: UInt64 = 0

    public init(rate: Double) { self.rate = rate }

    /// Returnerer nil når pakken ikke trenger et anker, ellers om det er et hull.
    public mutating func observe(_ p: Packet) -> Bool? {
        defer { expected = Double(p.hostNs) + Double(p.frames) / rate * 1e9 }
        guard let expected else { lastAnchor = p.hostNs; return false }
        if abs(Double(p.hostNs) - expected) > Self.jumpToleranceNs { lastAnchor = p.hostNs; return true }
        if p.hostNs >= lastAnchor + Self.intervalNs { lastAnchor = p.hostNs; return false }
        return nil
    }
}

/// Sammenhengende lyd i én fil, med avbildning mellom filrammer og vertstid i sekunder.
/// Ankrene midles i grupper, så målestøy dempes mens langsom klokkedrift følges.
struct Run {
    struct Knot: Equatable { var frame: Double; var time: Double }
    let file: String
    let startFrame: Int
    let endFrame: Int
    let knots: [Knot]
    let nominalRate: Double

    static let groupSize = 30

    init(file: String, startFrame: Int, endFrame: Int, anchors: [Knot], nominalRate: Double) {
        self.file = file; self.startFrame = startFrame; self.endFrame = endFrame; self.nominalRate = nominalRate
        var k: [Knot] = []
        var i = 0
        while i < anchors.count {
            // En kort rest slås sammen med siste hele gruppe.
            let end = anchors.count - i < 2 * Self.groupSize ? anchors.count : i + Self.groupSize
            let g = anchors[i..<end], n = Double(g.count)
            k.append(Knot(frame: g.reduce(0) { $0 + $1.frame } / n, time: g.reduce(0) { $0 + $1.time } / n))
            i = end
        }
        knots = k
    }

    /// Lineær bit som gjelder ved en gitt posisjon.
    private func piece(_ below: (Knot) -> Bool) -> (Knot, Double) {
        guard knots.count > 1 else { return (knots[0], nominalRate) }
        var i = 0
        while i < knots.count - 2, below(knots[i + 1]) { i += 1 }
        let a = knots[i], b = knots[i + 1]
        let rate = (b.frame - a.frame) / (b.time - a.time)
        return (a, rate.isFinite && rate > nominalRate * 0.4 && rate < nominalRate * 2.5 ? rate : nominalRate)
    }

    func time(ofFrame f: Double) -> Double { let (k, r) = piece { $0.frame <= f }; return k.time + (f - k.frame) / r }
    func frame(atTime t: Double) -> Double { let (k, r) = piece { $0.time <= t }; return k.frame + (t - k.time) * r }
    var startTime: Double { time(ofFrame: Double(startFrame)) }
    var endTime: Double { time(ofFrame: Double(endFrame)) }

    /// Bygger alle sammenhengende biter for et spor. `length` gir antall rammer i en fil.
    static func build(events: [TimelineEvent], track: Track, originNs: UInt64, length: (String) -> Int) -> [Run] {
        var runs: [Run] = []
        for s in events where s.kind == .segment && s.track == track {
            guard let file = s.file, let rate = s.rate, rate > 0 else { continue }
            let total = length(file)
            let anchors = events.filter { $0.kind == .anchor && $0.file == file && $0.frame != nil && $0.hostNs != nil }
            var group: [Knot] = [], start = 0
            func flush(_ end: Int) {
                if !group.isEmpty, end > start {
                    runs.append(Run(file: file, startFrame: start, endFrame: end, anchors: group, nominalRate: rate))
                }
                group = []; start = end
            }
            for a in anchors where a.frame! < Int64(total) {
                if a.jump == true { flush(Int(a.frame!)) }
                let t = (Double(a.hostNs!) - Double(originNs)) / 1e9
                group.append(Knot(frame: Double(a.frame!), time: t))
            }
            flush(total)
        }
        return runs.sorted { $0.startTime < $1.startTime }
    }
}
