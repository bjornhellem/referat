import Foundation
import ReferatCore

public struct Transcript: Codable, Equatable, Sendable {
    public struct Segment: Codable, Equatable, Identifiable, Sendable {
        public var id: Int
        /// `.mic` er brukeren selv. `.app` er alle som skilles i talere, også når møtet er tatt opp bare med mikrofon.
        public var track: Track
        public var start: Double
        public var end: Double
        public var text: String
        /// "S1", "S2" … når `track` er `.app`, ellers nil.
        public var speaker: String?
        /// Teksten ligner det de andre sa samtidig. Skjules, men slettes aldri.
        public var possibleEcho: Bool?
        /// Motorens tekst når brukeren har rettet den.
        public var original: String?
    }
    public var modelID: String
    public var language: SpokenLanguage
    public var createdAt: Date
    /// Tiden transkriberingen tok, uten lasting av modellen.
    public var processingSeconds: Double
    public var segments: [Segment]

    public var speakers: [String] { Set(segments.compactMap(\.speaker)).sorted { ($0.count, $0) < ($1.count, $1) } }
    public var isEdited: Bool { segments.contains { $0.original != nil } }

    public mutating func setText(_ text: String, segment id: Int) {
        guard let i = segments.firstIndex(where: { $0.id == id }), segments[i].text != text else { return }
        let original = segments[i].original ?? segments[i].text
        segments[i].text = text
        segments[i].original = text == original ? nil : original
    }

    public static func label(_ speaker: String?, track: Track, names: [String: String]) -> String {
        if track == .mic { return "Meg" }
        guard let speaker else { return "Ukjent" }
        if let n = names[speaker]?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
        return "Taler \(speaker.dropFirst())"
    }
}

public struct SpeakerTurn: Codable, Equatable, Sendable {
    public var speaker: String
    public var start: Double
    public var end: Double
}

/// Det vi vet om lyden uavhengig av talemodell. Inneholder aldri stemme-embeddings.
public struct MeetingAnalysis: Codable, Equatable, Sendable {
    public var turns: [SpeakerTurn]
    /// Antall talere brukeren ba om, eller nil for automatisk.
    public var requestedSpeakers: Int?
    /// Forsinkelsen fra appsporet til mikrofonen når det er ekko.
    public var echoDelay: Double?
    public var names: [String: String] = [:]
    /// Talere brukeren har bekreftet mot en stemmeprofil. Bare profilens id, aldri avtrykket.
    public var people: [String: UUID]?
    /// `SpeakerSeparator.version` da turene ble laget. Mangler i de eldste opptakene.
    public var separatorVersion: Int?

    func needsNewTurns(speakers: Int?) -> Bool { separatorVersion != SpeakerSeparator.version || requestedSpeakers != speakers }
}

enum SpeakerAssigner {
    static let maxDistance = 1.0

    /// Deler et segment der taleren skifter. Uten ordtider får hele segmentet den som snakket mest.
    static func split(_ s: EngineSegment, turns: [SpeakerTurn]) -> [(String?, EngineSegment)] {
        guard !turns.isEmpty else { return [(nil, s)] }
        guard !s.words.isEmpty else { return [(dominant(s.start, s.end, turns), s)] }
        var runs: [(speaker: String?, words: [EngineWord])] = []
        for w in s.words {
            let who = nearest((w.start + w.end) / 2, turns) ?? runs.last?.speaker
            if let last = runs.last, last.speaker == who || last.speaker == nil {
                runs[runs.count - 1].words.append(w)
                runs[runs.count - 1].speaker = who
            } else { runs.append((who, [w])) }
        }
        // Ett kort ord midt i en annens setning er nesten alltid en unøyaktig ordtid.
        var i = 1
        while i + 1 < runs.count {
            let r = runs[i]
            if r.words.count == 1, r.words[0].end - r.words[0].start < 0.4, runs[i - 1].speaker == runs[i + 1].speaker {
                runs[i - 1].words += r.words + runs[i + 1].words
                runs.removeSubrange(i...(i + 1))
            } else { i += 1 }
        }
        if runs.count == 1 { return [(runs[0].speaker, s)] }
        return runs.enumerated().map { n, r in
            (r.speaker, EngineSegment(start: n == 0 ? s.start : r.words[0].start, end: n == runs.count - 1 ? s.end : r.words.last!.end,
                                      text: r.words.map(\.text).joined(), words: r.words))
        }
    }

