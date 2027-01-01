import Accelerate
import AVFoundation
import Foundation
import ReferatCore

/// Lager en renset kopi av et spor til avspilling: demper bakgrunnsstøy og løfter fram svake stemmer.
/// Bruker macOS' egen stemmeisolering, lokalt. Originalen endres aldri. Teksten lages fra originalen med
/// løftede stemmer, for talemodellene gjør flere feil på renset lyd.
public enum SpeechEnhancer {
    static let rate = 48_000.0
    static let frame = 4_800            // 100 ms
    static let target: Float = 0.08     // rundt −22 dBFS
    static let maxGain: Float = 10      // 20 dB
    static let minGain: Float = 0.5
    /// Svakere enn dette etter støydempingen regnes ikke som tale.
    static let floor: Float = 0.001

    /// Returnerer forsterkningen per 100 ms.
    @discardableResult
    public static func process(_ input: URL, to output: URL, progress: (Double) -> Void = { _ in }) throws -> [Float] {
        let folder = output.deletingLastPathComponent(), name = output.lastPathComponent
        let isolated = folder.appending(path: ".\(name).1.tmp.caf"), leveled = folder.appending(path: ".\(name).2.tmp.caf")
        defer { for f in [isolated, leveled] { try? FileManager.default.removeItem(at: f) } }
        for f in [isolated, leveled] { try? FileManager.default.removeItem(at: f) }

        let loudness = try isolate(input, to: isolated) { progress($0 * 0.9) }
        let curve = gains(loudness)
        let reader = try CAFReader(url: isolated), writer = try CAFWriter(url: leveled, sampleRate: rate)
        for start in stride(from: 0, to: reader.frames, by: 1 << 16) {
            try Task.checkCancellation()
            let end = min(reader.frames, start + (1 << 16))
            let block = reader.withSamples { s in (start..<end).map { Int16(limit(Float(s[$0]) / 32768 * gain(curve, at: $0)) * 32767) } }
            try block.withUnsafeBufferPointer { try writer.append($0) }
        }
        try writer.close()
        _ = try FileManager.default.replaceItemAt(output, withItemAt: leveled)
        progress(1)
        return curve
    }

    /// Returnerer lydstyrken per 100 ms etter isoleringen.
    private static func isolate(_ input: URL, to output: URL, progress: (Double) -> Void) throws -> [Float] {
        let file = try AVAudioFile(forReading: input)
        let total = Int((Double(file.length) * rate / file.processingFormat.sampleRate).rounded())
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let writer = try CAFWriter(url: output, sampleRate: rate)
        guard total > 0 else { try writer.close(); return [] }

        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let unit = AVAudioUnitEffect(audioComponentDescription: .init(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        engine.attach(player); engine.attach(unit)
        engine.connect(player, to: unit, format: format)
        engine.connect(unit, to: engine.mainMixerNode, format: format)
        // Standardmodellen. «HighQualityVoice» fjernet mer av talen i målingene.
        for (id, value) in [(AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), Float(100)),
                            (AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), Float(kAUSoundIsolationSoundType_Voice))] {
            guard AudioUnitSetParameter(unit.audioUnit, id, kAudioUnitScope_Global, 0, value, 0) == noErr else {
                throw ReferatError("Støyfjerningen er ikke tilgjengelig på denne Mac-en")
            }
        }
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(file, at: nil)
        player.play()

        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        var skip = Int((unit.latency * rate).rounded()), written = 0, loudness: [Float] = [], pending: [Float] = []
        while written < total {
            try Task.checkCancellation()
            guard try engine.renderOffline(4096, to: buffer) == .success, buffer.frameLength > 0 else { throw ReferatError("Støyfjerningen stoppet underveis") }
            var out = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            let drop = min(skip, out.count)
            out.removeFirst(drop); skip -= drop
            out.removeLast(max(0, out.count - (total - written)))
            guard !out.isEmpty else { continue }
            let block = out.map { Int16(max(-1, min(1, $0)) * 32767) }
            try block.withUnsafeBufferPointer { try writer.append($0) }
            written += out.count
            pending += out
            while pending.count >= frame || (written == total && !pending.isEmpty) {
                let n = min(frame, pending.count)
                loudness.append(vDSP.rootMeanSquare(pending[0..<n])); pending.removeFirst(n)
            }
            progress(Double(written) / Double(total))
        }
        try writer.close()
        return loudness
    }

