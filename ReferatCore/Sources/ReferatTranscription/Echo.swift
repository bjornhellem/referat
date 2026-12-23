import Accelerate
import FluidAudio
import Foundation
import ReferatCore

/// Avgjør om de andres stemmer høres i mikrofonen. Med hodetelefoner er svaret nei,
/// og da rører vi ikke mikrofonsporet.
public enum EchoDetector {
    public struct Echo: Equatable, Sendable {
        /// Sekunder fra appsporet til mikrofonen.
        public var delay: Double
        /// Andel av vinduene med applyd der ekkoet er tydelig.
        public var strength: Double
    }

    static let hop = 160            // 10 ms
    static let window = 300         // 3 s
    static let lags = -10...60      // −100 til 600 ms

    /// Sammenligner lydstyrken over tid i de to sporene. Klang og høyttalerfarge påvirker den lite.
    public static func detect(mic: [Float], reference: [Float]) -> Echo? {
        let m = envelope(mic), r = envelope(reference)
        let count = min(m.count, r.count)
        guard count > window + lags.upperBound - lags.lowerBound, let loudest = r.max() else { return nil }
        // Bare vinduer der appen snakker minst en tredel av tiden og lyden varierer.
        var windows: [Int] = []
        for start in stride(from: -lags.lowerBound, to: count - window - lags.upperBound, by: window) {
            let active = r[start..<(start + window)].reduce(0) { $0 + ($1 > loudest - 4 ? 1 : 0) }
            if active > window / 3 { windows.append(start) }
        }
        guard windows.count >= 2 else { return nil }
        // Høyst 300 vinduer jevnt fordelt, så lange møter ikke tar lengre tid.
        let picked = stride(from: 0, to: windows.count, by: max(1, windows.count / 300)).map { windows[$0] }
        var best = (lag: 0, share: 0.0, mean: -1.0)
        for lag in lags {
            let c = picked.map { correlation(r, $0, m, $0 + lag, window) }
            let share = Double(c.filter { $0 > 0.6 }.count) / Double(c.count), mean = c.reduce(0, +) / Double(c.count)
            if (share, mean) > (best.share, best.mean) { best = (lag, share, mean) }
        }
        return best.share >= 0.15 ? Echo(delay: Double(best.lag * hop) / 16_000, strength: best.share) : nil
    }

    /// Log10 av energien per 10 ms, med et gulv så stillhet ikke dominerer.
    private static func envelope(_ x: [Float]) -> [Double] {
        x.withUnsafeBufferPointer { p in
            (0..<(x.count / hop)).map { i in
                var e: Float = 0
                vDSP_measqv(p.baseAddress! + i * hop, 1, &e, vDSP_Length(hop))
                return log10(Double(e) + 1e-8)
            }
        }
    }

    private static func correlation(_ a: [Double], _ i: Int, _ b: [Double], _ j: Int, _ n: Int) -> Double {
        var ma = 0.0, mb = 0.0
        for k in 0..<n { ma += a[i + k]; mb += b[j + k] }
        ma /= Double(n); mb /= Double(n)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for k in 0..<n { let x = a[i + k] - ma, y = b[j + k] - mb; ab += x * y; aa += x * x; bb += y * y }
        return aa * bb > 0 ? ab / (aa * bb).squareRoot() : 0
    }
}

/// Fjerner de andres stemmer fra mikrofonsporet med LocalVQE.
public struct EchoCanceller {
    private let manager: LocalVqeManager

    public init(models: ModelStore) throws {
        guard models.isInstalled(.echo) else { throw ReferatError("Ekkofjerning er ikke lastet ned") }
        ModelHub.offlineMode = true
        manager = try LocalVqeManager(modelDirectory: models.folder(.echo))
    }

    /// Modellen forventer at referansen kommer litt før ekkoet, så appsporet flyttes til 30 ms foran.
    public func process(mic: [Float], reference: [Float], delay: Double, progress: (Double) -> Void = { _ in }) async throws -> [Float] {
        let shift = Int((delay - 0.03) * 16_000)
        let stream = try await manager.makeStream()
        var out: [Float] = []
        out.reserveCapacity(mic.count)
        let block = 16_000 * 10
        for start in stride(from: 0, to: mic.count, by: block) {
            try Task.checkCancellation()
            let end = min(mic.count, start + block)
            let ref = (start..<end).map { let i = $0 - shift; return i >= 0 && i < reference.count ? reference[i] : 0 }
            out += try await stream.enhance(mic: Array(mic[start..<end]), reference: ref)
            progress(Double(end) / Double(mic.count))
        }
        out += try await stream.flush()
        return out
    }
}
