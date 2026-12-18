import Foundation
import simd

enum MeshCleanup {
    static let belowFloorM: Float = 0.1
    static let stairsReachM: Float = 0.3
    static let uprightNormalY: Float = 0.3
    static let outwardReachM: Float = 0.35
    static let outwardFacing: Float = 0.5
    static let pieceMinArea: Float = 0.3
    static let spurRounds = 6
    static let spurMinNeighbours = 2

    struct Removed: Equatable {
        var belowFloor = 0
        var outwardWall = 0
        var fragments = 0
        var spurs = 0

        var total: Int { belowFloor + outwardWall + fragments + spurs }
    }

    struct Room {
        let floorLevel: Float?
        let outlines: [[SIMD2<Float>]]
        let stairs: [MeshPlaneFill.Stairs]

        init(boxes: [LidarRoomBox]) {
            var levels: [Float] = []
            var outlines: [[SIMD2<Float>]] = []
            for box in boxes where box.kind == "floor" {
                guard let outline = MeshPlaneFill.outline(box), outline.count >= 3 else { continue }
                levels.append(MeshPlaneFill.median(outline.map { $0.y }))
                outlines.append(outline.map { SIMD2<Float>($0.x, $0.z) })
            }
            floorLevel = levels.min()
            self.outlines = outlines
            stairs = MeshPlaneFill.stairsFootprints(boxes)
        }

        func inStairs(_ point: SIMD3<Float>) -> Bool {
            stairs.contains { step in
                let rel = point - step.centre
                return abs(simd_dot(rel, step.xAxis)) <= step.width / 2 + stairsReachM && abs(simd_dot(rel, step.zAxis)) <= step.depth / 2 + stairsReachM
            }
        }

        func isOutwardWall(centre: SIMD3<Float>, normal: SIMD3<Float>) -> Bool {
            let flatNormal = SIMD2<Float>(normal.x, normal.z)
            let length = simd_length(flatNormal)
            guard length > 1e-9 else { return false }
            let facing = flatNormal / length
            let point = SIMD2<Float>(centre.x, centre.z)
            var best = Float.greatestFiniteMagnitude
            var outward = false
            for polygon in outlines {
                for index in polygon.indices {
                    let a = polygon[index]
                    let b = polygon[(index + 1) % polygon.count]
                    let size = simd_length(b - a)
                    guard size > 1e-6 else { continue }
                    let tangent = (b - a) / size
                    var inward = SIMD2<Float>(-tangent.y, tangent.x)
                    if !MeshPlaneFill.inside((a + b) / 2 + inward * 0.05, polygon) {
                        inward = -inward
                    }
                    let along = min(max(simd_dot(point - a, tangent), 0), size)
                    let distance = simd_length(point - (a + along * tangent))
                    if distance < best {
                        best = distance
                        outward = simd_dot(facing, inward) < -outwardFacing
                    }
                }
            }
            return best < outwardReachM && outward
        }
    }

