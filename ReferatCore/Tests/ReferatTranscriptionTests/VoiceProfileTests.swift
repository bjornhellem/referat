import CryptoKit
import Foundation
import Testing
@testable import ReferatTranscription

private final class MemoryVault: KeyVault, @unchecked Sendable {
    var keys: [String: SymmetricKey] = [:]
    func key(_ id: String) -> SymmetricKey? { keys[id] }
    func store(_ key: SymmetricKey, id: String) { keys[id] = key }
    func delete(_ id: String) { keys[id] = nil }
}

private func voice(_ x: Float, _ y: Float, _ z: Float = 0, seconds: Double = 30, consistency: Double = 1) -> Voice {
    Voice(vector: Voice.normalized([x, y, z])!, seconds: seconds, consistency: consistency)
}

@Suite struct VoiceProfileStoreTests {
    private let vault = MemoryVault()
    private let url = FileManager.default.temporaryDirectory.appending(path: "referat-\(UUID().uuidString)/profiler.json")
    private var store: VoiceProfileStore { VoiceProfileStore(url: url, vault: vault) }
    private let consent = VoiceConsent(note: "muntlig")

    @Test func lagrerKryptertOgLeserTilbake() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try store.all().isEmpty && vault.keys.isEmpty)
        let p = try store.create(name: " Kari Nordmann ", consent: consent, voice: voice(1, 0), sessionID: "opptak-1")
        try store.confirm(p.id, voice: voice(1, 1), sessionID: "m2")
        try store.confirm(p.id, voice: voice(0, 1), sessionID: "m2")   // erstatter, legger ikke til
        let read = try store.all()
        #expect(read.count == 1 && read[0].name == "Kari Nordmann" && read[0].consent.note == "muntlig")
        #expect(read[0].prints.map(\.sessionID) == ["opptak-1", "m2"] && read[0].prints[1].vector == [0, 1, 0])
        let raw = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        // Lang id med bindestrek: korte tekster kan dukke opp tilfeldig i base64.
        #expect(!raw.contains("Kari") && !raw.contains("vector") && !raw.contains("opptak-1"))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func slettingFjernerAltOgGjørGamleKopierUleselige() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let kari = try store.create(name: "Kari", consent: consent, voice: voice(1, 0), sessionID: "m1")
        try store.confirm(kari.id, voice: voice(1, 0), sessionID: "m2")
        let ola = try store.create(name: "Ola", consent: consent, voice: voice(0, 1), sessionID: "m1")
        let copy = try Data(contentsOf: url)
        try store.delete(kari.id)
        #expect(try store.all().map(\.id) == [ola.id] && vault.keys.count == 1)
        let now = try Data(contentsOf: url)
        try copy.write(to: url)
        #expect(throws: (any Error).self) { try store.all() }
        try now.write(to: url)
        try store.delete(ola.id)
        #expect(vault.keys.isEmpty && !FileManager.default.fileExists(atPath: url.path))
    }

    @Test func fjernerEttMøte() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let p = try store.create(name: "Kari", consent: consent, voice: voice(1, 0), sessionID: "m1")
        try store.removePrint(p.id, sessionID: "m1")
        #expect(try store.all()[0].prints.isEmpty && vault.keys.count == 1)
    }

    @Test func overskriverAldriProfilerSomIkkeKanLeses() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try store.create(name: "Kari", consent: consent, voice: voice(1, 0), sessionID: "m1")
        let before = try Data(contentsOf: url)
        vault.keys = [:]
        #expect(throws: (any Error).self) { try store.create(name: "Ola", consent: consent, voice: voice(0, 1), sessionID: "m1") }
        #expect(try Data(contentsOf: url) == before)
        try store.deleteAll()
        #expect(try store.all().isEmpty)
    }

    @Test func avviserKorteOgBlandedeStemmer() throws {
        #expect(throws: (any Error).self) { try store.create(name: "Kari", consent: consent, voice: voice(1, 0, seconds: 3), sessionID: "m1") }
        #expect(throws: (any Error).self) { try store.create(name: "Kari", consent: consent, voice: voice(1, 0, consistency: 0.7), sessionID: "m1") }
        #expect(!FileManager.default.fileExists(atPath: url.path) && vault.keys.isEmpty)
    }

    @Test func nøkkelringenLagrerOgSletter() throws {
        let k = Keychain(service: "no.hellem.referat.test-\(UUID().uuidString)")
        let key = SymmetricKey(size: .bits256)
        defer { try? k.delete("a") }
        #expect(try k.key("a") == nil)
        try k.store(key, id: "a")
        #expect(try k.key("a") == key)
        try k.delete("a")
        #expect(try k.key("a") == nil)
    }
}

