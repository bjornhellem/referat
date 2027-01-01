// Utviklerverktøy for modeller og måling.
//   referat-transcribe download <modell>
//   referat-transcribe file <modell> <no|en|auto> <lydfil>
//   referat-transcribe meeting <modell> <no|en|auto> <app> <mikrofon>
//   referat-transcribe process <modell> <opptaksmappe> <id>
//   referat-transcribe language <modell> <mappe med wav>
//   referat-transcribe speakers <lydfil[#antall]> …
//   referat-transcribe enhance <inn> <ut.caf> …
//   referat-transcribe wer <modell> <no|en> <mappe med X.wav og X.txt>
import Foundation
import ReferatCore
import ReferatTranscription

func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Int(info.ledger_phys_footprint_peak) / 1_000_000
}

let a = CommandLine.arguments
if a.count == 2, a[1] == "support" { try await ModelStore().downloadSupport(); print("Hjelpemodeller er klare"); exit(0) }
if a.count >= 3, a[1] == "speakers" {
    // Talerinndeling av lydfiler, én linje per tur: fil, taler, start, slutt. «fil#3» tvinger tre talere.
    let separator = try await SpeakerSeparator(models: ModelStore())
    for arg in a[2...] {
        let p = arg.split(separator: "#").map(String.init)
        for t in try await separator.turns(in: try Transcriber.load(URL(filePath: p[0])), speakers: p.count > 1 ? Int(p[1]) : nil) {
            print("TUR", arg, t.speaker, String(format: "%.2f %.2f", t.start, t.end))
        }
    }
    exit(0)
}
if a.count >= 4, a[1] == "enhance" {
    for i in stride(from: 2, to: a.count - 1, by: 2) { try SpeechEnhancer.process(URL(filePath: a[i]), to: URL(filePath: a[i + 1])) }
    exit(0)
}
guard a.count >= 3, let model = SpeechModel.all.first(where: { $0.id == a[2] }) else {
    print("Modeller:", SpeechModel.all.map(\.id).joined(separator: ", ")); exit(1)
}
switch a[1] {
case "download":
    try await ModelStore().download(model) { _ in }
    print("Lastet ned", model.id)
case "file" where a.count == 5:
    let t = try await Transcriber(model: model).transcribe([(.app, try Transcriber.load(URL(filePath: a[4])))], language: SpokenLanguage(rawValue: a[3]))
    for s in t.segments { print(String(format: "%7.2f–%7.2f ", s.start, s.end) + s.text) }
    print(t.language.rawValue, String(format: "%.1f s", t.processingSeconds), footprintMB(), "MB")
case "process" where a.count == 5:
    // Samme løype som appen, på et opptak i mappen a[3] med id a[4]. Modellen velges etter språk.
    let store = RecordingStore(root: URL(filePath: a[3]))
    let nb = SpeechModel.all[0], en = SpeechModel.all[2]
    let t = try await MeetingProcessor(recordings: store, models: ModelStore())
        .run(a[4], model: nil, preferred: [.norwegian: nb, .english: en], language: nil, speakers: nil) { _, _ in }
    print(t.modelID, t.language.rawValue, t.segments.count, "segmenter,", t.speakers, footprintMB(), "MB")
case "language" where a.count == 4:
    let t = try await Transcriber(model: model)
    let files = try FileManager.default.contentsOfDirectory(at: URL(filePath: a[3]), includingPropertiesForKeys: nil).filter { $0.pathExtension == "wav" }
    var count: [String: Int] = [:]
    for f in files.sorted(by: { $0.path < $1.path }).prefix(15) { count[try await t.detectLanguage([(.app, try Transcriber.load(f))]).rawValue, default: 0] += 1 }
    print(model.id, a[3].split(separator: "/").last!, count)
case "wer" where a.count == 5:
    let load = Date.now
    let transcriber = try await Transcriber(model: model)
    let loaded = Date.now.timeIntervalSince(load)
    var wer = WordErrorRate(), seconds = 0.0
    let files = try FileManager.default.contentsOfDirectory(at: URL(filePath: a[4]), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "wav" }.sorted { $0.path < $1.path }
    for f in files {
        let t = try await transcriber.transcribe([(.app, try Transcriber.load(f))], language: SpokenLanguage(rawValue: a[3]))
        seconds += t.processingSeconds
        wer.add(reference: try String(contentsOf: f.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8),
                hypothesis: t.segments.map(\.text).joined(separator: " "))
    }
    print(String(format: "%@ %@: WER %.1f %% (%d ord, %d klipp), %.1f s, lasting %.1f s, minne %d MB",
                 model.id, a[3], wer.rate * 100, wer.words, files.count, seconds, loaded, footprintMB()))
case "meeting" where a.count == 6:
    // Hele løypa på to lydfiler: app, mikrofon.
    let models = ModelStore()
    let app = try Transcriber.load(URL(filePath: a[4])), mic = try Transcriber.load(URL(filePath: a[5]))
    var clock = Date.now
    func lap(_ s: String) { print(String(format: "[%@: %.1f s]", s, Date.now.timeIntervalSince(clock))); clock = .now }
    let echo = EchoDetector.detect(mic: mic, reference: app)
    lap("ekko \(echo.map { "\($0.delay) s, styrke \($0.strength)" } ?? "nei")")
    let clean = if let echo { try await EchoCanceller(models: models).process(mic: mic, reference: app, delay: echo.delay) } else { mic }
    lap("ekkofjerning")
    let turns = try await SpeakerSeparator(models: models).turns(in: app, speakers: nil)
    lap("talere")
    for t in turns { print(String(format: "  %@ %.1f–%.1f", t.speaker, t.start, t.end)) }
    var t = try await Transcriber(model: model).transcribe([(.app, app), (.mic, clean)], turns: turns, language: SpokenLanguage(rawValue: a[3]))
    print("transkriberingstid", t.processingSeconds)
    if echo != nil { t.segments = EchoFilter.mark(t.segments) }
    lap("tekst")
    print(MarkdownExporter.export(t, title: "Test", date: .now, duration: Double(app.count) / 16000, names: [:]))
    for s in t.segments where s.possibleEcho == true { print("EKKO?", s.start, s.text) }
default: print("Ukjent kommando"); exit(1)
}