    static func keep(_ part: MeshRawPart, kept: [Int], room: Room) -> (kept: [Int], removed: Removed) {
        var removed = Removed()
        guard !kept.isEmpty else { return (kept, removed) }
        let local = MeshHoleFill.floats(part.vertices)
        let faces = MeshHoleFill.uint32s(part.faces)
        let classes = part.classes.map { [UInt8]($0) }
        guard local.count >= part.vertexCount * 3, faces.count >= part.faceCount * 3 else { return (kept, removed) }
        var world: [SIMD3<Float>] = []
        world.reserveCapacity(part.vertexCount)
        for vertex in 0..<part.vertexCount {
            let moved = part.transform * SIMD4<Float>(local[vertex * 3], local[vertex * 3 + 1], local[vertex * 3 + 2], 1)
            world.append(SIMD3<Float>(moved.x, moved.y, moved.z))
        }
        var stage: [Int] = []
        stage.reserveCapacity(kept.count)
        for face in kept {
            let i0 = Int(faces[face * 3]), i1 = Int(faces[face * 3 + 1]), i2 = Int(faces[face * 3 + 2])
            guard i0 < world.count, i1 < world.count, i2 < world.count else { continue }
            let a = world[i0], b = world[i1], c = world[i2]
            let centre = (a + b + c) / 3
            if let level = room.floorLevel, centre.y < level - belowFloorM, !room.inStairs(centre) {
                removed.belowFloor += 1
                continue
            }
            let isWall = classes.map { face < $0.count && $0[face] == DepthMeshFusion.wallClass } ?? false
            if isWall {
                let cross = simd_cross(b - a, c - a)
                let length = simd_length(cross)
                if length > 1e-12 {
                    let normal = cross / length
                    if abs(normal.y) < uprightNormalY, room.isOutwardWall(centre: centre, normal: normal) {
                        removed.outwardWall += 1
                        continue
                    }
                }
            }
            stage.append(face)
        }
        let pieces = Set(pieceKeep(faces: faces, world: world, kept: stage))
        let unspurred = Set(spurKeep(faces: faces, kept: stage))
        let final = stage.filter { pieces.contains($0) && unspurred.contains($0) }
        removed.fragments = stage.count - pieces.count
        removed.spurs = stage.filter { pieces.contains($0) && !unspurred.contains($0) }.count
        return (final, removed)
    }

    static func spurKeep(faces: [UInt32], kept: [Int], rounds: Int = spurRounds, minimum: Int = spurMinNeighbours) -> [Int] {
        guard !kept.isEmpty else { return kept }
        var firstOnEdge: [UInt64: Int] = [:]
        var neighbours = [[Int]](repeating: [], count: kept.count)
        for (position, face) in kept.enumerated() {
            for corner in 0..<3 {
                let p = faces[face * 3 + corner]
                let q = faces[face * 3 + (corner + 1) % 3]
                let key = UInt64(min(p, q)) << 32 | UInt64(max(p, q))
                if let other = firstOnEdge[key] {
                    neighbours[position].append(other)
                    neighbours[other].append(position)
                } else {
                    firstOnEdge[key] = position
                }
            }
        }
        var alive = [Bool](repeating: true, count: kept.count)
        for _ in 0..<rounds {
            let thin = kept.indices.filter { position in
                alive[position] && neighbours[position].filter { alive[$0] }.count < minimum
            }
            if thin.isEmpty { break }
            for position in thin { alive[position] = false }
        }
        return kept.indices.filter { alive[$0] }.map { kept[$0] }
    }

    static func pieceKeep(faces: [UInt32], world: [SIMD3<Float>], kept: [Int], minimum: Float = pieceMinArea) -> [Int] {
        guard !kept.isEmpty else { return kept }
        var parent = Array(0..<kept.count)
        func root(_ node: Int) -> Int {
            var node = node
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        var edges: [UInt64: Int] = [:]
        edges.reserveCapacity(kept.count * 2)
        for (position, face) in kept.enumerated() {
            for corner in 0..<3 {
                let p = faces[face * 3 + corner]
                let q = faces[face * 3 + (corner + 1) % 3]
                let key = UInt64(min(p, q)) << 32 | UInt64(max(p, q))
                if let other = edges[key] {
                    let x = root(position), y = root(other)
                    if x != y { parent[x] = y }
                } else {
                    edges[key] = position
                }
            }
        }
        var area = [Float](repeating: 0, count: kept.count)
        for (position, face) in kept.enumerated() {
            let a = world[Int(faces[face * 3])], b = world[Int(faces[face * 3 + 1])], c = world[Int(faces[face * 3 + 2])]
            area[root(position)] += simd_length(simd_cross(b - a, c - a)) / 2
        }
        return kept.indices.filter { area[root($0)] >= minimum }.map { kept[$0] }
    }
}