    /// Jevner ut talenivået. Pauser beholder forsterkningen fra talen før, så den ikke pumper.
    static func gains(_ loudness: [Float]) -> [Float] {
        let count = loudness.count
        var found = [Float?](repeating: nil, count: count)
        for i in 0..<count where loudness[i] > floor {
            let near = loudness[max(0, i - 5)...min(count - 1, i + 5)].filter { $0 > floor }
            let level = (near.reduce(0) { $0 + $1 * $1 } / Float(near.count)).squareRoot()
            found[i] = min(maxGain, max(minGain, target / level))
        }
        guard var held = found.compactMap({ $0 }).first else { return [Float](repeating: 1, count: count) }
        let filled = found.map { g -> Float in held = g ?? held; return held }
        return filled.indices.map { i in
            let r = max(0, i - 2)...min(count - 1, i + 2)
            return filled[r].reduce(0, +) / Float(r.count)
        }
    }

    /// Løfter svake stemmer i 16 kHz-lyd uten å fjerne noe.
    static func lift(_ samples: [Float], _ curve: [Float]) -> [Float] {
        let scale = Int(rate / Transcriber.rate)
        return samples.indices.map { limit(samples[$0] * gain(curve, at: $0 * scale)) }
    }

    /// Glidende overgang mellom rammene, så nivået aldri hopper.
    static func gain(_ curve: [Float], at sample: Int) -> Float {
        guard !curve.isEmpty else { return 1 }
        let p = max(0, (Float(sample % frame) + 0.5) / Float(frame) - 0.5 + Float(sample / frame))
        let a = min(curve.count - 1, Int(p)), b = min(curve.count - 1, a + 1)
        return curve[a] + (curve[b] - curve[a]) * (p - Float(a))
    }

    /// Myk begrensning over 0,7, så forsterkningen aldri klipper.
    static func limit(_ v: Float) -> Float {
        let m = abs(v)
        guard m > 0.7 else { return v }
        return (v < 0 ? -1 : 1) * (0.7 + 0.3 * tanh((m - 0.7) / 0.3))
    }
}

extension RecordingStore {
    public func cleanURL(_ id: String, _ t: Track) -> URL { directory(id).appending(path: "\(t.rawValue)-clean.caf") }
    private func gainURL(_ id: String, _ t: Track) -> URL { directory(id).appending(path: "\(t.rawValue)-gain.json") }

    public func hasCleanAudio(_ info: SessionInfo) -> Bool {
        info.app.tracks.allSatisfy { FileManager.default.fileExists(atPath: cleanURL(info.id, $0).path) && gains(info.id, $0) != nil }
    }

    func gains(_ id: String, _ t: Track) -> [Float]? {
        (try? Data(contentsOf: gainURL(id, t))).flatMap { try? JSONDecoder().decode([Float].self, from: $0) }
    }

    /// Lager de rensede sporene som mangler.
    public func cleanAudio(_ info: SessionInfo, progress: (Double) -> Void = { _ in }) throws {
        guard info.hasAudio, !hasCleanAudio(info) else { return }
        let tracks = info.app.tracks
        for (i, t) in tracks.enumerated() {
            let curve = try SpeechEnhancer.process(alignedURL(info.id, t), to: cleanURL(info.id, t)) { progress((Double(i) + $0) / Double(tracks.count)) }
            try JSONEncoder().encode(curve).write(to: gainURL(info.id, t), options: .atomic)
        }
    }
}
