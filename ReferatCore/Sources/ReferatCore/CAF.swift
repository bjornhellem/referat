import Foundation

/// Mono 16-bit PCM i CAF. Data-chunken har størrelse -1 mens vi skriver, som CAF-formatet
/// tillater for siste chunk. Filen er derfor gyldig også om prosessen dør midt i opptaket.
public final class CAFWriter {
    static let headerSize = 68
    static let dataSizeOffset: UInt64 = 56

    private let handle: FileHandle
    public private(set) var frames: Int64 = 0

    public init(url: URL, sampleRate: Double) throws {
        try Self.header(sampleRate: sampleRate).write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    static func header(sampleRate: Double) -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: "caff".utf8); put(UInt16(1)); put(UInt16(0))
        d.append(contentsOf: "desc".utf8); put(Int64(32))
        put(sampleRate.bitPattern)
        d.append(contentsOf: "lpcm".utf8)
        put(UInt32(2))      // little endian heltall
        put(UInt32(2)); put(UInt32(1)); put(UInt32(1)); put(UInt32(16))
        d.append(contentsOf: "data".utf8); put(Int64(-1)); put(UInt32(0))
        return d
    }

    public func append(_ samples: UnsafeBufferPointer<Int16>) throws {
        guard samples.count > 0 else { return }
        try handle.write(contentsOf: Data(buffer: samples))
        frames += Int64(samples.count)
    }

    public func sync() throws { try handle.synchronize() }

    public func close() throws {
        try handle.seek(toOffset: Self.dataSizeOffset)
        try handle.write(contentsOf: withUnsafeBytes(of: (frames * 2 + 4).bigEndian) { Data($0) })
        try handle.synchronize()
        try handle.close()
    }
}

/// Minnekartlagt lesing av filer skrevet av `CAFWriter`. Lengden tas fra filstørrelsen,
/// så avbrutte filer leses helt ut.
public struct CAFReader {
    public let sampleRate: Double
    public let frames: Int
    private let data: Data

    public init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count >= CAFWriter.headerSize, data.prefix(4) == Data("caff".utf8) else {
            throw ReferatError("\(url.lastPathComponent) er ikke en gyldig lydfil")
        }
        let bits = data.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: 20, as: UInt64.self)) }
        sampleRate = Double(bitPattern: bits)
        guard sampleRate.isFinite, sampleRate > 0 else { throw ReferatError("Ugyldig samplingsrate") }
        frames = (data.count - CAFWriter.headerSize) / 2
    }

    public func withSamples<R>(_ body: (UnsafeBufferPointer<Int16>) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { raw in
            let p = UnsafeRawBufferPointer(rebasing: raw[CAFWriter.headerSize..<(CAFWriter.headerSize + frames * 2)])
            return try body(p.bindMemory(to: Int16.self))
        }
    }
}

public struct ReferatError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
