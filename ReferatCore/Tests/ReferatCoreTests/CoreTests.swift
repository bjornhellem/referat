import AVFoundation
import Foundation
import Testing
@testable import ReferatCore

private func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appending(path: "referat-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func click(_ samples: UnsafeBufferPointer<Int16>, near: Int, radius: Int) -> Int {
    let r = max(0, near - radius)..<min(samples.count, near + radius)
    return r.max { abs(Int(samples[$0])) < abs(Int(samples[$1])) }!
}

@Suite struct CAFTests {
    @Test func avbruttFilKanLesesAvAVAudioFile() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "a.caf")
        let w = try CAFWriter(url: url, sampleRate: 48000)
        let data = (0..<4800).map { Int16($0) }
        try data.withUnsafeBufferPointer { try w.append($0) }
        // Ikke lukket: tilsvarer et krasj.
        let f = try AVAudioFile(forReading: url)
        #expect(f.length == 4800)
        #expect(f.fileFormat.sampleRate == 48000)
        #expect(try CAFReader(url: url).frames == 4800)
        try w.close()
        #expect(try AVAudioFile(forReading: url).length == 4800)
        try CAFReader(url: url).withSamples { #expect(Array($0) == data) }
    }
}

@Suite struct RingBufferTests {
    @Test func mikserTilMonoOgBevarerPakker() {
        let r = RingBuffer(capacity: 8)
        r.push([1, 0, 0.5, 0.5], frames: 2, channels: 2, hostNs: 7)
        var b: [Float] = [], p = Packet(frames: 0, hostNs: 0)
        #expect(r.pop(into: &b, packet: &p))
        #expect(b == [0.5, 0.5] && p == Packet(frames: 2, hostNs: 7))
        #expect(!r.pop(into: &b, packet: &p))
    }

    @Test func fullKøDropperUtenÅOverskrive() {
        let r = RingBuffer(capacity: 4)
        r.push([1, 2, 3], frames: 3, channels: 1, hostNs: 1)
        r.push([9, 9], frames: 2, channels: 1, hostNs: 2)
        #expect(r.dropped == 1)
        var b: [Float] = [], p = Packet(frames: 0, hostNs: 0)
        #expect(r.pop(into: &b, packet: &p) && b == [1, 2, 3])
        r.push([4, 5, 6], frames: 3, channels: 1, hostNs: 3)
        #expect(r.pop(into: &b, packet: &p) && b == [4, 5, 6])
    }
}

@Suite struct TimelineTests {
    @Test func oppdagerHull() {
        var t = AnchorTracker(rate: 48000)
        #expect(t.observe(Packet(frames: 480, hostNs: 0)) == false)
        #expect(t.observe(Packet(frames: 480, hostNs: 10_000_000)) == nil)
        #expect(t.observe(Packet(frames: 480, hostNs: 500_000_000)) == true)
    }

    @Test func avkuttetSisteLinjeIgnoreres() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "t.jsonl")
        let log = try TimelineLog(url: url)
        try log.append(.segment(.app, file: "a", rate: 1))
        try log.close()
        let h = try FileHandle(forWritingTo: url); try h.seekToEnd()
        try h.write(contentsOf: Data("{\"kind\":\"anch".utf8)); try h.close()
        #expect(try TimelineLog.read(url) == [.segment(.app, file: "a", rate: 1)])
    }

    @Test func finnerYtersteApp() {
        #expect(AudioProcess.outermostApp(in: "/Applications/T.app/Contents/Helpers/H.app/Contents/MacOS/H") == "/Applications/T.app")
        #expect(AudioProcess.outermostApp(in: "/usr/bin/afplay") == nil)
    }
}

