import Foundation
import ReferatCore

public enum SpokenLanguage: String, Codable, CaseIterable, Sendable { case norwegian = "no", english = "en" }

/// Tekst med tider i sekunder fra starten av lyden motoren fikk.
public struct EngineSegment: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    /// Tom når motoren ikke kunne tidfeste ordene.
    public var words: [EngineWord] = []
}

public struct EngineWord: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
}

/// En talegjenkjenner. Får høyst 30 sekunder 16 kHz mono om gangen og kalles aldri parallelt.
public protocol TranscriptionEngine: AnyObject {
    func transcribe(_ samples: [Float], language: SpokenLanguage) async throws -> [EngineSegment]
    /// Sannsynligheten for engelsk når valget står mellom norsk og engelsk.
    func englishProbability(_ samples: [Float]) async throws -> Double
}

extension ModelStore {
    public func makeEngine(_ model: SpeechModel) async throws -> any TranscriptionEngine {
        guard isInstalled(model) else { throw ReferatError("\(model.name) er ikke lastet ned") }
        switch model.engine {
        case .whisperCpp: return try WhisperCppEngine(model: folder(model).appending(path: "ggml-model-q5_0.bin"))
        case .whisperKit: return try await WhisperKitEngine(folder: folder(model))
        case .fluidAudio: throw ReferatError("\(model.name) er ikke en talemodell")
        }
    }
}

/// Norsk forveksles lett med dansk, svensk og nynorsk, så de regnes som norsk.
func englishShare(_ probability: (String) -> Double) -> Double {
    let norwegian = ["no", "nn", "da", "sv"].map(probability).reduce(0, +), english = probability("en")
    return norwegian + english > 0 ? english / (norwegian + english) : 0
}
