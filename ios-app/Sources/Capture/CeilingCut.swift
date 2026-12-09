import Foundation

enum CeilingCut {
    static let highMarginM: Float = 0.15
    static let beyondMarginM: Float = 0.02
    static let beyondCutMarginM: Float = 0.15
    static let roofFallbackMarginM: Float = 0.5
    static let smoothRounds = 90
    static let lambda: Float = 0.5
    static let mu: Float = -0.53
    static let maxMoveM: Float = 0.4
    static let minHeightM: Float = 0.5

    struct Report: Equatable {
        var facesCut = 0
        var pointsSmoothed = 0
    }

    private static func point(_ world: [Float], _ index: UInt32) -> SIMD3<Float> {
        let at = Int(index) * 3
        return SIMD3<Float>(world[at], world[at + 1], world[at + 2])
    }

    private static func above(_ corner: SIMD3<Float>, _ levels: CeilingLine.Levels) -> Bool {
        guard let top = levels.height(x: corner.x, y: corner.y, z: corner.z) else { return false }
        return corner.y > top + beyondMarginM
    }

    static func aboveCeiling(world: [Float], triangles: [UInt32], alive: [Bool], levels: CeilingLine.Levels) -> [Bool] {
        let count = triangles.count / 3
        var remove = [Bool](repeating: false, count: count)
        for face in 0..<count where alive[face] {
            let a = point(world, triangles[face * 3])
            let b = point(world, triangles[face * 3 + 1])
            let c = point(world, triangles[face * 3 + 2])
            let ab = b - a
            let ac = c - a
            let cross = SIMD3<Float>(ab.y * ac.z - ab.z * ac.y, ab.z * ac.x - ab.x * ac.z, ab.x * ac.y - ab.y * ac.x)
            let length = max((cross.x * cross.x + cross.y * cross.y + cross.z * cross.z).squareRoot(), 1e-12)
            let flat = abs(cross.y / length) >= CeilingLine.wallNormalY
            let centre = (a + b + c) / 3
            if flat, let top = levels.height(x: centre.x, y: centre.y, z: centre.z), centre.y > top - highMarginM {
                remove[face] = true
                continue
            }
            remove[face] = above(a, levels) && above(b, levels) && above(c, levels)
        }
        return remove
    }

    static func roofTop(_ levels: CeilingLine.Levels) -> Float? {
        guard let last = levels.fields.last, let field = last else { return nil }
        return field.heights.lazy.filter { !$0.isNaN }.max()
    }

    static func beyondCeiling(world: [Float], triangles: [UInt32], alive: [Bool], levels: CeilingLine.Levels) -> [Bool] {
        let count = triangles.count / 3
        var remove = [Bool](repeating: false, count: count)
        let roof = roofTop(levels)
        let topStorey = levels.fields.count - 1
        for face in 0..<count where alive[face] {
            var all = true
            for corner in 0..<3 {
                let p = point(world, triangles[face * 3 + corner])
                let limit: Float
                if let top = levels.height(x: p.x, y: p.y, z: p.z) {
                    limit = top + beyondCutMarginM
                } else if let roof, levels.storey(y: p.y) == topStorey {
                    limit = roof + roofFallbackMarginM
                } else {
                    all = false
                    break
                }
                guard p.y > limit else {
                    all = false
                    break
                }
            }
            remove[face] = all
        }
        return remove
    }

    static func movable(y: Float, levels: CeilingLine.Levels?) -> Bool {
        guard let levels, !levels.floors.isEmpty else { return true }
        let index = levels.storey(y: y)
        guard levels.floors.indices.contains(index) else { return true }
        return y > levels.floors[index] + minHeightM
    }

    static func smoothBorder(world: inout [Float], triangles: [UInt32], alive: [Bool], levels: CeilingLine.Levels?) -> Int {
        let vertexCount = world.count / 3
        var edgeKeys: [UInt64] = []
        edgeKeys.reserveCapacity(triangles.count)
        for face in 0..<(triangles.count / 3) where alive[face] {
            let a = triangles[face * 3]
            let b = triangles[face * 3 + 1]
            let c = triangles[face * 3 + 2]
            edgeKeys.append(UInt64(min(a, b)) << 32 | UInt64(max(a, b)))
            edgeKeys.append(UInt64(min(b, c)) << 32 | UInt64(max(b, c)))
            edgeKeys.append(UInt64(min(c, a)) << 32 | UInt64(max(c, a)))
        }
        var border: [(Int, Int)] = []
        var degree = [Int](repeating: 0, count: vertexCount)
        for key in CeilingLine.singleEdges(&edgeKeys) {
            let a = Int(key >> 32)
            let b = Int(key & 0xFFFF_FFFF)
            border.append((a, b))
            degree[a] += 1
            degree[b] += 1
        }
        edgeKeys = []
        guard !border.isEmpty else { return 0 }
        var moving = [Bool](repeating: false, count: vertexCount)
        for vertex in 0..<vertexCount where degree[vertex] >= 2 {
            moving[vertex] = movable(y: world[vertex * 3 + 1], levels: levels)
        }
        let usable = border.filter { moving[$0.0] || moving[$0.1] }
        let movers = (0..<vertexCount).filter { moving[$0] }
        guard !usable.isEmpty, !movers.isEmpty else { return 0 }
        let original = world
        var smoothed = world
        var total = [Float](repeating: 0, count: vertexCount * 3)
        var count = [Float](repeating: 0, count: vertexCount)
        for (a, b) in usable {
            count[a] += 1
            count[b] += 1
        }
        for step in 0..<(smoothRounds * 2) {
            let factor = step % 2 == 0 ? lambda : mu
            for vertex in movers {
                total[vertex * 3] = 0
                total[vertex * 3 + 1] = 0
                total[vertex * 3 + 2] = 0
            }
            for (a, b) in usable {
                if moving[a] {
                    total[a * 3] += smoothed[b * 3]
                    total[a * 3 + 1] += smoothed[b * 3 + 1]
                    total[a * 3 + 2] += smoothed[b * 3 + 2]
                }
                if moving[b] {
                    total[b * 3] += smoothed[a * 3]
                    total[b * 3 + 1] += smoothed[a * 3 + 1]
                    total[b * 3 + 2] += smoothed[a * 3 + 2]
                }
            }
            for vertex in movers {
                let share = max(count[vertex], 1)
                var offset = SIMD3<Float>(repeating: 0)
                for axis in 0..<3 {
                    let at = vertex * 3 + axis
                    smoothed[at] += factor * (total[at] / share - smoothed[at])
                    offset[axis] = smoothed[at] - original[at]
                }
                let length = (offset.x * offset.x + offset.y * offset.y + offset.z * offset.z).squareRoot()
                if length > maxMoveM {
                    let scale = maxMoveM / length
                    for axis in 0..<3 {
                        smoothed[vertex * 3 + axis] = original[vertex * 3 + axis] + offset[axis] * scale
                    }
                }
            }
        }
        world = smoothed
        return movers.count
    }
}
