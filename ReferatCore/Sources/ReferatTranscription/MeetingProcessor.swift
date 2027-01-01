import Foundation
import ReferatCore

/// Hele løypa fra ferdig opptak til lagret transkripsjon.
public struct MeetingProcessor: Sendable {
    public enum Stage: Sendable { case preparing, noise, echo, speakers, loading, transcribing }

    let recordings: RecordingStore
    let models: ModelStore

    public init(recordings: RecordingStore, models: ModelStore) { self.recordings = recordings; self.models = models }

    /// `model: nil` bruker modellen i `preferred` for språket som snakkes.
    /// `speakers`: ønsket antall talere på sporet som deles inn, eller nil for automatisk.
    @discardableResult
    public func run(_ id: String, model: SpeechModel?, preferred: [SpokenLanguage: SpeechModel], language: SpokenLanguage?, speakers: Int?,
                    progress: @escaping @Sendable (Stage, Double) -> Void) async throws -> Transcript {
        guard models.hasSupport else { throw ReferatError("Hjelpemodellene mangler. Last dem ned under Modeller.") }
        progress(.preparing, 0)
        // I et møte i rommet er alle på mikrofonsporet. Da finnes verken «Meg» eller ekko.
        let inRoom = recordings.isInRoom(id)
        let removeNoise = recordings.info(id)?.removeNoise == true
        if removeNoise, let info = recordings.info(id) { try recordings.cleanAudio(info) { progress(.noise, $0) } }
        let shared = try Transcriber.load(recordings.speakerURL(id))
        let mic = inRoom ? [] : try Transcriber.load(recordings.alignedURL(id, .mic))

        let previous = recordings.analysis(for: id)
        var analysis = previous ?? MeetingAnalysis(turns: [], requestedSpeakers: speakers, echoDelay: nil)
        if previous == nil, !inRoom { analysis.echoDelay = EchoDetector.detect(mic: mic, reference: shared)?.delay }
        var voice = mic
        if let delay = analysis.echoDelay {
            voice = try await EchoCanceller(models: models).process(mic: mic, reference: shared, delay: delay) { progress(.echo, $0) }
        }
        if analysis.needsNewTurns(speakers: speakers) {
            progress(.speakers, 0)
            analysis.turns = try await SpeakerSeparator(models: models).turns(in: shared, speakers: speakers) { progress(.speakers, $0) }
            analysis.requestedSpeakers = speakers
            analysis.separatorVersion = SpeakerSeparator.version
        }

        progress(.loading, 0)
        func lifted(_ samples: [Float], _ t: Track) -> [Float] {
            removeNoise ? recordings.gains(id, t).map { SpeechEnhancer.lift(samples, $0) } ?? samples : samples
        }
        // Talerne deles inn fra originalen. Mikrofon med ekko løftes ikke, for da løftes også ekkoet.
        let tracks: [(track: Track, samples: [Float])] = inRoom ? [(.app, lifted(shared, .mic))]
            : [(.app, lifted(shared, .app)), (.mic, analysis.echoDelay == nil ? lifted(voice, .mic) : voice)]
        var loaded: Transcriber?
        var spoken = language ?? .norwegian
        if language == nil {
            // NB-modellene er trent på norsk. Den engelske modellen er flerspråklig og kjenner igjen språk best.
            guard let detector = [preferred[.english], model, preferred[.norwegian]].compactMap({ $0 }).first(where: models.isInstalled) else {
                throw ReferatError("Ingen talemodell er lastet ned")
            }
            loaded = try await Transcriber(model: detector, store: models)
            spoken = try await loaded!.detectLanguage(tracks)
        }
        guard let model = model ?? [preferred[spoken], preferred[.norwegian], preferred[.english]].compactMap({ $0 }).first(where: models.isInstalled) else {
            throw ReferatError("Ingen talemodell er lastet ned")
        }
        if loaded?.model != model {
            loaded = nil    // frigjør minnet før neste modell
            loaded = try await Transcriber(model: model, store: models)
        }
        progress(.transcribing, 0)
        var t = try await loaded!.transcribe(tracks, turns: analysis.turns, language: spoken) { progress(.transcribing, $0) }
        if analysis.echoDelay != nil { t.segments = EchoFilter.mark(t.segments) }
        try Task.checkCancellation()

        // Navn og andre transkripsjoner følger med når talerne er delt inn på nytt.
        let current = recordings.analysis(for: id)
        analysis.names = current?.names ?? [:]
        analysis.people = current?.people
        if let previous, previous.turns != analysis.turns {
            analysis.people = nil   // Bekreftelsen gjaldt den gamle inndelingen.
            let map = SpeakerAssigner.mapping(from: previous.turns, to: analysis.turns)
            var names: [String: String] = [:]
            for (old, name) in analysis.names.sorted(by: { $0.key < $1.key }) { if let new = map[old], names[new] == nil { names[new] = name } }
            analysis.names = names
            for var other in recordings.transcripts(for: id) where other.modelID != model.id {
                for i in other.segments.indices { other.segments[i].speaker = other.segments[i].speaker.flatMap { map[$0] } }
                try recordings.save(other, for: id)
            }
        }
        try recordings.save(analysis, for: id)
        try recordings.save(t, for: id)
        return t
    }
}

extension MeetingProcessor {
    /// Stemmeavtrykk for talerne i et ferdig møte. Beregnes ved behov og lagres ikke i opptaket.
    public func voices(_ id: String, transcript: Transcript?) async throws -> [String: Voice] {
        guard let a = recordings.analysis(for: id), !a.turns.isEmpty else { return [:] }
        let shared = try Transcriber.load(recordings.speakerURL(id))
        return try await SpeakerSeparator(models: models).voices(in: shared, turns: a.turns, segments: transcript?.segments ?? [])
    }
}

extension RecordingStore {
    func isInRoom(_ id: String) -> Bool { info(id)?.app.isMicrophone == true }
    /// Sporet som deles inn i talere.
    func speakerURL(_ id: String) -> URL { alignedURL(id, isInRoom(id) ? .mic : .app) }
    func alignedURL(_ id: String, _ t: Track) -> URL { directory(id).appending(path: AlignedRenderer.alignedName(t)) }

    private func write(_ value: some Encodable, _ id: String, _ file: String) throws {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(value).write(to: directory(id).appending(path: file), options: .atomic)
    }

    private func read<T: Decodable>(_ type: T.Type, _ id: String, _ file: String) -> T? {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: directory(id).appending(path: file))).flatMap { try? d.decode(type, from: $0) }
    }

    public func save(_ t: Transcript, for id: String) throws { try write(t, id, "transcript-\(t.modelID).json") }

    /// Ett resultat per modell, så de kan sammenlignes.
    public func transcripts(for id: String) -> [Transcript] {
        SpeechModel.all.compactMap { read(Transcript.self, id, "transcript-\($0.id).json") }
    }

    public func save(_ a: MeetingAnalysis, for id: String) throws { try write(a, id, "analysis.json") }
    public func analysis(for id: String) -> MeetingAnalysis? { read(MeetingAnalysis.self, id, "analysis.json") }
}
