import Foundation
import simd

enum MeshCleanup {
    static let belowFloorM: Float = 0.1
    static let stairsReachM: Float = 0.3
    static let uprightNormalY: Float = 0.3
    static let outwardReachM: Float = 0.35
    static let outwardFacing: Float = 0.5
    static let pieceMinArea: Float = 0.3
    static let fusedPieceMinArea: Float = 0.05
    static let outsideMarginM: Float = 0.15
    static let outsideReachM: Float = 1.0
    static let openingSideM: Float = 0.3
    static let openRings = 2
    static let spurRounds = 6
    static let spurMinNeighbours = 2
    static let flatNormalY: Float = 0.8
    static let snapReachM: Float = 0.03
    static let snapSearchM: Float = 0.06
    static let snapMarginM: Float = 0.05
    static let snapStairsReachM: Float = 0.1
    static let snapMinPoints = 30
    static let wallSnapReachM: Float = 0.04
    static let wallSnapSearchM: Float = 0.08
    static let wallSnapFacing: Float = 0.9
    static let wallSnapEndM: Float = 0.1
    static let wallSnapMinPoints = 50
    static let topObjects: Set<String> = ["table", "storage", "refrigerator", "oven", "stove", "dishwasher", "washerDryer"]
    static let edgeRounds = 6
    static let edgeStep: Float = 0.5
    static let edgeMaxMoveM: Float = 0.03

    enum Region {
        case outline([SIMD2<Float>])
        case box(centre: SIMD3<Float>, xAxis: SIMD3<Float>, zAxis: SIMD3<Float>, halfWidth: Float, halfDepth: Float)
    }

    struct FlatPlane {
        let height: Float
        let region: Region
    }

    struct Removed: Equatable {
        var belowFloor = 0
        var outwardWall = 0
        var fragments = 0
        var spurs = 0
        var outsideRoom = 0
        var bridged = 0

        var total: Int { belowFloor + outwardWall + fragments + spurs + outsideRoom + bridged }
    }

    struct Opening {
        let centre: SIMD3<Float>
        let xAxis: SIMD3<Float>
        let zAxis: SIMD3<Float>
        let halfWidth: Float
        let halfDepth: Float

        func contains(_ point: SIMD3<Float>) -> Bool {
            let rel = point - centre
            return abs(simd_dot(rel, xAxis)) <= halfWidth && abs(simd_dot(rel, zAxis)) <= halfDepth
        }
    }

    struct Room {
        let floorLevel: Float?
        let outlines: [[SIMD2<Float>]]
        let stairs: [MeshPlaneFill.Stairs]
        let openings: [Opening]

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
            openings = boxes.compactMap { box -> Opening? in
                guard box.kind == "door" || box.kind == "window", box.transform.count == 16, box.dimensions.count >= 3, box.transform.allSatisfy({ $0.isFinite }) else { return nil }
                let t = box.transform
                return Opening(centre: SIMD3<Float>(t[12], t[13], t[14]), xAxis: SIMD3<Float>(t[0], t[1], t[2]), zAxis: SIMD3<Float>(t[8], t[9], t[10]), halfWidth: max(0, box.dimensions[0]) / 2 + openingSideM, halfDepth: max(0, box.dimensions[2]) / 2 + outsideReachM)
            }
        }

        func isOutside(_ point: SIMD3<Float>) -> Bool {
            guard !outlines.isEmpty else { return false }
            let flat = SIMD2<Float>(point.x, point.z)
            var best = Float.greatestFiniteMagnitude
            for polygon in outlines {
                if MeshPlaneFill.inside(flat, polygon) { return false }
                for index in polygon.indices {
                    let a = polygon[index]
                    let b = polygon[(index + 1) % polygon.count]
                    let edge = b - a
                    let size = simd_length_squared(edge)
                    let along = size > 1e-12 ? min(max(simd_dot(flat - a, edge) / size, 0), 1) : 0
                    best = min(best, simd_length(flat - (a + along * edge)))
                }
            }
            guard best > outsideMarginM, best < outsideReachM else { return false }
            return !inStairs(point) && !openings.contains { $0.contains(point) }
        }