@Suite struct RenderTests {
    /// Skriver et segment der enheten egentlig går på `realRate`, med et klikk hvert 10. sekund i vertstid.
    private func segment(_ log: TimelineLog, _ dir: URL, _ track: Track, _ file: String, nominal: Double, real: Double,
                         start: Double, seconds: Double, gapAt: Double? = nil, gap: Double = 0) throws {
        try log.append(.segment(track, file: file, rate: nominal))
        let w = try CAFWriter(url: dir.appending(path: file), sampleRate: nominal)
        var tracker = AnchorTracker(rate: nominal)
        var t = start, jumped = false
        while t < start + seconds {
            if let g = gapAt, !jumped, t >= g { t += gap; jumped = true }
            let ns = UInt64((t + 1000) * 1e9)
            if let j = tracker.observe(Packet(frames: 480, hostNs: ns)) {
                try log.append(.anchor(file: file, frame: w.frames, hostNs: ns, jump: j))
            }
            var p = [Int16](repeating: 0, count: 480)
            for i in 0..<480 {
                let a = t + Double(i) / real, b = t + Double(i + 1) / real
                if (a / 10).rounded(.down) != (b / 10).rounded(.down) { p[i] = 20000 }
            }
            try p.withUnsafeBufferPointer { try w.append($0) }
            t += 480 / real
        }
        try w.close()
    }

    @Test func retterDriftHullOgUlikSamplingsrate() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = try TimelineLog(url: dir.appending(path: "timeline.jsonl"))
        // 200 ppm drift på appsporet; mikrofonen starter senere, har et hull og bytter så enhet.
        try segment(log, dir, .app, "app-000.caf", nominal: 48000, real: 48009.6, start: 0, seconds: 305)
        try segment(log, dir, .mic, "mic-000.caf", nominal: 44100, real: 44097, start: 2, seconds: 150, gapAt: 65, gap: 3)
        try segment(log, dir, .mic, "mic-001.caf", nominal: 24000, real: 24001, start: 160.5, seconds: 144)
        try log.close()
        let duration = try AlignedRenderer.render(directory: dir)
        #expect(abs(duration - 305) < 0.05)

        let app = try CAFReader(url: dir.appending(path: "app-aligned.caf"))
        let mic = try CAFReader(url: dir.appending(path: "mic-aligned.caf"))
        #expect(app.frames == mic.frames)
        for s in stride(from: 10, through: 300, by: 10) {
            let n = s * 48000
            let a = app.withSamples { click($0, near: n, radius: 2400) }
            #expect(abs(a - n) < 48, "app ved \(s) s: \(a - n) rammer feil")
            if s == 160 { continue }  // under enhetsbyttet
            let m = mic.withSamples { click($0, near: n, radius: 2400) }
            #expect(abs(m - n) < 48, "mic ved \(s) s: \(m - n) rammer feil")
        }
        mic.withSamples { s in
            #expect(s[(66 * 48000)..<(67 * 48000)].allSatisfy { $0 == 0 })
        }
    }

    @Test func bareMikrofonGirEttSpor() throws {
        let root = try tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let info = try store.create(app: .microphone)
        let dir = store.directory(info.id)
        let log = try TimelineLog(url: dir.appending(path: "timeline.jsonl"))
        try segment(log, dir, .mic, "mic-000.caf", nominal: 48000, real: 48000, start: 0, seconds: 3)
        try log.close()
        let done = try store.finalize(#require(store.info(info.id)))
        #expect(done.state == .ready && done.app.isMicrophone && abs((done.duration ?? 0) - 3) < 0.05)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.contains("mic-aligned.caf") && !files.contains("app-aligned.caf"))
        #expect(!TargetApp(name: "T", bundleID: "t", path: "/T.app").isMicrophone)
    }

    @Test func gjenoppretterKrasjetOpptak() throws {
        let root = try tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let info = try store.create(app: TargetApp(name: "T", bundleID: "t", path: "/T.app"))
        let dir = store.directory(info.id)
        let log = try TimelineLog(url: dir.appending(path: "timeline.jsonl"))
        try log.append(.segment(.mic, file: "mic-000.caf", rate: 48000))
        try log.append(.anchor(file: "mic-000.caf", frame: 0, hostNs: 5_000_000_000, jump: false))
        let w = try CAFWriter(url: dir.appending(path: "mic-000.caf"), sampleRate: 48000)
        let s = [Int16](repeating: 100, count: 96000)
        try s.withUnsafeBufferPointer { try w.append($0) }
        let done = try store.finalize(#require(store.list().first))
        #expect(done.recovered && done.state == .ready)
        #expect(abs((done.duration ?? 0) - 2) < 0.001)
        #expect(store.list() == [store.list()[0]] && store.list()[0].state == .ready)
    }
}
