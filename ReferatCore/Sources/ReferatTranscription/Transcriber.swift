import AVFoundation
import Foundation
import ReferatCore

/// Deler talen i biter motorene kan ta i ett vindu. Whisper mister lett resten av vinduet når
/// flere stemmer eller lange pauser havner i samme bit, så vi kutter der taleren skifter.
enum Chunker {
    static let maxSeconds = 28.0
    static let maxGap = 2.0
    /// Kortere innslag regnes som usikker talerinndeling og gir ikke eget kutt.
    static let minTurn = 0.7

    static func chunks(_ speech: [ClosedRange<Double>], turns: [SpeakerTurn] = []) -> [ClosedRange<Double>] {
        let solid = turns.filter { $0.end - $0.start >= minTurn }
        let cuts = zip(solid, solid.dropFirst()).filter { $0.speaker != $1.speaker }.map { ($0.end + $1.start) / 2 }
        var out: [ClosedRange<Double>] = []
        for s in speech {
            var start = s.lowerBound
            for c in cuts where c > start + 0.1 && c < s.upperBound - 0.1 { out.append(start...c); start = c }
            out.append(start...s.upperBound)
        }
        return out.reduce(into: []) { merged, s in
            if let last = merged.last, s.upperBound - last.lowerBound <= maxSeconds, s.lowerBound - last.upperBound <= maxGap,
               !cuts.contains(where: { $0 >= last.upperBound - 0.05 && $0 <= s.lowerBound + 0.05 }) {
                merged[merged.count - 1] = last.lowerBound...s.upperBound
            } else { merged.append(s) }
        }
    }
}

/// Finner tegn på at motoren har mistet eller diktet opp tekst.
enum Sanity {
    static let minMissing = 1.0

    /// Ingen snakker over 30 tegn i sekundet, og ekte tale gjentar ikke de samme fire ordene tre ganger.
    static func isLooping(_ s: [EngineSegment], seconds: Double) -> Bool {
        let text = s.map(\.text).joined(separator: " ")
        if Double(text.count) > 30 * max(seconds, 1) { return true }
        let w = WordErrorRate.normalize(text)
        guard w.count >= 12 else { return false }
        var seen: [ArraySlice<String>: Int] = [:]
        for i in 0...(w.count - 4) { seen[w[i..<(i + 4)], default: 0] += 1 }
        return seen.values.contains { $0 >= 3 }
    }

    /// Kutter teksten der den begynner å gjenta seg.
    static func withoutLoop(_ s: [EngineSegment], seconds: Double) -> [EngineSegment] {
        guard isLooping(s, seconds: seconds), let first = s.first, let last = s.last else { return s }
        let words = s.map(\.text).joined(separator: " ").split(separator: " ").map(String.init)
        let keys = words.map { WordErrorRate.normalize($0).joined() }
        var seen: Set<ArraySlice<String>> = [], end = words.count
        if keys.count >= 4 { for i in 0...(keys.count - 4) where !seen.insert(keys[i..<(i + 4)]).inserted { end = i; break } }
        // Uten tydelig gjentakelse er teksten bare for lang til å være ekte.
        guard end < words.count else { return [] }
        return [EngineSegment(start: first.start, end: last.end, text: words[..<end].joined(separator: " "))]
    }

    /// Tale uten tekst, i samme tidsramme som `speech`.
    static func missing(_ speech: [ClosedRange<Double>], covered: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        speech.flatMap { s -> [ClosedRange<Double>] in
            var out: [ClosedRange<Double>] = [], start = s.lowerBound
            for c in covered.sorted(by: { $0.lowerBound < $1.lowerBound }) where c.upperBound > start && c.lowerBound < s.upperBound {
                if c.lowerBound - start >= minMissing { out.append(start...c.lowerBound) }
                start = max(start, c.upperBound)
            }
            if s.upperBound - start >= minMissing { out.append(start...s.upperBound) }
            return out
        }
    }
}

public struct Transcriber {
    static let rate = 16_000.0
    let store: ModelStore
    let engine: any TranscriptionEngine
    public let model: SpeechModel

    public init(model: SpeechModel, store: ModelStore = ModelStore()) async throws {
        self.model = model; self.store = store
        engine = try await store.makeEngine(model)
    }

    init(model: SpeechModel, store: ModelStore, engine: any TranscriptionEngine) {
        self.model = model; self.store = store; self.engine = engine
    }

    private typealias Chunk = (track: Int, chunk: ClosedRange<Double>, range: Range<Int>, speech: [ClosedRange<Double>])

    private func speechChunks(_ tracks: [(track: Track, samples: [Float])], turns: [SpeakerTurn] = []) throws -> [Chunk] {
        let detector = try VoiceDetector(model: store.folder(.vad).appending(path: "ggml-silero-v6.2.0.bin"))
        var work: [Chunk] = []
        for (i, t) in tracks.enumerated() {
            let speech = try detector.speech(in: t.samples)
            for c in Chunker.chunks(speech, turns: t.track == .app ? turns : []) {
                let a = max(0, Int(c.lowerBound * Self.rate)), b = min(t.samples.count, Int(c.upperBound * Self.rate))
                if b > a { work.append((i, c, a..<b, speech.filter { $0.overlaps(c) }.map { $0.clamped(to: c) })) }
            }
        }
        return work
    }

