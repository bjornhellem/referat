import CryptoKit
import Foundation
import ReferatCore

/// Eneste sted i Referat som bruker nettverk. Henter kun modellfiler; ingenting om brukeren sendes.
public struct ModelStore: Sendable {
    public let root: URL
    public init(root: URL = .applicationSupportDirectory.appending(path: "Referat/Modeller")) { self.root = root }

    public func folder(_ m: SpeechModel) -> URL { root.appending(path: m.id, directoryHint: .isDirectory) }
    /// Mappen flyttes på plass først når alle filer er kontrollert.
    public func isInstalled(_ m: SpeechModel) -> Bool { FileManager.default.fileExists(atPath: folder(m).path) }
    public func remove(_ m: SpeechModel) throws { try FileManager.default.removeItem(at: folder(m)) }

    struct RemoteFile: Decodable, Equatable {
        struct LFS: Decodable, Equatable { var sha256: String }
        var rfilename: String
        var size: Int64?
        var blobId: String?
        var lfs: LFS?
    }
    private struct Listing: Decodable { var siblings: [RemoteFile] }

    public var hasSupport: Bool { SpeechModel.support.allSatisfy(isInstalled) }

    public func downloadSupport(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let count = Double(SpeechModel.support.count)
        for (i, m) in SpeechModel.support.enumerated() { try await download(m) { progress((Double(i) + $0) / count) } }
    }

    public func download(_ model: SpeechModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        if !SpeechModel.support.contains(model) { try await downloadSupport() }
        guard !isInstalled(model) else { return }
        let part = root.appending(path: ".\(model.id).part", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": "model-downloader"]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var jobs: [(url: URL, file: RemoteFile, target: URL)] = []
        for s in model.sources {
            let base = "https://huggingface.co/"
            let (data, response) = try await session.data(from: URL(string: "\(base)api/models/\(s.repo)/revision/\(s.revision)?blobs=true")!)
            try Self.check(response)
            for f in Self.select(try JSONDecoder().decode(Listing.self, from: data).siblings, for: s) {
                jobs.append((URL(string: "\(base)\(s.repo)/resolve/\(s.revision)/\(f.rfilename)")!, f,
                             part.appending(path: s.folder + f.rfilename.dropFirst(s.prefix.count))))
            }
        }
        guard !jobs.isEmpty else { throw ReferatError("Fant ingen filer for \(model.name)") }
        let total = max(1, jobs.reduce(0) { $0 + ($1.file.size ?? 0) })
        var done: Int64 = 0
        for job in jobs {
            try Task.checkCancellation()
            // En fil som ble ferdig i et tidligere forsøk, brukes om igjen.
            if !((try? Self.verify(job.target, job.file)) ?? false) {
                let before = done
                let observer = ProgressObserver { progress(Double(before + $0) / Double(total)) }
                let (temp, response) = try await session.download(from: job.url, delegate: observer)
                try Self.check(response)
                guard try Self.verify(temp, job.file) else { throw ReferatError("Kontrollsummen stemmer ikke for \(job.file.rfilename)") }
                try FileManager.default.createDirectory(at: job.target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: job.target)
                try FileManager.default.moveItem(at: temp, to: job.target)
            }
            done += job.file.size ?? 0
            progress(Double(done) / Double(total))
        }
        try FileManager.default.moveItem(at: part, to: folder(model))
    }

    static func select(_ files: [RemoteFile], for s: SpeechModel.Source) -> [RemoteFile] {
        files.filter { f in
            guard f.rfilename.hasPrefix(s.prefix), !f.rfilename.split(separator: "/").contains("..") else { return false }
            return s.files.map { $0.contains(f.rfilename) } ?? true
        }
    }

    private static func check(_ r: URLResponse) throws {
        guard let code = (r as? HTTPURLResponse)?.statusCode, code == 200 else {
            throw ReferatError("Nedlastingen feilet (\((r as? HTTPURLResponse)?.statusCode ?? 0))")
        }
    }

    /// Store filer har SHA-256. Små filer har Gits blob-hash (SHA-1 over "blob <lengde>\0" og innholdet).
    static func verify(_ url: URL, _ f: RemoteFile) throws -> Bool {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        if let sha = f.lfs?.sha256 { return hex(SHA256.hash(data: data)) == sha }
        guard let blob = f.blobId else { return false }
        var h = Insecure.SHA1()
        h.update(data: Data("blob \(data.count)\0".utf8))
        h.update(data: data)
        return hex(h.finalize()) == blob
    }

    private static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
}

private final class ProgressObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Int64) -> Void
    private var observation: NSKeyValueObservation?
    private var last: Int64 = 0
    init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived) { [weak self] t, _ in
            guard let self, t.countOfBytesReceived > last + 4_000_000 else { return }
            last = t.countOfBytesReceived
            report(last)
        }
    }
}
