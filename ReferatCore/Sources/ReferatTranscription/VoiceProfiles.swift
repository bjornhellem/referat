import CryptoKit
import Foundation
import ReferatCore
import Security

/// Stemmen til én taler i ett møte. Finnes bare i minnet til den lagres i en profil.
public struct Voice: Sendable {
    /// Normalisert til lengde 1.
    public var vector: [Float]
    /// Tale avtrykket bygger på.
    public var seconds: Double

    /// Hvor like delene er hverandre, 0…1. Lav verdi tyder på at to personer er blandet sammen.
    public var consistency: Double

    /// Målt på AMI-møter: avtrykkene der under 60 % av talen kom fra én person, lå under 0,8.
    static let minConsistency = 0.8
    public var isMixed: Bool { consistency < Self.minConsistency }
    /// For lite tale til å sammenligne eller lagre.
    public var isTooShort: Bool { seconds < VoiceMatcher.minSeconds }

    public init(vector: [Float], seconds: Double, consistency: Double = 1) {
        self.vector = vector; self.seconds = seconds; self.consistency = consistency
    }
    static let empty = Voice(vector: [], seconds: 0)

    /// Snittet av avtrykkene, uten dem som skiller seg ut. De er ofte overlapp eller feil taler.
    init?(spans: [(vector: [Float], seconds: Double)]) {
        let unit = spans.compactMap { s in Self.normalized(s.vector).map { ($0, s.seconds) } }
        func mean(_ v: [([Float], Double)]) -> [Float]? {
            guard let n = v.first?.0.count else { return nil }
            var sum = [Float](repeating: 0, count: n)
            for (x, w) in v where x.count == n { for i in 0..<n { sum[i] += x[i] * Float(w) } }
            return Self.normalized(sum)
        }
        guard let first = mean(unit) else { return nil }
        let kept = unit.filter { Self.similarity($0.0, first) >= 0.5 }
        guard let vector = mean(kept) else { return nil }
        let total = unit.reduce(0) { $0 + $1.1 }
        self.init(vector: vector, seconds: kept.reduce(0) { $0 + $1.1 },
                  consistency: unit.reduce(0) { $0 + $1.1 * Self.similarity($1.0, first) } / total)
    }

    static func normalized(_ v: [Float]) -> [Float]? {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return n.isFinite && n > 0 ? v.map { $0 / n } : nil
    }

    static func similarity(_ a: [Float], _ b: [Float]) -> Double {
        a.count == b.count ? Double(zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }) : -1
    }
}

/// Samtykket personen har gitt. Kreves for å opprette en profil.
public struct VoiceConsent: Codable, Equatable, Sendable {
    public var date: Date
    /// For eksempel «muntlig i møtet 3. mars».
    public var note: String
    public init(date: Date = .now, note: String) { self.date = date; self.note = note }
}

public struct VoiceProfile: Codable, Equatable, Identifiable, Sendable {
    public struct Print: Codable, Equatable, Sendable {
        public var sessionID: String
        public var date: Date
        public var seconds: Double
        /// Avtrykk fra ulike modeller kan ikke sammenlignes.
        var model: String
        var vector: [Float]
    }
    public let id: UUID
    public var name: String
    public let consent: VoiceConsent
    /// Høyst ett avtrykk per møte.
    public internal(set) var prints: [Print] = []
}

/// Resultatet for én taler. Et navn finnes bare når treffet er over terskelen.
public enum VoiceMatch: Equatable, Sendable {
    case suggestion(profile: UUID, name: String, score: Double)
    case unsure
    case tooLittleSpeech
}

public enum VoiceMatcher {
    /// Målt på AMI-møter med 15 profiler: ingen feil navn ved 0,5–0,7. Kjente talere med nok tale ble foreslått i
    /// 18 av 23 tilfeller med lik lyd og 14 av 24 med hardt komprimert lyd. Resten ble «usikker».
    public static let defaultThreshold = 0.6
    public static let thresholds = 0.4...0.9
    /// Nest beste person må ligge minst så langt bak.
    static let margin = 0.1
    public static let minSeconds = 10.0

    /// Likheten med personen: snittet av de to beste avtrykkene, så ett dårlig avtrykk ikke avgjør alene.
    static func score(_ v: Voice, _ p: VoiceProfile) -> Double? {
        let s = p.prints.filter { $0.model == SpeakerSeparator.voiceModel }.map { Voice.similarity(v.vector, $0.vector) }.sorted(by: >).prefix(2)
        return s.isEmpty ? nil : s.reduce(0, +) / Double(s.count)
    }

