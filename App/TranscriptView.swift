import AppKit
import ReferatCore
import ReferatTranscription
import SwiftUI
import UniformTypeIdentifiers

/// Avspilling, talere og transkripsjoner for ett opptak.
struct SessionView: View {
    let session: SessionInfo
    @Environment(AppModel.self) private var model
    @State private var player: Player
    @State private var transcripts: [Transcript] = []
    @State private var names: [String: String] = [:]
    @State private var speakerCount: Int?
    @State private var shown: String?
    @State private var comparing = false
    @State private var showEcho = false
    @State private var people: [String: UUID] = [:]
    /// Bare i minnet, og bare mens vinduet er åpent.
    @State private var voices: [String: Voice] = [:]
    @State private var enrolling: Enrollment?
    /// Når lyden slettes automatisk.
    @State private var deadline: Date?
    /// Om avspilleren bruker den rensede lyden.
    @State private var clean: Bool
    /// Modellvalget som venter på bekreftelse. Ytre nil: ingen venter. Indre nil: automatisk valg.
    @State private var overwriting: SpeechModel??

    init(session: SessionInfo, directory: URL) {
        self.session = session
        let clean = Self.playsClean(session)
        _clean = State(initialValue: clean)
        _player = State(initialValue: Player(directory: session.hasAudio ? directory : nil, tracks: session.app.tracks, clean: clean))
    }

    private static func playsClean(_ s: SessionInfo) -> Bool { s.removeNoise == true && s.hasAudio && AppModel.shared.store.hasCleanAudio(s) }

    /// Bytter mellom renset og original lyd uten å miste stedet i møtet.
    private func refreshPlayer() {
        let want = Self.playsClean(session)
        guard session.hasAudio, want != clean else { return }
        let old = player, was = old.isPlaying
        old.pause()
        let new = Player(directory: model.store.directory(session.id), tracks: session.app.tracks, clean: want)
        new.time = old.time; new.volume = old.volume
        player = new; clean = want
        if was { new.play() }
    }

    private var current: Transcript? { transcripts.first { $0.modelID == shown } }