@Suite struct VoiceMatcherTests {
    private func profile(_ name: String, _ v: [Voice]) -> VoiceProfile {
        var p = VoiceProfile(id: UUID(), name: name, consent: .init(note: ""))
        p.prints = v.enumerated().map { .init(sessionID: "m\($0)", date: .now, seconds: 30, model: SpeakerSeparator.voiceModel, vector: $1.vector) }
        return p
    }

    @Test func foreslårBareOverTerskelen() {
        let kari = profile("Kari", [voice(1, 0)]), ola = profile("Ola", [voice(0, 1)])
        func m(_ v: Voice, _ t: Double = 0.6) -> VoiceMatch? { VoiceMatcher.match(["S1": v], profiles: [kari, ola], threshold: t)["S1"] }
        if case .suggestion(let id, "Kari", let s) = m(voice(1, 0.1)) { #expect(id == kari.id && s > 0.9) } else { Issue.record("mangler forslag") }
        #expect(m(voice(0.5, 0, 1)) == .unsure)
        #expect(m(voice(1, 0.95)) == .unsure)          // ligner like mye på begge
        #expect(m(voice(1, 0, seconds: 4)) == .tooLittleSpeech)
        #expect(m(voice(1, 0, consistency: 0.5)) == .unsure)
        #expect(m(voice(1, 0, 0.6), 0.9) == .unsure && m(voice(1, 0, 0.6), 0.8) != .unsure)
    }

    @Test func enPersonErBareÉnTaler() {
        let kari = profile("Kari", [voice(1, 0)])
        let clear = VoiceMatcher.match(["S1": voice(1, 0), "S2": voice(1, 0, 0.8)], profiles: [kari], threshold: 0.6)
        #expect(clear["S1"] != .unsure && clear["S2"] == .unsure)
        let equal = VoiceMatcher.match(["S1": voice(1, 0), "S2": voice(1, 0.05)], profiles: [kari], threshold: 0.6)
        #expect(equal["S1"] == .unsure && equal["S2"] == .unsure)
        #expect(VoiceMatcher.match(["S1": voice(1, 0)], profiles: [kari], threshold: 0.6, taken: [kari.id])["S1"] == .unsure)
        #expect(VoiceMatcher.match(["S1": voice(1, 0)], profiles: [], threshold: 0.6).isEmpty)
    }

    @Test func avtrykketMerkerBlandedeStemmer() {
        let same = Voice(spans: [([1, 0], 10), ([1, 0.1], 10)])!, mixed = Voice(spans: [([1, 0], 10), ([0, 1], 10)])!
        #expect(!same.isMixed && mixed.isMixed)
    }

    @Test func flyttedeReplikkerHoldesUtenfor() {
        let turns = [SpeakerTurn(speaker: "S1", start: 0, end: 10)]
        let moved = [Transcript.Segment(id: 0, track: .app, start: 4, end: 9.5, text: "", speaker: "S2"), .init(id: 1, track: .mic, start: 0, end: 10, text: "")]
        #expect(SpeakerSeparator.cleanSpans(turns, segments: moved) == ["S1": [0..<4]])
    }
}