    /// Likheten med én bestemt profil, for å advare før brukeren bekrefter.
    public static func similarity(_ v: Voice, to p: VoiceProfile) -> Double? { score(v, p) }

    /// `taken`: personer brukeren allerede har bekreftet som andre talere i møtet.
    public static func match(_ voices: [String: Voice], profiles: [VoiceProfile], threshold: Double, taken: Set<UUID> = []) -> [String: VoiceMatch] {
        let known = profiles.filter { !$0.prints.isEmpty }
        guard !known.isEmpty else { return [:] }
        var out = voices.mapValues { v -> VoiceMatch in
            guard !v.isTooShort else { return .tooLittleSpeech }
            guard !v.isMixed else { return .unsure }
            let ranked = known.compactMap { p in score(v, p).map { (p, $0) } }.sorted { $0.1 > $1.1 }
            guard let best = ranked.first, best.1 >= threshold, !taken.contains(best.0.id),
                  ranked.count < 2 || best.1 - ranked[1].1 >= margin else { return .unsure }
            return .suggestion(profile: best.0.id, name: best.0.name, score: best.1)
        }
        // To talere kan ikke være samme person. Er begge like, vet vi ikke hvem som er riktig.
        for p in known {
            let same = out.compactMap { s, m -> (String, Double)? in
                if case .suggestion(p.id, _, let score) = m { (s, score) } else { nil }
            }.sorted { $0.1 > $1.1 }
            guard same.count > 1 else { continue }
            let clear = same[0].1 - same[1].1 >= margin
            for (s, _) in same.dropFirst(clear ? 1 : 0) { out[s] = .unsure }
        }
        return out
    }
}

/// Nøklene til profilfilen.
public protocol KeyVault: Sendable {
    func key(_ id: String) throws -> SymmetricKey?
    func store(_ key: SymmetricKey, id: String) throws
    func delete(_ id: String) throws
}

public struct Keychain: KeyVault {
    let service: String
    public init(service: String = "no.hellem.referat.stemmeprofiler") { self.service = service }

    private func query(_ id: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id]
    }
    private func check(_ s: OSStatus) throws {
        guard s == errSecSuccess else {
            throw ReferatError("Nøkkelringen svarte: \(SecCopyErrorMessageString(s, nil) as String? ?? "feil \(s)")")
        }
    }
    public func key(_ id: String) throws -> SymmetricKey? {
        var q = query(id); q[kSecReturnData] = true
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        try check(s)
        return (out as? Data).map { SymmetricKey(data: $0) }
    }
    public func store(_ key: SymmetricKey, id: String) throws {
        var q = query(id)
        q[kSecValueData] = key.withUnsafeBytes { Data($0) }
        q[kSecAttrLabel] = "Referat stemmeprofiler"
        q[kSecAttrSynchronizable] = false
        try check(SecItemAdd(q as CFDictionary, nil))
    }
    public func delete(_ id: String) throws {
        let s = SecItemDelete(query(id) as CFDictionary)
        if s != errSecItemNotFound { try check(s) }
    }
}

/// Lagrer profilene i én kryptert fil. Profiler kan bare opprettes med samtykke.
/// Når noe slettes, får filen ny nøkkel og den gamle destrueres, så eldre kopier av filen ikke kan leses.
public final class VoiceProfileStore: @unchecked Sendable {
    private struct File: Codable { var version = 1; var keyID: String; var sealed: Data }
    private let url: URL
    private let vault: any KeyVault
    private let lock = NSLock()

    public init(url: URL = .applicationSupportDirectory.appending(path: "Referat/Stemmer/profiler.json"), vault: any KeyVault = Keychain()) {
        self.url = url; self.vault = vault
    }

    public func all() throws -> [VoiceProfile] { try lock.withLock { try read()?.profiles ?? [] } }

