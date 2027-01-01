import Accelerate
import Foundation

/// Lager ett sammenhengende spor per kilde på felles tidslinje: 48 kHz mono, lik lengde.
/// Klokkedrift rettes ved resampling, og hull fylles med stillhet.
public enum AlignedRenderer {
    public static let outputRate = 48_000.0
    static let half = 16, phases = 1024

    public static func alignedName(_ track: Track) -> String { "\(track.rawValue)-aligned.caf" }

    /// Returnerer varigheten i sekunder.
    @discardableResult
    public static func render(directory: URL, tracks: [Track] = Track.allCases, progress: (Double) -> Void = { _ in }) throws -> Double {
        let events = try TimelineLog.read(directory.appendingPathComponent("timeline.jsonl"))
        guard let origin = events.filter({ $0.kind == .anchor }).compactMap(\.hostNs).min() else {
            throw ReferatError("Opptaket inneholder ingen lyd")
        }
        var readers: [String: CAFReader] = [:]
        for case let file? in Set(events.filter { $0.kind == .segment }.map(\.file)) {
            readers[file] = try? CAFReader(url: directory.appendingPathComponent(file))
        }
        let runs = Dictionary(uniqueKeysWithValues: tracks.map { t in
            (t, Run.build(events: events, track: t, originNs: origin) { readers[$0]?.frames ?? 0 })
        })
        let end = runs.values.joined().map(\.endTime).max() ?? 0
        let total = Int((end * outputRate).rounded(.up))
        guard total > 0 else { throw ReferatError("Opptaket inneholder ingen lyd") }

        for (index, track) in tracks.enumerated() {
            let final = directory.appendingPathComponent(alignedName(track))
            let temp = directory.appendingPathComponent(".\(track.rawValue)-aligned.tmp.caf")
            try? FileManager.default.removeItem(at: temp)
            let writer = try CAFWriter(url: temp, sampleRate: outputRate)
            try render(runs: runs[track]!, readers: readers, total: total, to: writer) {
                progress((Double(index) + $0) / Double(tracks.count))
            }
            try writer.close()
            _ = try FileManager.default.replaceItemAt(final, withItemAt: temp)
        }
        return Double(total) / outputRate
    }

    private static func render(runs: [Run], readers: [String: CAFReader], total: Int, to writer: CAFWriter,
                               progress: (Double) -> Void) throws {
        let block = 1 << 15
        let zeros = [Int16](repeating: 0, count: block)
        var cursor = 0
        func silence(until end: Int) throws {
            while cursor < end {
                let n = min(block, end - cursor)
                try zeros.withUnsafeBufferPointer { try writer.append(UnsafeBufferPointer(rebasing: $0[0..<n])) }
                cursor += n
            }
        }
        for (i, run) in runs.enumerated() {
            guard let reader = readers[run.file] else { continue }
            let next = i + 1 < runs.count ? max(0, Int((runs[i + 1].startTime * outputRate).rounded(.up))) : total
            try silence(until: min(total, max(0, Int((run.startTime * outputRate).rounded(.up)))))
            let end = min(total, next, Int((run.endTime * outputRate).rounded(.up)))
            let kernel = Kernel(cutoff: min(1, outputRate / run.nominalRate))
            while cursor < end {
                let n = min(block, end - cursor)
                try autoreleasepool {
                    let out = resample(run: run, reader: reader, from: cursor, count: n, kernel: kernel)
                    try out.withUnsafeBufferPointer { try writer.append($0) }
                }
                cursor += n
                progress(Double(cursor) / Double(total))
            }
        }
        try silence(until: total)
    }

    private struct Kernel {
        let table: [Float]
        init(cutoff: Double) {
            let taps = 2 * AlignedRenderer.half
            var t = [Float](repeating: 0, count: (AlignedRenderer.phases + 1) * taps)
            for p in 0...AlignedRenderer.phases {
                let frac = Double(p) / Double(AlignedRenderer.phases)
                var row = [Double](repeating: 0, count: taps)
                for k in 0..<taps {
                    let x = Double(k - AlignedRenderer.half + 1) - frac
                    let s = x == 0 ? 1 : sin(.pi * x * cutoff) / (.pi * x * cutoff)
                    let w = x / Double(AlignedRenderer.half)
                    let window = abs(w) >= 1 ? 0 : 0.42 + 0.5 * cos(.pi * w) + 0.08 * cos(2 * .pi * w)
                    row[k] = s * window
                }
                let sum = row.reduce(0, +)
                for k in 0..<taps { t[p * taps + k] = Float(row[k] / sum) }
            }
            table = t
        }
    }

    private static func resample(run: Run, reader: CAFReader, from start: Int, count: Int, kernel: Kernel) -> [Int16] {
        let positions = (0..<count).map { run.frame(atTime: Double(start + $0) / outputRate) }
        let taps = 2 * half
        let base = Int(positions[0].rounded(.down)) - half
        let length = Int(positions[count - 1].rounded(.down)) + half + 2 - base
        var source = [Float](repeating: 0, count: length)
        let lo = max(base, run.startFrame), hi = min(base + length, run.endFrame, reader.frames)
        if hi > lo {
            reader.withSamples { s in
                source.withUnsafeMutableBufferPointer { d in
                    vDSP_vflt16(s.baseAddress! + lo, 1, d.baseAddress! + (lo - base), 1, vDSP_Length(hi - lo))
                }
            }
        }
        var out = [Float](repeating: 0, count: count)
        source.withUnsafeBufferPointer { s in
            kernel.table.withUnsafeBufferPointer { t in
                for i in 0..<count {
                    let whole = positions[i].rounded(.down)
                    let phase = Int(((positions[i] - whole) * Double(phases)).rounded())
                    vDSP_dotpr(s.baseAddress! + (Int(whole) - half + 1 - base), 1,
                               t.baseAddress! + phase * taps, 1, &out[i], vDSP_Length(taps))
                }
            }
        }
        return out.map { Int16(max(-32768, min(32767, $0.rounded()))) }
    }
}
