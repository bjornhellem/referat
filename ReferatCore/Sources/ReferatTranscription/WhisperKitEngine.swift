import Foundation
import ReferatCore
import WhisperKit

/// WhisperKit med Core ML, i hovedsak på Neural Engine.
final class WhisperKitEngine: TranscriptionEngine {
    private let kit: WhisperKit

    init(folder: URL) async throws {
        // WhisperKit ville ellers hentet en manglende tokenizer fra nettet.
        for f in ["tokenizer.json", "tokenizer_config.json"] where !FileManager.default.fileExists(atPath: folder.appending(path: f).path) {
            throw ReferatError("Modellen er ufullstendig. Slett den og last den ned på nytt.")
        }
        kit = try await WhisperKit(WhisperKitConfig(modelFolder: folder.path, tokenizerFolder: folder, verbose: false, logLevel: .none,
                                                    prewarm: true, load: true, download: false))
    }

    func transcribe(_ samples: [Float], language: SpokenLanguage) async throws -> [EngineSegment] {
        let options = DecodingOptions(language: language.rawValue, detectLanguage: false, skipSpecialTokens: true, wordTimestamps: true, suppressBlank: true)
        return try await kit.transcribe(audioArray: samples, decodeOptions: options).flatMap(\.segments).map {
            EngineSegment(start: Double($0.start), end: Double($0.end), text: $0.text,
                          words: ($0.words ?? []).map { EngineWord(start: Double($0.start), end: Double($0.end), text: $0.word) })
        }
    }

    func englishProbability(_ samples: [Float]) async throws -> Double {
        let probs = try await kit.detectLangauge(audioArray: samples).langProbs
        // Verdiene er logaritmiske, og bare de mest sannsynlige språkene er med.
        return englishShare { probs[$0].map { Double(exp($0)) } ?? 0 }
    }
}
