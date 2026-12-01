import Foundation

struct CoverageExtreme: Equatable, Sendable {
    let higher: Bool
    private(set) var first: Float
    private(set) var second: Float?

    init(_ value: Float, higher: Bool) {
        self.higher = higher
        first = value
    }

    private func beats(_ value: Float, _ other: Float) -> Bool {
        higher ? value > other : value < other
    }

    mutating func add(_ value: Float) {
        if beats(value, first) {
            second = first
            first = value
        } else if let current = second {
            if beats(value, current) { second = value }
        } else {
            second = value
        }
    }

    var robust: Float? { second }

    static func merged(_ a: CoverageExtreme?, _ b: CoverageExtreme) -> CoverageExtreme {
        guard var result = a else { return b }
        result.add(b.first)
        if let other = b.second { result.add(other) }
        return result
    }

    static func median(_ values: [Float]) -> Float? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
