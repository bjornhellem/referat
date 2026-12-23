import Foundation
import ReferatCore
import whisper

/// whisper.cpp med Metal.
final class WhisperCppEngine: TranscriptionEngine, @unchecked Sendable {
    private let context: OpaquePointer
    private let queue = DispatchQueue(label: "no.referat.whispercpp", qos: .userInitiated)
    private let threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))

    init(model: URL) throws {
        silenceWhisperLog()
        var p = whisper_context_default_params()
        p.use_gpu = true
        p.flash_attn = true
        guard let c = whisper_init_from_file_with_params(model.path, p) else { throw ReferatError("Kunne ikke åpne modellen") }
        context = c
    }

    deinit { whisper_free(context) }

    func transcribe(_ samples: [Float], language: SpokenLanguage) async throws -> [EngineSegment] {
        try await run { [context, threads] in
            // Strålesøk med bredde 5 anbefales i modellkortet til NB-Whisper.
            var p = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
            p.beam_search.beam_size = 5
            p.n_threads = threads
            p.no_context = true
            // Analyserer bare replikkens lengde pluss 2,5 s, ikke hele vinduet på 30 s. På testmøtet
            // gikk tiden fra 47 til 17 s, mens feilraten på FLEURS gikk fra 6,6 til 6,9 %.
            p.audio_ctx = Int32(min(1500, ((samples.count / 320 + 128) / 64 + 1) * 64))
            p.suppress_nst = true
            p.token_timestamps = true
            p.print_progress = false; p.print_realtime = false; p.print_timestamps = false; p.print_special = false
            let status = language.rawValue.withCString { lang in
                p.language = lang
                return samples.withUnsafeBufferPointer { whisper_full(context, p, $0.baseAddress, Int32($0.count)) }
            }
            guard status == 0 else { throw ReferatError("Transkriberingen feilet (\(status))") }
            return (0..<whisper_full_n_segments(context)).map { i in
                EngineSegment(start: Double(whisper_full_get_segment_t0(context, i)) / 100,
                              end: Double(whisper_full_get_segment_t1(context, i)) / 100,
                              text: String(cString: whisper_full_get_segment_text(context, i)),
                              words: Self.words(context, segment: i))
            }
        }
    }

    /// Setter tokens sammen til ord. Ett tegn kan være delt på flere tokens, så vi samler bytes.
    private static func words(_ context: OpaquePointer, segment: Int32) -> [EngineWord] {
        var out: [(bytes: [UInt8], start: Double, end: Double)] = []
        let eot = whisper_token_eot(context)
        for i in 0..<whisper_full_n_tokens(context, segment) {
            let t = whisper_full_get_token_data(context, segment, i)
            guard t.id < eot, let c = whisper_full_get_token_text(context, segment, i) else { continue }
            let bytes = Array(UnsafeBufferPointer(start: c, count: strlen(c))).map(UInt8.init(bitPattern:))
            let start = Double(t.t0) / 100, end = Double(t.t1) / 100
            if out.isEmpty || bytes.first == 0x20 { out.append((bytes, start, end)) }
            else { out[out.count - 1].bytes += bytes; out[out.count - 1].end = end }
        }
        return out.map { EngineWord(start: $0.start, end: $0.end, text: String(decoding: $0.bytes, as: UTF8.self)) }
    }

    func englishProbability(_ samples: [Float]) async throws -> Double {
        try await run { [context, threads] in
            guard samples.withUnsafeBufferPointer({ whisper_pcm_to_mel(context, $0.baseAddress, Int32($0.count), threads) }) == 0 else {
                throw ReferatError("Språkgjenkjenningen feilet")
            }
            var probs = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
            guard whisper_lang_auto_detect(context, 0, threads, &probs) >= 0 else { throw ReferatError("Språkgjenkjenningen feilet") }
            return englishShare { let i = whisper_lang_id($0); return i >= 0 ? Double(probs[Int(i)]) : 0 }
        }
    }

    private func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result(catching: work)) } }
    }
}

/// Finner tale med Silero VAD.
final class VoiceDetector {
    private let context: OpaquePointer

    init(model: URL) throws {
        silenceWhisperLog()
        var p = whisper_vad_default_context_params()
        p.use_gpu = false
        guard let c = whisper_vad_init_from_file_with_params(model.path, p) else { throw ReferatError("Kunne ikke åpne talefinneren") }
        context = c
    }

    deinit { whisper_vad_free(context) }

    /// Taleområder i sekunder.
    func speech(in samples: [Float]) throws -> [ClosedRange<Double>] {
        var p = whisper_vad_default_params()
        p.min_silence_duration_ms = 300
        p.speech_pad_ms = 150
        p.max_speech_duration_s = Float(Chunker.maxSeconds)
        guard let s = samples.withUnsafeBufferPointer({ whisper_vad_segments_from_samples(context, p, $0.baseAddress, Int32($0.count)) }) else {
            throw ReferatError("Talefinneren feilet")
        }
        defer { whisper_vad_free_segments(s) }
        return (0..<whisper_vad_segments_n_segments(s)).compactMap { i in
            // Tidene er i hundredels sekunder.
            let a = Double(whisper_vad_segments_get_segment_t0(s, i)) / 100, b = Double(whisper_vad_segments_get_segment_t1(s, i)) / 100
            return b > a ? a...b : nil
        }
    }
}

private func silenceWhisperLog() { whisper_log_set({ _, _, _ in }, nil) }
