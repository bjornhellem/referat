import CoreML
import FluidAudio
import Foundation
import ReferatCore

/// Finner ut hvem som snakker når på appsporet. Stemme-embeddings finnes bare i minnet mens dette kjører.
public struct SpeakerSeparator {
    /// Økes når innstillingene endres, så lagrede inndelinger lages på nytt ved neste transkribering.
    static let version = 2
    private let models: OfflineDiarizerModels

    public init(models store: ModelStore) async throws {
        guard store.isInstalled(.diarizer) else { throw ReferatError("Talerinndeling er ikke lastet ned") }
        ModelHub.offlineMode = true
        // Lastes direkte med Core ML. FluidAudios egen lasting er knyttet til nedlasteren deres.
        let folder = store.folder(.diarizer).appending(path: "speaker-diarization")
        func load(_ name: String, _ units: MLComputeUnits = .all) async throws -> MLModel {
            let c = MLModelConfiguration()
            c.computeUnits = units
            return try await MLModel.load(contentsOf: folder.appending(path: "\(name).mlmodelc"), configuration: c)
        }
        models = OfflineDiarizerModels(segmentationModel: try await load("Segmentation"), fbankModel: try await load("FBank", .cpuOnly),
                                       embeddingModel: try await load("Embedding"), pldaRhoModel: try await load("PldaRho"),
                                       pldaPsi: try Self.psi(folder.appending(path: "plda-parameters.json")), compilationDuration: 0)
    }

    /// Vektene ligger som base64-kodede Float32-verdier.
    static func psi(_ url: URL) throws -> [Double] {
        struct File: Decodable {
            struct Tensor: Decodable { var data_base64: String }
            var tensors: [String: Tensor]
        }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        guard let data = file.tensors["psi"].flatMap({ Data(base64Encoded: $0.data_base64, options: .ignoreUnknownCharacters) }), data.count >= 4 else {
            throw ReferatError("Talerinndelingen er ødelagt. Slett den og last den ned på nytt.")
        }
        return data.withUnsafeBytes { raw in (0..<(raw.count / 4)).map { Double(raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self)) } }
    }

    /// `speakers: nil` lar modellen anslå antallet.
    public func turns(in samples: [Float], speakers: Int?, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [SpeakerTurn] {
        guard samples.contains(where: { $0 != 0 }) else { return [] }
        var config = OfflineDiarizerConfig()
        config.clustering.numSpeakers = speakers
        config.postProcessing.exclusiveSegments = true
        // Målt på 30 utdrag av AMI-møter: riktig antall talere i 26, mot 18 med standardverdiene.
        // Høyere Fa deler enkeltpersoner i to, lavere slår folk sammen.
        config.clustering.warmStartFa = 0.2
        config.embedding.minSegmentDurationSeconds = 0.3
        config.embedding.minActiveRatio = 0.1
        let manager = OfflineDiarizerManager(config: config)
        manager.initialize(models: models)
        let result: DiarizationResult
        do { result = try await manager.process(audio: samples) { progress(Double($0) / Double(max(1, $1))) } }
        catch OfflineDiarizationError.noSpeechDetected { return [] }
        return Self.number(result.segments.map { .init(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) })
    }

    /// Endres når modellen bak stemmeavtrykkene byttes.
    static let voiceModel = "community-1"
    /// Kortere innslag gir upålitelige avtrykk.
    static let minSpan = 1.5
    /// Nok tale til et stabilt avtrykk, uten at lange møter tar lang tid.
    static let maxVoiceSeconds = 180.0

    /// Ett stemmeavtrykk per taler. `segments` er replikkene brukeren kan ha flyttet til en annen taler; de holdes utenfor.
    public func voices(in samples: [Float], turns: [SpeakerTurn], segments: [Transcript.Segment] = []) async throws -> [String: Voice] {
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        manager.initialize(models: models)
        let source = ArrayAudioSampleSource(samples: samples)
        let length = Double(samples.count) / Transcriber.rate
        var out: [String: Voice] = [:]
        for (speaker, spans) in Self.cleanSpans(turns, segments: segments) {
            var picked: [Range<Double>] = [], total = 0.0
            for s in spans.sorted(by: { $0.upperBound - $0.lowerBound > $1.upperBound - $1.lowerBound }) where total < Self.maxVoiceSeconds && s.upperBound <= length {
                picked.append(s); total += s.upperBound - s.lowerBound
            }
            guard !picked.isEmpty else { out[speaker] = .empty; continue }
            try Task.checkCancellation()
            let vectors = try await manager.embedSpans(audioSource: source, spans: picked)
            out[speaker] = Voice(spans: zip(vectors, picked).map { ($0, $1.upperBound - $1.lowerBound) }) ?? .empty
        }
        return out
    }

    /// Talerens turer, uten tid der en replikk er flyttet til en annen.
    static func cleanSpans(_ turns: [SpeakerTurn], segments: [Transcript.Segment]) -> [String: [Range<Double>]] {
        var out: [String: [Range<Double>]] = [:]
        for t in turns {
            var parts = [t.start..<max(t.start, t.end)]
            for s in segments where s.track == .app && s.speaker != nil && s.speaker != t.speaker && s.end > s.start {
                parts = parts.flatMap { p -> [Range<Double>] in
                    guard s.start < p.upperBound, s.end > p.lowerBound else { return [p] }
                    return [p.lowerBound..<max(p.lowerBound, s.start), min(p.upperBound, s.end)..<p.upperBound]
                }
            }
            out[t.speaker, default: []] += parts.filter { $0.upperBound - $0.lowerBound >= minSpan }
        }
        return out
    }

    /// Nummererer talerne i den rekkefølgen de først snakker.
    static func number(_ turns: [SpeakerTurn]) -> [SpeakerTurn] {
        var ids: [String: String] = [:]
        return turns.sorted { $0.start < $1.start }.map { t in
            let id = ids[t.speaker] ?? "S\(ids.count + 1)"
            ids[t.speaker] = id
            return SpeakerTurn(speaker: id, start: t.start, end: t.end)
        }
    }
}
