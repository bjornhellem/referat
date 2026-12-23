import Foundation

/// En nedlastbar modell. Revisjonen er låst, så innholdet ikke kan endre seg uten at vi vet det.
public struct SpeechModel: Identifiable, Hashable, Sendable {
    public enum Engine: String, Sendable { case whisperCpp = "whisper.cpp", whisperKit = "WhisperKit", fluidAudio = "FluidAudio" }
    public struct Source: Hashable, Sendable {
        var repo: String
        var revision: String
        /// Filer som starter med prefikset hentes, og prefikset fjernes lokalt.
        var prefix: String
        var files: [String]?
        /// Undermappe filene legges i lokalt.
        var folder = ""
    }

    public let id: String
    public let name: String
    public let detail: String
    public let engine: Engine
    public let license: String
    public let approximateBytes: Int64
    let sources: [Source]

    private static let tokenizer = Source(repo: "openai/whisper-large-v3", revision: "06f233fe06e710322aca913c1bc4249a0d71fce1",
                                          prefix: "", files: ["tokenizer.json", "tokenizer_config.json"])

    public static let all: [SpeechModel] = [
        .init(id: "nb-whisper-large-q5", name: "NB-Whisper large", detail: "Best på norsk. Nasjonalbibliotekets største modell.",
              engine: .whisperCpp, license: "Apache-2.0", approximateBytes: 1_081_140_203,
              sources: [.init(repo: "NbAiLab/nb-whisper-large", revision: "8c6249fdeeb4dcd05e5735a4c39640607eb6e4ac",
                              prefix: "", files: ["ggml-model-q5_0.bin"])]),
        .init(id: "nb-whisper-turbo", name: "NB-Whisper turbo (beta)", detail: "Rask, men bare for norsk. Konvertert av tredjepart.",
              engine: .whisperKit, license: "Apache-2.0", approximateBytes: 674_000_000,
              sources: [.init(repo: "Selbyggen/nb-whisper-large-distil-turbo-coreml", revision: "71300c154198661951f098637377cc86bb8a3fd6",
                              prefix: "NbAiLab_nb-whisper-large-distil-turbo-beta_640MB_v2/", files: nil), tokenizer]),
        .init(id: "openai-large-v3", name: "OpenAI Whisper large-v3", detail: "Best på engelsk.",
              engine: .whisperKit, license: "MIT (konvertering), Apache-2.0 (modell)", approximateBytes: 951_000_000,
              sources: [.init(repo: "argmaxinc/whisperkit-coreml", revision: "0f63a7800b00dd0226abd051b906c246e1907482",
                              prefix: "openai_whisper-large-v3_947MB/", files: nil), tokenizer]),
    ]

    /// Små modeller som trengs uansett talemodell. Lastes ned sammen med den første.
    public static let support = [vad, diarizer, echo]

    /// Deler lyden på talere.
    static let diarizer = SpeechModel(
        id: "speaker-diarization", name: "Talerinndeling",
        detail: "Fra pyannote, WeSpeaker og BUT Speech@FIT, konvertert til Core ML av Fluid Inference.",
        engine: .fluidAudio, license: "CC-BY-4.0", approximateBytes: 21_800_000,
        sources: ["Segmentation", "FBank", "Embedding", "PldaRho"].map {
            .init(repo: diarizerRepo, revision: diarizerRevision, prefix: "\($0).mlmodelc/", files: nil, folder: "speaker-diarization/\($0).mlmodelc/")
        } + [.init(repo: diarizerRepo, revision: diarizerRevision, prefix: "", files: ["plda-parameters.json", "LICENSE", "NOTICE.md"],
                   folder: "speaker-diarization/")])
    private static let diarizerRepo = "FluidInference/speaker-diarization-coreml"
    private static let diarizerRevision = "7eab74f3463c736418d0eb10296261ae581146c9"

    /// Fjerner lyden fra høyttalerne i mikrofonsporet.
    static let echo = SpeechModel(
        id: "localvqe", name: "Ekkofjerning", detail: "LocalVQE, konvertert til Core ML av Fluid Inference.",
        engine: .fluidAudio, license: "Apache-2.0", approximateBytes: 19_600_000,
        sources: [.init(repo: "FluidInference/localvqe-coreml", revision: "4205430781c240397073d6f7bf676fb4c732fc12",
                        prefix: "localvqe-v1.3-4.8M-256ms.mlmodelc/", files: nil, folder: "localvqe-v1.3-4.8M-256ms.mlmodelc/")])

    /// Finner tale i lyden.
    static let vad = SpeechModel(id: "silero-vad", name: "Silero VAD", detail: "", engine: .whisperCpp, license: "MIT", approximateBytes: 885_098,
                                 sources: [.init(repo: "ggml-org/whisper-vad", revision: "9ffd54a1e1ee413ddf265af9913beaf518d1639b",
                                                 prefix: "", files: ["ggml-silero-v6.2.0.bin"])])
}
