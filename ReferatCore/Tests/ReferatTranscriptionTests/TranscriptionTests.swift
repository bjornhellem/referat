import AVFoundation
import Foundation
import ReferatCore
import Testing
@testable import ReferatTranscription

@Suite struct ChunkerTests {
    @Test func slårSammenNæreOmråderOgDelerVedStillhet() {
        #expect(Chunker.chunks([0...5, 6...10, 20...22]) == [0...10, 20...22])
        #expect(Chunker.chunks([]) == [])
    }
    @Test func kutterDerTalerenSkifter() {
        let turns = [SpeakerTurn(speaker: "S1", start: 0, end: 4), .init(speaker: "S2", start: 4.2, end: 4.5), .init(speaker: "S1", start: 4.6, end: 6),
                     .init(speaker: "S2", start: 7, end: 9)]
        // Det korte innslaget gir ikke kutt; skiftet ved 6,5 s gjør det.
        #expect(Chunker.chunks([0...9], turns: turns) == [0...6.5, 6.5...9])
        #expect(Chunker.chunks([0...6, 7...9], turns: turns) == [0...6, 7...9])
    }
    @Test func overskriderAldriMaks() {
        let speech = (0..<60).map { Double($0) * 2...Double($0) * 2 + 1.8 }
        let c = Chunker.chunks(speech)
        #expect(c.allSatisfy { $0.upperBound - $0.lowerBound <= Chunker.maxSeconds })
        #expect(c.first?.lowerBound == 0 && c.last?.upperBound == speech.last?.upperBound)
    }
}

@Suite struct SanityTests {
    @Test func finnerTaleUtenTekst() {
        #expect(Sanity.missing([0...10], covered: [2...4, 4.5...8]) == [0...2, 8...10])
        #expect(Sanity.missing([0...1.5, 5...6], covered: [0...1]) == [5...6])
    }
    @Test func oppdagerLøkker() {
        let loop = String(repeating: "hvor viktig det er å bruke metodene og ", count: 4)
        #expect(Sanity.isLooping([.init(start: 0, end: 9, text: loop)], seconds: 20))
        #expect(Sanity.withoutLoop([.init(start: 0, end: 9, text: "Først " + loop)], seconds: 20).map(\.text) == ["Først hvor viktig det er å bruke metodene og"])
        #expect(!Sanity.isLooping([.init(start: 0, end: 9, text: "vi møtes på tirsdag klokken ni og går gjennom planen for neste kvartal")], seconds: 6))
    }
}

@Suite struct WERTests {
    @Test func tellerFeil() {
        var w = WordErrorRate()
        w.add(reference: "Hei, på deg!", hypothesis: "hei på deg")
        #expect(w.errors == 0 && w.words == 3)
        w.add(reference: "en to tre", hypothesis: "en tre fire")
        #expect(w.errors == 2 && w.words == 6)
        w.add(reference: "en", hypothesis: "")
        #expect(w.errors == 3)
    }
}

@Suite struct LanguageTests {
    @Test func nabospråkRegnesSomNorsk() {
        let p = ["no": 0.2, "da": 0.3, "en": 0.4]
        #expect(englishShare { p[$0] ?? 0 } < 0.5)
        #expect(englishShare { _ in 0 } == 0)
    }
}

@Suite struct ModelStoreTests {
    @Test func kontrollererHasher() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("hello\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        // git hash-object og shasum -a 256 av "hello\n"
        #expect(try ModelStore.verify(url, .init(rfilename: "a", blobId: "ce013625030ba8dba906f756967f9e9ca394464a")))
        let sha = "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03"
        #expect(try ModelStore.verify(url, .init(rfilename: "a", blobId: "x", lfs: .init(sha256: sha))))
        #expect(try !ModelStore.verify(url, .init(rfilename: "a", blobId: "x")))
    }
    @Test func velgerBareØnskedeFiler() {
        let files = ["m/a", "m/b/c", "n/a", "m/../x"].map { ModelStore.RemoteFile(rfilename: $0) }
        #expect(ModelStore.select(files, for: .init(repo: "", revision: "", prefix: "m/", files: nil)).map(\.rfilename) == ["m/a", "m/b/c"])
    }
}

@Suite struct TranscriptStorageTests {
    @Test func lagresPerModell() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let info = try store.create(app: .init(name: "T", bundleID: "t", path: "/T.app"))
        for m in SpeechModel.all {
            try store.save(Transcript(modelID: m.id, language: .norwegian, createdAt: Date(timeIntervalSince1970: 0), processingSeconds: 1,
                                      segments: [.init(id: 0, track: .mic, start: 0, end: 1, text: m.name)]), for: info.id)
        }
        #expect(store.transcripts(for: info.id).map(\.modelID) == SpeechModel.all.map(\.id))
    }
}
