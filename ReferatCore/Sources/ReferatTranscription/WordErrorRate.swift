import Foundation

/// Ordfeilrate uten hensyn til store bokstaver og tegnsetting.
public struct WordErrorRate: Sendable {
    public private(set) var errors = 0
    public private(set) var words = 0
    public init() {}
    public var rate: Double { words == 0 ? 0 : Double(errors) / Double(words) }

    static func normalize(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    public mutating func add(reference: String, hypothesis: String) {
        let r = Self.normalize(reference), h = Self.normalize(hypothesis)
        var row = Array(0...h.count)
        for i in 0..<r.count {
            var diagonal = row[0]
            row[0] = i + 1
            for j in 0..<h.count {
                let cost = min(diagonal + (r[i] == h[j] ? 0 : 1), row[j] + 1, row[j + 1] + 1)
                diagonal = row[j + 1]
                row[j + 1] = cost
            }
        }
        errors += row[h.count]
        words += r.count
    }
}