    private static func nearest(_ t: Double, _ turns: [SpeakerTurn]) -> String? {
        turns.map { ($0.speaker, max($0.start - t, t - $0.end, 0)) }.min { $0.1 < $1.1 }.flatMap { $0.1 <= maxDistance ? $0.0 : nil }
    }

    private static func dominant(_ a: Double, _ b: Double, _ turns: [SpeakerTurn]) -> String? {
        var sum: [String: Double] = [:]
        for t in turns { let o = min(b, t.end) - max(a, t.start); if o > 0 { sum[t.speaker, default: 0] += o } }
        return sum.max { $0.value < $1.value }?.key ?? nearest((a + b) / 2, turns)
    }

    /// Finner hvilken ny taler hver gammel taler svarer til, etter mest felles taletid.
    static func mapping(from old: [SpeakerTurn], to new: [SpeakerTurn]) -> [String: String] {
        var overlap: [String: [String: Double]] = [:]
        for o in old { for n in new {
            let d = min(o.end, n.end) - max(o.start, n.start)
            if d > 0 { overlap[o.speaker, default: [:]][n.speaker, default: 0] += d }
        } }
        return overlap.compactMapValues { $0.max { $0.value < $1.value }?.key }
    }
}

/// Siste sikkerhetsnett etter ekkofjerningen: finner «Meg»-tekst som gjentar det de andre sa samtidig.
public enum EchoFilter {
    static let margin = 1.0

    public static func mark(_ segments: [Transcript.Segment]) -> [Transcript.Segment] {
        let app = segments.filter { $0.track == .app }
        return segments.map { s in
            guard s.track == .mic else { return s }
            let mine = WordErrorRate.normalize(s.text)
            let others = app.filter { $0.start < s.end + margin && $0.end > s.start - margin }.flatMap { WordErrorRate.normalize($0.text) }
            guard !mine.isEmpty, !others.isEmpty else { return s }
            let share = Double(commonLength(mine, others)) / Double(mine.count)
            var out = s
            // Korte svar som «ja» må stemme helt; lengre setninger kan ha noen feilhørte ord.
            if share >= (mine.count < 4 ? 1 : 0.7) { out.possibleEcho = true }
            return out
        }
    }

    /// Lengste felles delsekvens.
    static func commonLength(_ a: [String], _ b: [String]) -> Int {
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var diagonal = 0
            for j in b.indices {
                let up = row[j + 1]
                row[j + 1] = x == b[j] ? diagonal + 1 : max(up, row[j])
                diagonal = up
            }
        }
        return row[b.count]
    }
}

public enum MarkdownExporter {
    public static func export(_ t: Transcript, title: String, date: Date, duration: Double, names: [String: String]) -> String {
        let locale = Locale(identifier: "nb_NO")
        var out = "# \(escape(title))\n\n"
        out += "- **Dato:** \(date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(locale)))\n"
        out += "- **Varighet:** \(clock(duration))\n"
        let visible = t.segments.filter { $0.possibleEcho != true && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var people: [String] = []
        var blocks: [(who: String, start: Double, text: String)] = []
        for s in visible {
            let who = Transcript.label(s.speaker, track: s.track, names: names)
            if !people.contains(who) { people.append(who) }
            if let last = blocks.last, last.who == who { blocks[blocks.count - 1].text += " " + s.text } else { blocks.append((who, s.start, s.text)) }
        }
        out += "- **Deltakere:** \(people.map(escape).joined(separator: ", "))\n"
        for b in blocks { out += "\n**\(escape(b.who))** (\(clock(b.start)))\n\n\(escape(b.text))\n" }
        return out
    }

    public static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for c in s.replacingOccurrences(of: "\n", with: " ") {
            if "\\`*_[]<>#".contains(c) { out.append("\\") }
            out.append(c)
        }
        // «1. » og «- » først på linjen ville blitt lister.
        if let r = out.range(of: #"^(\d+)([.)] )"#, options: .regularExpression) {
            out.insert("\\", at: out.index(r.upperBound, offsetBy: -2))
        } else if out.hasPrefix("- ") || out.hasPrefix("+ ") { out.insert("\\", at: out.startIndex) }
        return out
    }
}
