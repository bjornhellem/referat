import Foundation
import ReferatCore

/// Sletting av lyd fra møter som er ferdig transkribert. Tekst, talernavn og møteinfo beholdes.
public enum AudioRetention {
    /// Valgene i dager. Uten valg slettes ingenting.
    public static let choices = [7, 30, 90]

    /// Når lyden kan slettes. Fristen regnes fra siste transkribering, så et gammelt møte som nettopp er transkribert, ikke mister lyden med en gang.
    /// nil: lyden beholdes. Det gjelder også når ingen tale ble funnet, for da kan transkriberingen ha feilet.
    public static func deadline(_ info: SessionInfo, transcripts: [Transcript], days: Int) -> Date? {
        guard days > 0, info.state == .ready, info.audioDeletedAt == nil, info.keepAudio != true,
              transcripts.contains(where: { !$0.segments.isEmpty }), let last = transcripts.map(\.createdAt).max() else { return nil }
        return max(last, info.startedAt.addingTimeInterval(info.duration ?? 0)).addingTimeInterval(Double(days) * 86_400)
    }
}

extension RecordingStore {
    /// Møtene som har passert fristen. `except` er møter som er i bruk.
    public func expiredAudio(days: Int, now: Date = .now, except: Set<String> = []) -> [SessionInfo] {
        list().filter { info in
            !except.contains(info.id) && AudioRetention.deadline(info, transcripts: transcripts(for: info.id), days: days).map { $0 <= now } ?? false
        }
    }
}