    var body: some View {
        VStack(spacing: 0) {
            if let deleted = session.audioDeletedAt {
                Label("Lyden ble slettet \(deleted.formatted(date: .long, time: .omitted)). Teksten er beholdt.", systemImage: "speaker.slash")
                    .foregroundStyle(.secondary).padding(16)
            } else {
                PlayerView(player: player, directory: model.store.directory(session.id))
                retention
            }
            Divider()
            toolbar.padding(12)
            if let t = current, !comparing, !t.speakers.isEmpty { speakerBar(t) }
            Divider()
            if transcripts.isEmpty {
                ContentUnavailableView("Ingen transkripsjon ennå", systemImage: "text.alignleft", description: Text(hint ?? "Velg «Transkriber» for å starte."))
            } else {
                HStack(spacing: 0) {
                    ForEach(comparing ? transcripts : transcripts.filter { $0.modelID == shown }, id: \.modelID) { t in
                        TranscriptColumn(title: name(t), transcript: t, names: names, player: player, showEcho: showEcho,
                                         edit: comparing ? nil : { change in edit(t.modelID, change) })
                        if comparing, t.modelID != transcripts.last?.modelID { Divider() }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .onAppear { load(); model.openSession = session.id; model.cleanAudio(session) }
        .onDisappear { if model.openSession == session.id { model.openSession = nil } }
        .onChange(of: session.hasAudio) { player.pause(); player = Player(directory: nil) }
        .onChange(of: model.transcriptVersion) { load(); refreshPlayer() }
        .onChange(of: session) { deadline = model.audioDeadline(session); refreshPlayer() }
        .onChange(of: model.audioRetention) { deadline = model.audioDeadline(session) }
        .task(id: "\(model.transcriptVersion) \(model.profiles.isEmpty)") { await findVoices() }
        .sheet(item: $enrolling) { e in
            EnrollView(enrollment: e, profiles: model.profiles.filter { !taken.contains($0.id) }, threshold: model.voiceThreshold) { profile, name, consent in
                try model.confirm(speaker: e.id, in: session.id, voice: e.voice, profile: profile, name: name, consent: consent)
                load()
            }
        }
        .confirmationDialog("Transkribere på nytt?", isPresented: .init(get: { overwriting != nil }, set: { if !$0 { overwriting = nil } })) {
            Button("Transkriber på nytt", role: .destructive) { if case .some(let m) = overwriting { model.transcribe(session, with: m, speakers: speakerCount) } }
        } message: { Text("Rettelsene du har gjort i denne transkripsjonen, blir borte.") }
    }

    private var retention: some View {
        HStack {
            Toggle("Fjern bakgrunnsstøy", isOn: .init(get: { session.removeNoise == true }, set: { model.setRemoveNoise($0, for: session.id) }))
                .disabled(model.cleaning != nil || model.isQueued(session.id))
                .help("Demper støy og løfter fram svake stemmer i avspillingen. Neste gang du transkriberer, løftes svake stemmer også for talemodellen. Originallyden beholdes.")
            if let c = model.cleaning, c.id == session.id {
                ProgressView(value: c.progress).frame(width: 100).accessibilityLabel("Fjerner støy")
                Button("Avbryt") { model.cancelCleaning() }.controlSize(.small)
            }
            Spacer().frame(width: 16)
            Toggle("Behold lyden", isOn: .init(get: { session.keepAudio == true }, set: { model.setKeepAudio($0, for: session.id) }))
                .help("Unntar møtet fra automatisk sletting av lyd, som velges i Innstillinger.")
            if let deadline { Text("Slettes \(deadline.formatted(date: .long, time: .omitted))").font(.callout).foregroundStyle(.secondary) }
        }
        .padding(.bottom, 12)
    }

    private var hint: String? {
        if !session.hasAudio { return "Lyden er slettet, så møtet kan ikke transkriberes på nytt." }
        if model.installed.isEmpty { return "Last ned en modell under Innstillinger → Modeller." }
        if !model.hasSupport { return "Last ned hjelpemodellene under Innstillinger → Modeller." }
        return nil
    }

    private var toolbar: some View {
        HStack {
            if transcripts.count > 1 {
                Toggle("Sammenlign", isOn: $comparing).toggleStyle(.button)
                if !comparing {
                    Picker("Transkripsjon", selection: $shown) {
                        ForEach(transcripts, id: \.modelID) { Text(name($0)).tag(String?.some($0.modelID)) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            let echoes = current?.segments.count { $0.possibleEcho == true } ?? 0
            if echoes > 0 {
                Toggle("Vis mulig ekko (\(echoes))", isOn: $showEcho)
                    .help("«Meg»-tekst som ligner det de andre sa samtidig. Den er skjult og kommer ikke med i eksporten.")
            }
            Spacer()
            if let job = model.transcribing, job.sessionID == session.id {
                ProgressView(value: job.progress).frame(width: 120)
                Text(job.label).font(.caption).foregroundStyle(.secondary)
                Button("Avbryt") { model.cancelTranscription() }
            } else if model.isQueued(session.id) {
                Text("Venter på tur").foregroundStyle(.secondary)
            } else if session.hasAudio {
                Picker(session.app.isMicrophone ? "Talere" : "Andre talere", selection: $speakerCount) {
                    Text("Automatisk").tag(Int?.none)
                    ForEach(1..<11, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
                }
                .fixedSize().help("Antall personer i møtet \(session.app.isMicrophone ? "medregnet deg selv" : "utenom deg"). Brukes neste gang du transkriberer.")
                Menu("Transkriber") {
                    Button("Velg modell etter språk") { start(nil) }
                    Divider()
                    ForEach(SpeechModel.all.filter(model.installed.contains)) { m in Button("Med \(m.name)") { start(m) } }
                }
                .fixedSize().disabled(hint != nil || model.cleaning?.id == session.id).help(hint ?? "")
            }
            Menu("Eksporter") {
                Button("Lagre som Markdown …", action: export)
                Button("Kopier Markdown") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(markdown ?? "", forType: .string)
                }
            }
            .fixedSize().disabled(current == nil || comparing)
        }
    }

    private func start(_ m: SpeechModel?) {
        let candidates = m.map { [$0.id] } ?? model.preferred.values.map(\.id)
        if transcripts.contains(where: { candidates.contains($0.modelID) && $0.isEdited }) { overwriting = .some(m) }
        else { model.transcribe(session, with: m, speakers: speakerCount) }
    }

    /// Personer som allerede er bekreftet som en taler i dette møtet.
    private var taken: Set<UUID> { Set(people.values).intersection(model.profiles.map(\.id)) }

    private func findVoices() async {
        voices = [:]
        if model.profiles.isEmpty { model.loadProfiles() }
        guard session.hasAudio, !model.profiles.isEmpty, model.hasSupport, current != nil else { return }
        // Uten forslag kan møtet fortsatt brukes, så feil her stopper ingenting.
        voices = (try? await model.voices(in: session.id, transcript: current)) ?? [:]
    }

    private func enroll(_ s: String) {
        Task {
            do {
                guard let v = try await model.voices(in: session.id, transcript: current)[s] else { throw ReferatError("Fant ikke stemmen i opptaket") }
                enrolling = Enrollment(id: s, name: names[s] ?? "", voice: v)
            } catch { NSAlert(error: error).runModal() }
        }
    }

    private func attempt(_ body: () throws -> Void) {
        do { try body() } catch { NSAlert(error: error).runModal() }
        load()
    }

    @ViewBuilder private func voiceStatus(_ s: String, _ match: VoiceMatch?) -> some View {
        if let id = people[s], let p = model.profiles.first(where: { $0.id == id }) {
            Menu {
                Button("Dette er ikke \(p.name). Fjern stemmen fra profilen", role: .destructive) { attempt { try model.unlink(speaker: s, in: session.id) } }
            } label: { Image(systemName: "checkmark.seal.fill") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Bekreftet. Stemmen er lagret i profilen til \(p.name).").accessibilityLabel("Bekreftet som \(p.name)")
        } else {
            if (names[s] ?? "").isEmpty {
                switch match {
                case .suggestion(let id, let name, let score):
                    Button("\(name)?") {
                        guard let v = voices[s], let p = model.profiles.first(where: { $0.id == id }) else { return }
                        attempt { try model.confirm(speaker: s, in: session.id, voice: v, profile: p) }
                    }
                    .controlSize(.small)
                    .help("Stemmen ligner (\(Int(score * 100)) %). Hør først, og klikk bare hvis det stemmer. Da lagres også dette møtets stemmeavtrykk i profilen.")
                case .unsure: Text("usikker").font(.caption).foregroundStyle(.secondary).help("Ingen profil ligner nok til å foreslå et navn.")
                case .tooLittleSpeech: Text("for lite tale").font(.caption).foregroundStyle(.secondary)
                case nil: EmptyView()
                }
            }
            Button { enroll(s) } label: { Image(systemName: "person.wave.2") }
                .buttonStyle(.borderless).disabled(!session.hasAudio || !model.hasSupport || model.profileError != nil)
                .help(!session.hasAudio ? "Lyden er slettet." : model.profileError ?? "Lagre stemmen i en profil …").accessibilityLabel("Lagre stemmen i en profil")
        }
    }

    private func speakerBar(_ t: Transcript) -> some View {
        let matches = VoiceMatcher.match(voices.filter { !people.keys.contains($0.key) }, profiles: model.profiles, threshold: model.voiceThreshold, taken: taken)
        return ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(t.speakers, id: \.self) { s in
                    HStack(spacing: 4) {
                        Button {
                            // Den lengste replikken er lettest å kjenne igjen stemmen på.
                            if let longest = t.segments.filter({ $0.speaker == s }).max(by: { $0.end - $0.start < $1.end - $1.start }) {
                                player.seek(longest.start); player.play()
                            }
                        } label: { Image(systemName: "play.circle") }
                            .buttonStyle(.borderless).disabled(!session.hasAudio).accessibilityLabel("Hør \(Transcript.label(s, track: .app, names: names))")
                        TextField("Taler \(s.dropFirst())", text: .init(get: { names[s] ?? "" }, set: { names[s] = $0; saveNames() }))
                            .textFieldStyle(.roundedBorder).frame(width: 130)
                            .disabled(people[s].map(taken.contains) ?? false)
                        voiceStatus(s, matches[s])
                    }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func load() {
        deadline = model.audioDeadline(session)
        transcripts = model.store.transcripts(for: session.id)
        let analysis = model.store.analysis(for: session.id)
        names = analysis?.names ?? [:]
        people = analysis?.people ?? [:]
        speakerCount = analysis?.requestedSpeakers
        if current == nil { shown = transcripts.max { $0.createdAt < $1.createdAt }?.modelID }
        if transcripts.count < 2 { comparing = false }
    }

    private func edit(_ modelID: String, _ change: (inout Transcript) -> Void) {
        guard let i = transcripts.firstIndex(where: { $0.modelID == modelID }) else { return }
        change(&transcripts[i])
        do { try model.store.save(transcripts[i], for: session.id) } catch { model.error = error.localizedDescription }
    }

    private func saveNames() {
        guard var a = model.store.analysis(for: session.id) else { return }
        a.names = names
        do { try model.store.save(a, for: session.id) } catch { model.error = error.localizedDescription }
    }

    private var title: String { "Møte \(session.startedAt.formatted(.iso8601.year().month().day()))" }
    private var markdown: String? {
        current.map { MarkdownExporter.export($0, title: title, date: session.startedAt, duration: session.duration ?? 0, names: names) }
    }

    private func export() {
        guard let markdown else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = title + ".md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(markdown.utf8).write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
    }

    private func name(_ t: Transcript) -> String { SpeechModel.all.first { $0.id == t.modelID }?.name ?? t.modelID }
}

private struct TranscriptColumn: View {
    let title: String
    let transcript: Transcript
    let names: [String: String]
    let player: Player
    let showEcho: Bool
    /// nil når kolonnen bare skal leses.
    let edit: (((inout Transcript) -> Void) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(title) · \(transcript.language == .norwegian ? "norsk" : "engelsk") · tok \(AppModel.format(transcript.processingSeconds))")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if transcript.segments.isEmpty { Text("Fant ingen tale i opptaket.").foregroundStyle(.secondary) }
                    ForEach(transcript.segments.filter { showEcho || $0.possibleEcho != true }) { s in row(s) }
                }
                .padding(12)
            }
        }
    }

    private func row(_ s: Transcript.Segment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(AppModel.format(s.start)) { player.seek(s.start); player.play() }
                .buttonStyle(.link).monospacedDigit().disabled(!player.hasAudio).accessibilityLabel("Spill av fra \(AppModel.format(s.start))")
            speaker(s).frame(width: 110, alignment: .leading)
            if let edit {
                EditableText(text: s.text) { new in edit { $0.setText(new, segment: s.id) } }.id(s.text)
            } else {
                Text(s.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let original = s.original {
                Button { edit? { $0.setText(original, segment: s.id) } } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).disabled(edit == nil).help("Tilbake til: \(original)").accessibilityLabel("Angre rettelsen")
            }
        }
        .opacity(s.possibleEcho == true ? 0.5 : 1)
        .padding(4)
        .background(player.hasAudio && player.time >= s.start && player.time < s.end ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 4))
    }

    @ViewBuilder private func speaker(_ s: Transcript.Segment) -> some View {
        let label = Transcript.label(s.speaker, track: s.track, names: names)
        if let edit, s.track == .app, !transcript.speakers.isEmpty {
            Menu(label) {
                ForEach(transcript.speakers, id: \.self) { id in
                    Button(Transcript.label(id, track: .app, names: names)) {
                        edit { t in if let i = t.segments.firstIndex(where: { $0.id == s.id }) { t.segments[i].speaker = id } }
                    }
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).help("Bytt taler for denne replikken")
        } else if let edit, s.possibleEcho == true {
            Button("Meg?") { edit { t in if let i = t.segments.firstIndex(where: { $0.id == s.id }) { t.segments[i].possibleEcho = nil } } }
                .buttonStyle(.link).help("Mulig ekko. Klikk for å beholde som din tale.")
        } else {
            Text(label).foregroundStyle(s.track == .mic ? .blue : .secondary).lineLimit(1)
        }
    }
}

/// Tekst som kan rettes på stedet. Lagres når feltet forlates eller med retur.
private struct EditableText: View {
    let save: (String) -> Void
    private let initial: String
    @State private var text: String
    @FocusState private var focused: Bool

    init(text: String, save: @escaping (String) -> Void) {
        initial = text
        self.save = save
        _text = State(initialValue: text)
    }

    var body: some View {
        TextField("Tekst", text: $text, axis: .vertical)
            .labelsHidden().textFieldStyle(.plain).focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { if !focused { commit() } }
            .onDisappear(perform: commit)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commit() { if text != initial { save(text) } }
}