        func inStairs(_ point: SIMD3<Float>, reach: Float = stairsReachM) -> Bool {
            stairs.contains { step in
                let rel = point - step.centre
                return abs(simd_dot(rel, step.xAxis)) <= step.width / 2 + reach && abs(simd_dot(rel, step.zAxis)) <= step.depth / 2 + reach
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

    static func keep(_ part: MeshRawPart, kept: [Int], room: Room, fused: Bool = false) -> (kept: [Int], removed: Removed) {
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
            if room.isOutside(centre) {
                removed.outsideRoom += 1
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
        let minimum = fused ? fusedPieceMinArea : pieceMinArea
        let pieces = Set(pieceKeep(faces: faces, world: world, kept: stage, minimum: minimum))
        let unspurred = fused ? stage : spurKeep(faces: faces, kept: stage)
        let unspurredSet = Set(unspurred)
        let opened = Set(openKeep(faces: faces, world: world, kept: unspurred.filter { pieces.contains($0) }, minimum: minimum))
        let final = stage.filter { opened.contains($0) }
        removed.fragments = stage.count - pieces.count
        removed.spurs = stage.filter { pieces.contains($0) && !unspurredSet.contains($0) }.count
        removed.bridged = unspurred.filter { pieces.contains($0) && !opened.contains($0) }.count
        return (final, removed)
    }

    static func worldPoints(_ part: MeshRawPart) -> [SIMD3<Float>] {
        let local = MeshHoleFill.floats(part.vertices)
        let count = min(part.vertexCount, local.count / 3)
        var world: [SIMD3<Float>] = []
        world.reserveCapacity(count)
        for vertex in 0..<count {
            let moved = part.transform * SIMD4<Float>(local[vertex * 3], local[vertex * 3 + 1], local[vertex * 3 + 2], 1)
            world.append(SIMD3<Float>(moved.x, moved.y, moved.z))
        }
        return world
    }

    static func withWorldPoints(_ part: MeshRawPart, _ world: [SIMD3<Float>]) -> MeshRawPart {
        let inverse = part.transform.inverse
        var local: [Float] = []
        local.reserveCapacity(world.count * 3)
        for point in world {
            let moved = inverse * SIMD4<Float>(point, 1)
            local.append(contentsOf: [moved.x, moved.y, moved.z])
        }
        var result = part
        result.vertices = local.withUnsafeBufferPointer { Data(buffer: $0) }
        return result
    }

    static func flatVertices(faces: [UInt32], world: [SIMD3<Float>], kept: [Int]) -> [Bool] {
        var lowest = [Float](repeating: .greatestFiniteMagnitude, count: world.count)
        var used = [Bool](repeating: false, count: world.count)
        for face in kept where face * 3 + 2 < faces.count {
            let i0 = Int(faces[face * 3]), i1 = Int(faces[face * 3 + 1]), i2 = Int(faces[face * 3 + 2])
            guard i0 < world.count, i1 < world.count, i2 < world.count else { continue }
            let cross = simd_cross(world[i1] - world[i0], world[i2] - world[i0])
            let length = simd_length(cross)
            let normalY = length > 1e-12 ? cross.y / length : 0
            for index in [i0, i1, i2] {
                lowest[index] = min(lowest[index], normalY)
                used[index] = true
            }
        }
        return world.indices.map { used[$0] && lowest[$0] > flatNormalY }
    }

    static func regions(boxes: [LidarRoomBox]) -> [(guess: Float, region: Region)] {
        var found: [(guess: Float, region: Region)] = []
        for box in boxes where box.kind == "floor" {
            guard let outline = MeshPlaneFill.outline(box), outline.count >= 3 else { continue }
            found.append((MeshPlaneFill.median(outline.map { $0.y }), .outline(outline.map { SIMD2<Float>($0.x, $0.z) })))
        }
        for box in boxes where topObjects.contains(box.category) && box.transform.count == 16 && box.dimensions.count >= 3 {
            let t = box.transform
            let centre = SIMD3<Float>(t[12], t[13], t[14])
            found.append((centre.y + box.dimensions[1] / 2, .box(centre: centre, xAxis: SIMD3<Float>(t[0], t[1], t[2]), zAxis: SIMD3<Float>(t[8], t[9], t[10]), halfWidth: box.dimensions[0] / 2 + snapMarginM, halfDepth: box.dimensions[2] / 2 + snapMarginM)))
        }
        return found
    }

    static func contains(_ region: Region, _ point: SIMD3<Float>, room: Room) -> Bool {
        switch region {
        case .outline(let polygon):
            return MeshPlaneFill.inside(SIMD2<Float>(point.x, point.z), polygon) && !room.inStairs(point, reach: snapStairsReachM)
        case .box(let centre, let xAxis, let zAxis, let halfWidth, let halfDepth):
            let rel = point - centre
            return abs(simd_dot(rel, xAxis)) <= halfWidth && abs(simd_dot(rel, zAxis)) <= halfDepth
        }
    }

    static func snapFlat(_ parts: [MeshRawPart], kept: [[Int]], boxes: [LidarRoomBox], room: Room) -> (parts: [MeshRawPart], snapped: Int, planes: Int) {
        let worlds = parts.map(worldPoints)
        let flats = parts.indices.map { index in
            index < kept.count ? flatVertices(faces: MeshHoleFill.uint32s(parts[index].faces), world: worlds[index], kept: kept[index]) : [Bool](repeating: false, count: worlds[index].count)
        }
        var planes: [FlatPlane] = []
        for candidate in regions(boxes: boxes) {
            var heights: [Float] = []
            for (index, world) in worlds.enumerated() {
                for (vertex, point) in world.enumerated() where flats[index][vertex] && abs(point.y - candidate.guess) < snapSearchM && contains(candidate.region, point, room: room) {
                    heights.append(point.y)
                }
            }
            guard heights.count >= snapMinPoints else { continue }
            planes.append(FlatPlane(height: MeshPlaneFill.median(heights), region: candidate.region))
        }
        guard !planes.isEmpty else { return (parts, 0, 0) }
        var result = parts
        var snapped = 0
        for (index, part) in parts.enumerated() {
            var world = worlds[index]
            var moved = [Bool](repeating: false, count: world.count)
            for plane in planes {
                for vertex in world.indices where flats[index][vertex] && !moved[vertex] && abs(world[vertex].y - plane.height) < snapReachM && contains(plane.region, world[vertex], room: room) {
                    world[vertex].y = plane.height
                    moved[vertex] = true
                }
            }
            let count = moved.filter { $0 }.count
            if count > 0 {
                result[index] = withWorldPoints(part, world)
                snapped += count
            }
        }
        return (result, snapped, planes.count)
    }

    struct WallPlane {
        let centre: SIMD3<Float>
        let normal: SIMD3<Float>
        let along: SIMD3<Float>
        let halfWidth: Float
        let low: Float
        let high: Float

        func offset(_ point: SIMD3<Float>) -> Float? {
            guard point.y >= low, point.y <= high, abs(simd_dot(point - centre, along)) <= halfWidth + MeshCleanup.wallSnapEndM else { return nil }
            let distance = simd_dot(point - centre, normal)
            return abs(distance) < MeshCleanup.wallSnapSearchM ? distance : nil
        }
    }

    static func wallPlanes(boxes: [LidarRoomBox]) -> [WallPlane] {
        boxes.compactMap { box -> WallPlane? in
            guard box.kind == "wall", box.transform.count == 16, box.dimensions.count >= 2, box.transform.allSatisfy({ $0.isFinite }), box.dimensions.allSatisfy({ $0.isFinite }) else { return nil }
            let t = box.transform
            let along = SIMD3<Float>(t[0], t[1], t[2])
            let normal = SIMD3<Float>(t[8], t[9], t[10])
            guard simd_length(along) > 1e-6, simd_length(normal) > 1e-6, box.dimensions[0] > 0, box.dimensions[1] > 0 else { return nil }
            let centre = SIMD3<Float>(t[12], t[13], t[14])
            return WallPlane(centre: centre, normal: simd_normalize(normal), along: simd_normalize(along), halfWidth: box.dimensions[0] / 2, low: centre.y - box.dimensions[1] / 2 - snapMarginM, high: centre.y + box.dimensions[1] / 2 + snapMarginM)
        }
    }

    static func snapWalls(_ parts: [MeshRawPart], kept: [[Int]], boxes: [LidarRoomBox]) -> (parts: [MeshRawPart], snapped: Int, planes: Int) {
        let planes = wallPlanes(boxes: boxes)
        guard !planes.isEmpty else { return (parts, 0, 0) }
        var worlds = parts.map(worldPoints)
        let faceLists = parts.map { MeshHoleFill.uint32s($0.faces) }
        var moved = worlds.map { [Bool](repeating: false, count: $0.count) }
        var keptVertices = worlds.map { [Bool](repeating: false, count: $0.count) }
        for index in worlds.indices where index < kept.count {
            let faces = faceLists[index]
            for face in kept[index] where face * 3 + 2 < faces.count {
                for corner in 0..<3 {
                    let vertex = Int(faces[face * 3 + corner])
                    if vertex < keptVertices[index].count { keptVertices[index][vertex] = true }
                }
            }
        }
        var snapped = 0
        var used = 0
        for plane in planes {
            var goodPerPart: [[Int: Float]] = []
            var offsets: [Float] = []
            for (index, world) in worlds.enumerated() {
                var near: [Int: Float] = [:]
                if index < keptVertices.count {
                    for (vertex, point) in world.enumerated() where keptVertices[index][vertex] && !moved[index][vertex] {
                        if let distance = plane.offset(point) { near[vertex] = distance }
                    }
                }
                if !near.isEmpty, index < kept.count {
                    let faces = faceLists[index]
                    for face in kept[index] where face * 3 + 2 < faces.count {
                        let i0 = Int(faces[face * 3]), i1 = Int(faces[face * 3 + 1]), i2 = Int(faces[face * 3 + 2])
                        guard i0 < world.count, i1 < world.count, i2 < world.count, near[i0] != nil || near[i1] != nil || near[i2] != nil else { continue }
                        let cross = simd_cross(world[i1] - world[i0], world[i2] - world[i0])
                        let length = simd_length(cross)
                        guard length <= 1e-12 || abs(simd_dot(cross / length, plane.normal)) < wallSnapFacing else { continue }
                        near[i0] = nil
                        near[i1] = nil
                        near[i2] = nil
                    }
                } else {
                    near = [:]
                }
                offsets.append(contentsOf: near.values)
                goodPerPart.append(near)
            }
            guard offsets.count >= wallSnapMinPoints else { continue }
            let level = MeshPlaneFill.median(offsets)
            used += 1
            for index in worlds.indices {
                for (vertex, distance) in goodPerPart[index] where abs(distance - level) < wallSnapReachM {
                    worlds[index][vertex] -= plane.normal * (distance - level)
                    moved[index][vertex] = true
                    snapped += 1
                }
            }
        }
        guard snapped > 0 else { return (parts, 0, used) }
        var result = parts
        for index in parts.indices where moved[index].contains(true) {
            result[index] = withWorldPoints(parts[index], worlds[index])
        }
        return (result, snapped, used)
    }

    static func smoothEdges(world: [SIMD3<Float>], faces: [UInt32], kept: [Int], movable: [Bool], rounds: Int = edgeRounds, step: Float = edgeStep, maxMove: Float = edgeMaxMoveM) -> (world: [SIMD3<Float>], moved: Int) {
        var count: [UInt64: Int] = [:]
        for face in kept where face * 3 + 2 < faces.count {
            for corner in 0..<3 {
                let p = faces[face * 3 + corner]
                let q = faces[face * 3 + (corner + 1) % 3]
                count[UInt64(min(p, q)) << 32 | UInt64(max(p, q)), default: 0] += 1
            }
        }
        let border = count.filter { $0.value == 1 }.keys.map { (Int($0 >> 32), Int($0 & 0xFFFF_FFFF)) }.filter { $0.0 < world.count && $0.1 < world.count }
        guard !border.isEmpty else { return (world, 0) }
        var degree = [Int](repeating: 0, count: world.count)
        for (a, b) in border {
            degree[a] += 1
            degree[b] += 1
        }
        let simple = world.indices.map { degree[$0] == 2 && $0 < movable.count && movable[$0] }
        let moving = world.indices.filter { simple[$0] }
        guard !moving.isEmpty else { return (world, 0) }
        let usable = border.filter { simple[$0.0] || simple[$0.1] }
        var smoothed = world
        for _ in 0..<rounds {
            var total = [SIMD3<Float>](repeating: .zero, count: world.count)
            for (a, b) in usable {
                total[a] += smoothed[b]
                total[b] += smoothed[a]
            }
            for vertex in moving {
                let target = total[vertex] / 2
                smoothed[vertex] += step * (target - smoothed[vertex])
                let offset = smoothed[vertex] - world[vertex]
                let length = simd_length(offset)
                if length > maxMove {
                    smoothed[vertex] = world[vertex] + offset * (maxMove / length)
                }
            }
        }
        return (smoothed, moving.count)
    }

    static func cutVertices(faces: [UInt32], before: [Int], after: [Int], vertexCount: Int) -> [Bool] {
        let kept = Set(after)
        var cut = [Bool](repeating: false, count: vertexCount)
        for face in before where !kept.contains(face) && face * 3 + 2 < faces.count {
            for corner in 0..<3 {
                let vertex = Int(faces[face * 3 + corner])
                if vertex < vertexCount { cut[vertex] = true }
            }
        }
        return cut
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

    static func openKeep(faces: [UInt32], world: [SIMD3<Float>], kept: [Int], minimum: Float = pieceMinArea, rings: Int = openRings) -> [Int] {
        guard !kept.isEmpty else { return kept }
        var firstOnEdge: [UInt64: Int] = [:]
        firstOnEdge.reserveCapacity(kept.count * 2)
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
        let core = neighbours.map { $0.count >= 3 }
        var parent = Array(0..<kept.count)
        func root(_ node: Int) -> Int {
            var node = node
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        for position in kept.indices where core[position] {
            for other in neighbours[position] where core[other] {
                let x = root(position), y = root(other)
                if x != y { parent[x] = y }
            }
        }
        var area = [Float](repeating: 0, count: kept.count)
        for (position, face) in kept.enumerated() where core[position] {
            let a = world[Int(faces[face * 3])], b = world[Int(faces[face * 3 + 1])], c = world[Int(faces[face * 3 + 2])]
            area[root(position)] += simd_length(simd_cross(b - a, c - a)) / 2
        }
        var keep = kept.indices.map { core[$0] && area[root($0)] >= minimum }
        var front = kept.indices.filter { keep[$0] }
        for _ in 0..<max(0, rings) {
            var next: [Int] = []
            for position in front {
                for other in neighbours[position] where !keep[other] {
                    keep[other] = true
                    next.append(other)
                }
            }
            if next.isEmpty { break }
            front = next
        }
        return kept.indices.filter { keep[$0] }.map { kept[$0] }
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
