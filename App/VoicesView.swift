import ReferatTranscription
import SwiftUI

/// Oversikt over stemmeprofiler, terskel og sletting.
struct VoicesView: View {
    @Environment(AppModel.self) private var model
    @State private var deleting: VoiceProfile?
    @State private var deletingAll = false

    var body: some View {
        @Bindable var model = model
        Form {
            if let e = model.profileError {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Section {
                if model.profiles.isEmpty, model.profileError == nil {
                    Text("Ingen profiler ennå. Åpne et transkribert opptak og velg symbolet ved siden av en taler.").foregroundStyle(.secondary)
                }
                ForEach(model.profiles) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            ProfileName(name: p.name) { model.renameProfile(p.id, to: $0) }.id(p.name)
                            Text(details(p)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Slett …", role: .destructive) { deleting = p }
                    }
                }
            } header: { Text("Personer") } footer: {
                Text("Profilene ligger kryptert på denne maskinen, med nøkkelen i nøkkelringen. De brukes bare til å foreslå navn. Sletter du et opptak, blir avtrykket i profilen værende til du sletter profilen.")
            }
            Section {
                Slider(value: $model.voiceThreshold, in: VoiceMatcher.thresholds, step: 0.05) { Text("Krav til likhet") }
                    minimumValueLabel: { Text("Flere forslag") } maximumValueLabel: { Text("Sikrere") }
                HStack {
                    Text("Nå: \(Int((model.voiceThreshold * 100).rounded())) %. Under dette vises «usikker».").foregroundStyle(.secondary)
                    Spacer()
                    Button("Standard") { model.voiceThreshold = VoiceMatcher.defaultThreshold }
                        .disabled(model.voiceThreshold == VoiceMatcher.defaultThreshold)
                }
            } header: { Text("Navneforslag") }
            if !model.profiles.isEmpty || model.profileError != nil {
                Button("Slett alle profiler …", role: .destructive) { deletingAll = true }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.loadProfiles() }
        .confirmationDialog("Slette profilen til \(deleting?.name ?? "")?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { p in
            Button("Slett profilen", role: .destructive) { model.deleteProfile(p.id) }
        } message: { _ in Text("Alle stemmeavtrykk og samtykket fjernes for godt. Navn du har satt i transkripsjoner, blir stående.") }
        .confirmationDialog("Slette alle stemmeprofiler?", isPresented: $deletingAll) {
            Button("Slett alle", role: .destructive) { model.deleteProfile(nil) }
        } message: { Text("Alle stemmeavtrykk, samtykker og krypteringsnøkkelen fjernes for godt.") }
    }

    private func details(_ p: VoiceProfile) -> String {
        let n = p.prints.count
        let prints = n == 0 ? "ingen stemmeavtrykk" : n == 1 ? "avtrykk fra 1 møte" : "avtrykk fra \(n) møter"
        let note = p.consent.note.isEmpty ? "" : " (\(p.consent.note))"
        return "\(prints) · samtykke \(p.consent.date.formatted(date: .abbreviated, time: .omitted))\(note)"
    }
}

private struct ProfileName: View {
    let save: (String) -> Void
    private let initial: String
    @State private var text: String
    @FocusState private var focused: Bool

    init(name: String, save: @escaping (String) -> Void) { initial = name; self.save = save; _text = State(initialValue: name) }

    var body: some View {
        TextField("Navn", text: $text).labelsHidden().textFieldStyle(.plain).focused($focused)
            .onSubmit(commit).onChange(of: focused) { if !focused { commit() } }
    }
    private func commit() {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { text = initial } else if text != initial { save(text) }
    }
}

/// Taleren som skal lagres i en profil. `id` er talerens merke i møtet.
struct Enrollment: Identifiable { var id: String; var name: String; var voice: Voice }

/// Brukeren bekrefter hvem taleren er. En ny person krever registrert samtykke.
struct EnrollView: View {
    let enrollment: Enrollment
    let profiles: [VoiceProfile]
    let threshold: Double
    let save: (VoiceProfile?, String, VoiceConsent?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var name: String
    @State private var consents = false
    @State private var note = ""
    @State private var error: String?

    init(enrollment: Enrollment, profiles: [VoiceProfile], threshold: Double, save: @escaping (VoiceProfile?, String, VoiceConsent?) throws -> Void) {
        self.enrollment = enrollment; self.profiles = profiles; self.threshold = threshold; self.save = save
        _name = State(initialValue: enrollment.name)
        _selected = State(initialValue: profiles.first { $0.name.caseInsensitiveCompare(enrollment.name) == .orderedSame }?.id)
    }

    private var profile: VoiceProfile? { profiles.first { $0.id == selected } }
    private var problem: String? {
        if enrollment.voice.isTooShort { return "Det er for lite sammenhengende tale fra denne taleren til å lagre stemmen." }
        if enrollment.voice.isMixed { return "Dette ser ut til å være flere personer blandet sammen. Velg antall under «Andre talere» og transkriber på nytt, eller flytt replikker til riktig taler." }
        return nil
    }
    private var canSave: Bool {
        problem == nil && (profile != nil || (consents && !name.trimmingCharacters(in: .whitespaces).isEmpty))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    if !profiles.isEmpty {
                        Picker("Person", selection: $selected) {
                            Text("Ny person").tag(UUID?.none)
                            ForEach(profiles) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                    }
                    if let profile {
                        Text("Samtykke registrert \(profile.consent.date.formatted(date: .long, time: .omitted)).").foregroundStyle(.secondary)
                        if let s = VoiceMatcher.similarity(enrollment.voice, to: profile), s < threshold {
                            Label("Stemmen ligner lite på profilen (\(max(0, Int(s * 100))) %). Kontroller at dette er \(profile.name).", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    } else {
                        TextField("Navn", text: $name)
                        Toggle("Personen har samtykket til at stemmen lagres på denne maskinen og brukes til å foreslå navn i senere møter", isOn: $consents)
                        TextField("Hvordan samtykket ble gitt", text: $note, prompt: Text("Valgfritt, f.eks. muntlig i møtet"))
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Avbryt", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Lagre stemmen") {
                    do {
                        try save(profile, name, profile == nil ? VoiceConsent(note: note.trimmingCharacters(in: .whitespaces)) : nil)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction).disabled(!canSave)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460, height: 340)
    }
}
