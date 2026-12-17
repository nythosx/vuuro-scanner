import Foundation

struct FloorChangeCheck: Equatable {
    enum Direction: String, Equatable {
        case up
        case down
    }

    static let upAboveFloorM: Float = 3.0
    static let downBelowFloorM: Float = -0.7
    static let holdSeconds = 3.0

    private(set) var direction: Direction?
    private(set) var heldSeconds = 0.0
    private(set) var asked = false

    static func floorLevel(cornerHeights: [Float]) -> Float? {
        let heights = cornerHeights.filter { $0.isFinite }.sorted()
        guard !heights.isEmpty else { return nil }
        return heights[heights.count / 2]
    }

    mutating func add(cameraY: Float, floorLevel: Float?, seconds: Double) -> Direction? {
        guard !asked, seconds > 0, cameraY.isFinite, let floorLevel, floorLevel.isFinite else {
            reset()
            return nil
        }
        let above = cameraY - floorLevel
        let now: Direction? = above > Self.upAboveFloorM ? .up : (above < Self.downBelowFloorM ? .down : nil)
        guard let now else {
            reset()
            return nil
        }
        if now != direction {
            direction = now
            heldSeconds = 0
        }
        heldSeconds += seconds
        guard heldSeconds >= Self.holdSeconds else { return nil }
        asked = true
        return now
    }

    private mutating func reset() {
        direction = nil
        heldSeconds = 0
    }
}
