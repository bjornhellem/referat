import Foundation
import ReferatCore
import Testing
@testable import ReferatTranscription

private func words(_ s: String, from start: Double, each: Double) -> [EngineWord] {
    s.split(separator: " ").enumerated().map { .init(start: start + Double($0) * each, end: start + Double($0 + 1) * each, text: " " + $1) }
}

@Suite struct SpeakerAssignerTests {
    let turns = [SpeakerTurn(speaker: "S1", start: 0, end: 2), SpeakerTurn(speaker: "S2", start: 2, end: 4)]

    @Test func delerDerTalerenSkifter() {
        let s = EngineSegment(start: 0, end: 4, text: " en to tre fire", words: words("en to tre fire", from: 0, each: 1))
        let r = SpeakerAssigner.split(s, turns: turns)
        #expect(r.map(\.0) == ["S1", "S2"])
        #expect(r.map(\.1.text) == [" en to", " tre fire"])
        #expect(r[0].1.start == 0 && r[1].1.start == 2 && r[1].1.end == 4)
    }
    @Test func kortOrdMidtISetningenFlyttesIkke() {
        let t = [SpeakerTurn(speaker: "S1", start: 0, end: 1), .init(speaker: "S2", start: 1, end: 1.2), .init(speaker: "S1", start: 1.2, end: 3)]
        let s = EngineSegment(start: 0, end: 2, text: " a b c d e", words: words("a b c d e", from: 0.2, each: 0.3))
        #expect(SpeakerAssigner.split(s, turns: t).map(\.0) == ["S1"])
    }
    @Test func utenOrdtiderVinnerDenSomSnakkerMest() {
        #expect(SpeakerAssigner.split(.init(start: 1.5, end: 4, text: "x"), turns: turns).map(\.0) == ["S2"])
        #expect(SpeakerAssigner.split(.init(start: 0, end: 1, text: "x"), turns: []).map(\.0) == [nil])
    }
    @Test func nummererEtterFørsteReplikkOgOversetterVedNyInndeling() {
        let n = SpeakerSeparator.number([.init(speaker: "B", start: 5, end: 6), .init(speaker: "A", start: 0, end: 1), .init(speaker: "B", start: 2, end: 3)])
        #expect(n.map(\.speaker) == ["S1", "S2", "S2"])
        #expect(SpeakerAssigner.mapping(from: turns, to: [.init(speaker: "S1", start: 1.9, end: 4), .init(speaker: "S2", start: 0, end: 1.9)]) == ["S1": "S2", "S2": "S1"])
    }
}

@Suite struct EchoTests {
    private func seg(_ id: Int, _ t: Track, _ a: Double, _ b: Double, _ s: String) -> Transcript.Segment { .init(id: id, track: t, start: a, end: b, text: s) }

    @Test func merkerGjentattTekstMenIkkeEgneSvar() {
        let r = EchoFilter.mark([
            seg(0, .app, 0, 5, "Vi må levere rapporten før fredag denne uken"),
            seg(1, .mic, 0.3, 5, "vi må levere rapporten før fredag i denne uka"),
            seg(2, .mic, 2, 3, "Det tror jeg ikke vi klarer"),
            seg(3, .mic, 20, 22, "Vi må levere rapporten før fredag"),
        ])
        #expect(r.map { $0.possibleEcho == true } == [false, true, false, false])
    }

    /// Støy med talelignende styrkevariasjon.
    private func speech(_ seconds: Int, seed: UInt64) -> [Float] {
        var state = seed
        func random() -> Float { state = state &* 6364136223846793005 &+ 1442695040888963407; return Float(state >> 40) / Float(1 << 24) * 2 - 1 }
        var out: [Float] = []
        while out.count < seconds * 16000 {
            let gain = max(0, random()) * 0.3
            for _ in 0..<(800 + Int(abs(random()) * 4000)) { out.append(random() * gain) }
        }
        return Array(out.prefix(seconds * 16000))
    }

    @Test func finnerForsinkelsenOgSkillerHodetelefoner() throws {
        let far = speech(60, seed: 1), near = speech(60, seed: 99)
        let delay = 1920  // 120 ms
        let echo = far.indices.map { i in (i >= delay ? far[i - delay] * 0.2 : 0) + (i % 320_000 < 80_000 ? near[i] * 0.3 : 0) }
        let found = try #require(EchoDetector.detect(mic: echo, reference: far))
        #expect(abs(found.delay - 0.12) <= 0.011)
        #expect(EchoDetector.detect(mic: near, reference: far) == nil)
        #expect(EchoDetector.detect(mic: near, reference: [Float](repeating: 0, count: near.count)) == nil)
    }
}

@Suite struct EditingAndExportTests {
    private func transcript() -> Transcript {
        Transcript(modelID: SpeechModel.all[0].id, language: .norwegian, createdAt: Date(timeIntervalSince1970: 0), processingSeconds: 1, segments: [
            .init(id: 0, track: .app, start: 1, end: 2, text: "Hei *alle*", speaker: "S1"),
            .init(id: 1, track: .app, start: 2, end: 3, text: "sammen.", speaker: "S1"),
            .init(id: 2, track: .mic, start: 3, end: 4, text: "Hei!"),
            .init(id: 3, track: .mic, start: 3, end: 4, text: "hei alle", possibleEcho: true),
            .init(id: 4, track: .app, start: 65, end: 66, text: "1. punkt", speaker: "S2"),
        ])
    }

    @Test func eksportererMarkdown() {
        let m = MarkdownExporter.export(transcript(), title: "Møte", date: Date(timeIntervalSince1970: 0), duration: 66, names: ["S1": "Kari"])
        #expect(m.contains("**Deltakere:** Kari, Meg, Taler 2"))
        #expect(m.contains("**Kari** (00:00:01)\n\nHei \\*alle\\* sammen.\n"))
        #expect(m.contains("**Taler 2** (00:01:05)\n\n1\\. punkt\n"))
        #expect(!m.contains("hei alle"))
    }
    @Test func rettingTarVarePåOriginalen() {
        var t = transcript()
        t.setText("Hei dere", segment: 2)
        #expect(t.isEdited && t.segments[2].original == "Hei!")
        t.setText("Hei!", segment: 2)
        #expect(!t.isEdited)
    }
    @Test func gammelTalerinndelingLagesPåNytt() throws {
        var a = try JSONDecoder().decode(MeetingAnalysis.self, from: Data(#"{"turns":[],"names":{"S1":"Kari"}}"#.utf8))
        #expect(a.names == ["S1": "Kari"] && a.needsNewTurns(speakers: nil))
        a.separatorVersion = SpeakerSeparator.version
        #expect(!a.needsNewTurns(speakers: nil) && a.needsNewTurns(speakers: 3))
    }
    @Test func leserTranskripsjonerFraFase2() throws {
        let old = #"{"createdAt":0,"language":"no","modelID":"x","processingSeconds":1,"segments":[{"end":1,"id":0,"start":0,"text":"a","track":"mic"}]}"#
        #expect(try JSONDecoder().decode(Transcript.self, from: Data(old.utf8)).segments[0].speaker == nil)
    }
}
