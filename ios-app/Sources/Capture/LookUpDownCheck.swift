import Foundation
import simd

struct LookUpDownCheck: Equatable {
    enum Side: String, Equatable {
        case ceiling
        case floor
    }

    static let ceilingDegrees = 30.0
    static let floorDegrees = 45.0
    static let holdSeconds = 1.5

    private(set) var ceilingSeconds = 0.0
    private(set) var floorSeconds = 0.0

    var ceilingDone: Bool { ceilingSeconds >= Self.holdSeconds }
    var floorDone: Bool { floorSeconds >= Self.holdSeconds }

    static func pitchDegrees(_ transform: simd_float4x4) -> Double {
        let forwardY = Double(-transform.columns.2.y)
        return asin(max(-1, min(1, forwardY))) * 180 / .pi
    }

    @discardableResult
    mutating func add(pitchDegrees: Double, seconds: Double) -> Side? {
        guard seconds > 0, pitchDegrees.isFinite else { return nil }
        if pitchDegrees >= Self.ceilingDegrees {
            let wasDone = ceilingDone
            ceilingSeconds += seconds
            return !wasDone && ceilingDone ? .ceiling : nil
        }
        if pitchDegrees <= -Self.floorDegrees {
            let wasDone = floorDone
            floorSeconds += seconds
            return !wasDone && floorDone ? .floor : nil
        }
        return nil
    }

    func prompt(wallsDone: Bool) -> Side? {
        guard wallsDone else { return nil }
        if !ceilingDone { return .ceiling }
        if !floorDone { return .floor }
        return nil
    }

    func logLine() -> String {
        String(format: "ceiling %@ (%.1f s past %.0f° up), floor %@ (%.1f s past %.0f° down)",
               ceilingDone ? "done" : "not done", ceilingSeconds, Self.ceilingDegrees,
               floorDone ? "done" : "not done", floorSeconds, Self.floorDegrees)
    }
}
