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