    /// Norsk eller engelsk, samlet for hele møtet ut fra de fem lengste bitene.
    public func detectLanguage(_ tracks: [(track: Track, samples: [Float])]) async throws -> SpokenLanguage {
        try await detect(speechChunks(tracks), tracks)
    }

    private func detect(_ work: [Chunk], _ tracks: [(track: Track, samples: [Float])]) async throws -> SpokenLanguage {
        var sum = 0.0, weight = 0.0
        for w in work.sorted(by: { $0.range.count > $1.range.count }).prefix(5) {
            sum += try await engine.englishProbability(Array(tracks[w.track].samples[w.range])) * Double(w.range.count)
            weight += Double(w.range.count)
        }
        return weight > 0 && sum / weight > 0.5 ? .english : .norwegian
    }

    /// `language: nil` velger språk med samme modell.
    /// `turns` brukes til å dele appsporet på talere.
    public func transcribe(_ tracks: [(track: Track, samples: [Float])], turns: [SpeakerTurn] = [], language: SpokenLanguage?,
                           progress: (Double) -> Void = { _ in }) async throws -> Transcript {
        let work = try speechChunks(tracks, turns: turns)
        let started = Date.now
        let chosen: SpokenLanguage = if let language { language } else { try await detect(work, tracks) }
        let total = max(1, work.reduce(0) { $0 + $1.range.count })
        var done = 0
        var segments: [Transcript.Segment] = []
        for w in work {
            try Task.checkCancellation()
            let track = tracks[w.track].track
            for placed in try await recognize(tracks[w.track].samples, w, language: chosen) {
                for p in track == .app ? SpeakerAssigner.split(placed, turns: turns) : [(nil, placed)] {
                    let text = p.1.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                    segments.append(.init(id: 0, track: track, start: p.1.start, end: p.1.end, text: text, speaker: p.0))
                }
            }
            done += w.range.count
            progress(Double(done) / Double(total))
        }
        segments.sort { ($0.start, $0.track.rawValue) < ($1.start, $1.track.rawValue) }
        for i in segments.indices { segments[i].id = i }
        return Transcript(modelID: model.id, language: chosen, createdAt: .now,
                          processingSeconds: Date.now.timeIntervalSince(started), segments: segments)
    }

    /// Kjører motoren på én bit og prøver igjen der resultatet er åpenbart feil. Tidene er på felles tidslinje.
    private func recognize(_ samples: [Float], _ w: Chunk, language: SpokenLanguage) async throws -> [EngineSegment] {
        func run(_ r: ClosedRange<Double>) async throws -> [EngineSegment] {
            let a = max(0, Int(r.lowerBound * Self.rate)), b = min(samples.count, Int(r.upperBound * Self.rate))
            guard b > a else { return [] }
            func clamp(_ t: Double) -> Double { min(max(r.lowerBound + t, r.lowerBound), r.upperBound) }
            return try await engine.transcribe(Array(samples[a..<b]), language: language).map { s in
                EngineSegment(start: clamp(s.start), end: max(clamp(s.start), clamp(s.end)), text: s.text,
                              words: s.words.map { EngineWord(start: clamp($0.start), end: clamp($0.end), text: $0.text) })
            }
        }
        var out = try await run(w.chunk)
        if Sanity.isLooping(out, seconds: w.chunk.upperBound - w.chunk.lowerBound) {
            // Litt annen inndeling er nok til å komme ut av løkken. Gjentar den seg fortsatt, beholdes teksten fram til gjentakelsen.
            out = []
            let parts = w.speech.count > 1 ? w.speech : Self.halves(w.chunk)
            for p in parts {
                try Task.checkCancellation()
                out += Sanity.withoutLoop(try await run(p), seconds: p.upperBound - p.lowerBound)
            }
            return out
        }
        for gap in Sanity.missing(w.speech, covered: out.map { $0.start...$0.end }) where gap != w.chunk {
            try Task.checkCancellation()
            out += Sanity.withoutLoop(try await run(gap), seconds: gap.upperBound - gap.lowerBound)
        }
        return out.sorted { $0.start < $1.start }
    }

    private static func halves(_ r: ClosedRange<Double>) -> [ClosedRange<Double>] {
        let m = (r.lowerBound + r.upperBound) / 2
        return [r.lowerBound...m, m...r.upperBound]
    }

    /// Leser en lydfil som 16 kHz mono.
    public static func load(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        guard file.length > 0, let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return [] }
        var out: [Float] = []
        out.reserveCapacity(Int(Double(file.length) * rate / file.processingFormat.sampleRate) + 1)
        var failure: Error?
        while true {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)!
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, state in
                let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768)!
                do { if file.framePosition < file.length { try file.read(into: input) } } catch { failure = error }
                state.pointee = input.frameLength > 0 ? .haveData : .endOfStream
                return input.frameLength > 0 ? input : nil
            }
            if let e = failure ?? error { throw e }
            out.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            if status != .haveData { return out }
        }
    }
}
