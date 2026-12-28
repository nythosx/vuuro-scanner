import Foundation

enum MeshFloorLevel {
    static let binM: Float = 0.02
    static let peakShare: Float = 0.3
    static let bandM: Float = 0.04
    static let minFaces = 30

    static func dominant(heights: [Float], areas: [Float]) -> Float? {
        guard heights.count == areas.count else { return nil }
        var kept: [(height: Float, area: Float)] = []
        kept.reserveCapacity(heights.count)
        for (height, area) in zip(heights, areas) where height.isFinite && area.isFinite && area > 0 {
            kept.append((height, area))
        }
        guard kept.count >= minFaces else { return nil }
        var lowest = kept[0].height
        var highest = kept[0].height
        for item in kept {
            lowest = min(lowest, item.height)
            highest = max(highest, item.height)
        }
        let bins = min(Int(((highest - lowest) / binM).rounded(.down)) + 1, 100_000)
        var totals = [Float](repeating: 0, count: bins)
        for item in kept {
            totals[min(Int((item.height - lowest) / binM), bins - 1)] += item.area
        }
        guard let peak = totals.max(), peak > 0, let first = totals.firstIndex(where: { $0 >= peak * peakShare }) else { return nil }
        let centre = lowest + (Float(first) + 0.5) * binM
        var sum: Float = 0
        var total: Float = 0
        for item in kept where abs(item.height - centre) <= bandM {
            sum += item.height * item.area
            total += item.area
        }
        return total > 0 ? sum / total : nil
    }
}