    /// Oppretter en profil med første avtrykk. Samtykket er påkrevd.
    @discardableResult
    public func create(name: String, consent: VoiceConsent, voice: Voice, sessionID: String) throws -> VoiceProfile {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ReferatError("Profilen må ha et navn") }
        var p = VoiceProfile(id: UUID(), name: name, consent: consent)
        p.prints = [try Self.print(voice, sessionID)]
        return try lock.withLock {
            var all = try read()?.profiles ?? []
            all.append(p)
            try write(all)
            return p
        }
    }

    /// Legger til møtets avtrykk etter at brukeren har bekreftet hvem det er. Erstatter et tidligere fra samme møte.
    public func confirm(_ id: UUID, voice: Voice, sessionID: String) throws {
        let new = try Self.print(voice, sessionID)
        try change(id) { p in
            p.prints.removeAll { $0.sessionID == sessionID }
            p.prints.append(new)
        }
    }

    public func rename(_ id: UUID, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try change(id) { $0.name = name }
    }

    public func removePrint(_ id: UUID, sessionID: String) throws {
        try lock.withLock {
            var all = try read()?.profiles ?? []
            guard let i = all.firstIndex(where: { $0.id == id }), all[i].prints.contains(where: { $0.sessionID == sessionID }) else { return }
            all[i].prints.removeAll { $0.sessionID == sessionID }
            try write(all, newKey: true)
        }
    }

    /// Fjerner personen, samtykket og alle avtrykk.
    public func delete(_ id: UUID) throws {
        try lock.withLock {
            let all = try read()?.profiles ?? []
            guard all.contains(where: { $0.id == id }) else { return }
            let left = all.filter { $0.id != id }
            if left.isEmpty { try wipe() } else { try write(left, newKey: true) }
        }
    }

    /// Virker også når filen ikke kan leses.
    public func deleteAll() throws { try lock.withLock { try wipe() } }

    /// Et blandet avtrykk kan inneholde stemmen til en som ikke har samtykket, og avvises her.
    private static func print(_ v: Voice, _ session: String) throws -> VoiceProfile.Print {
        guard !v.isTooShort else { throw ReferatError("Det er for lite tale til å lagre stemmen. Det trengs minst \(Int(VoiceMatcher.minSeconds)) sekunder.") }
        guard !v.isMixed else { throw ReferatError("Taleren ser ut til å være flere personer blandet sammen. Velg antall under «Andre talere» og transkriber på nytt.") }
        return .init(sessionID: session, date: .now, seconds: v.seconds, model: SpeakerSeparator.voiceModel, vector: v.vector)
    }

    private func change(_ id: UUID, _ body: (inout VoiceProfile) -> Void) throws {
        try lock.withLock {
            var all = try read()?.profiles ?? []
            guard let i = all.firstIndex(where: { $0.id == id }) else { throw ReferatError("Profilen finnes ikke lenger") }
            body(&all[i])
            try write(all)
        }
    }

    private func file() throws -> File? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
    }

    /// Kaster når filen finnes, men ikke kan låses opp. Da skal den aldri overskrives med en tom liste.
    private func read() throws -> (keyID: String, key: SymmetricKey, profiles: [VoiceProfile])? {
        guard let f = try file() else { return nil }
        guard let key = try vault.key(f.keyID) else {
            throw ReferatError("Nøkkelen til stemmeprofilene mangler i nøkkelringen. Profilene kan ikke leses.")
        }
        guard let box = try? AES.GCM.SealedBox(combined: f.sealed), let plain = try? AES.GCM.open(box, using: key, authenticating: Data(f.keyID.utf8)) else {
            throw ReferatError("Stemmeprofilene kan ikke låses opp. Filen er skadet.")
        }
        return (f.keyID, key, try JSONDecoder().decode([VoiceProfile].self, from: plain))
    }

    private func write(_ profiles: [VoiceProfile], newKey: Bool = false) throws {
        let old = try read()
        let id: String, key: SymmetricKey
        if let old, !newKey { (id, key) = (old.keyID, old.key) } else {
            (id, key) = (UUID().uuidString, SymmetricKey(size: .bits256))
            try vault.store(key, id: id)
        }
        do {
            let sealed = try AES.GCM.seal(JSONEncoder().encode(profiles), using: key, authenticating: Data(id.utf8)).combined!
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(File(keyID: id, sealed: sealed)).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Peker filen fortsatt på den gamle nøkkelen, er den nye ubrukt.
            if id != old?.keyID, (try? file())?.keyID != id { try? vault.delete(id) }
            throw error
        }
        if let old, old.keyID != id { try vault.delete(old.keyID) }
    }

    private func wipe() throws {
        if let f = try? file() { try vault.delete(f.keyID) }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
