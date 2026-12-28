import Foundation
import simd

enum RoomBoxAlignment {
    static let startMisfit: Float = 0.08
    static let doneMisfit: Float = 0.06
    static let requiredGain: Float = 0.6
    static let rounds = 15
    static let gateStart: Float = 0.3
    static let gateEnd: Float = 0.06
    static let sampleStep: Float = 0.2
    static let fieldCell: Float = 0.05
    static let fieldClip: Float = 0.3
    static let turnStepDegrees: Float = 2
    static let reach: Float = 2
    static let shiftStep: Float = 0.1
    static let maxCoarseSamples = 400
    static let maxFieldCells = 4_000_000
    static let floorBin: Float = 0.02
    static let floorShare: Float = 0.3
    static let floorBand: Float = 0.04
    static let minPoints = 30
    static let upMin: Float = 0.9
    static let uprightMax: Float = 0.3
    static let flipSlack: Float = 1.3
    static let flipObjects: Float = 1.3
    static let objectMargin: Float = 0.05
    static let searchCell: Float = 0.25
    static let searchCap: Float = 1.0
    static let alignedName = "roomplan_boxes_aligned.json"

    struct Report: Equatable {
        var aligned = false
        var misfitBefore: Float?
        var misfitAfter: Float?
        var turnedDegrees: Float = 0
        var moved = SIMD3<Float>(repeating: 0)
    }

    struct Surface {
        var centroids: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var areas: [Float] = []

        mutating func add(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            guard length > 1e-12, length.isFinite else { return }
            centroids.append((a + b + c) / 3)
            normals.append(cross / length)
            areas.append(length / 2)
        }
    }

    static func surface(positions: [SIMD3<Float>], faces: [UInt32]) -> Surface {
        var result = Surface()
        let count = faces.count / 3
        result.centroids.reserveCapacity(count)
        result.normals.reserveCapacity(count)
        result.areas.reserveCapacity(count)
        for face in 0..<count {
            let a = Int(faces[face * 3])
            let b = Int(faces[face * 3 + 1])
            let c = Int(faces[face * 3 + 2])
            guard a < positions.count, b < positions.count, c < positions.count else { continue }
            result.add(positions[a], positions[b], positions[c])
        }
        return result
    }

    static func matrix(_ box: LidarRoomBox) -> simd_float4x4? {
        let values = box.transform
        guard values.count == 16, values.allSatisfy({ $0.isFinite }) else { return nil }
        return simd_float4x4(
            SIMD4<Float>(values[0], values[1], values[2], values[3]),
            SIMD4<Float>(values[4], values[5], values[6], values[7]),
            SIMD4<Float>(values[8], values[9], values[10], values[11]),
            SIMD4<Float>(values[12], values[13], values[14], values[15])
        )
    }

    static func turn(_ angle: Float) -> simd_float3x3 {
        let c = cos(angle)
        let s = sin(angle)
        return simd_float3x3(SIMD3<Float>(c, 0, -s), SIMD3<Float>(0, 1, 0), SIMD3<Float>(s, 0, c))
    }

    static func motion(turn angle: Float, centre: SIMD3<Float>, shift: SIMD3<Float>) -> simd_float4x4 {
        let rotation = turn(angle)
        let move = centre - rotation * centre + shift
        return simd_float4x4(
            SIMD4<Float>(rotation.columns.0, 0),
            SIMD4<Float>(rotation.columns.1, 0),
            SIMD4<Float>(rotation.columns.2, 0),
            SIMD4<Float>(move, 1)
        )
    }

    static func apply(_ motion: simd_float4x4, _ point: SIMD3<Float>) -> SIMD3<Float> {
        let moved = motion * SIMD4<Float>(point, 1)
        return SIMD3<Float>(moved.x, moved.y, moved.z)
    }

    static func wallSamples(_ boxes: [LidarRoomBox]) -> [SIMD3<Float>] {
        var points: [SIMD3<Float>] = []
        for box in boxes where box.kind == "wall" {
            guard let transform = matrix(box), box.dimensions.count >= 2 else { continue }
            let width = box.dimensions[0]
            let height = box.dimensions[1]
            guard width.isFinite, height.isFinite, width > 0, height > 0 else { continue }
            let stepX = sampleStep / max(width, sampleStep)
            let stepY = sampleStep / max(height, sampleStep)
            var x: Float = -0.4
            while x <= 0.4 + 1e-6 {
                var y: Float = -0.4
                while y <= 0.4 + 1e-6 {
                    points.append(apply(transform, SIMD3<Float>(x * width, y * height, 0)))
                    y += stepY
                }
                x += stepX
            }
        }
        return points
    }

    static func moved(_ boxes: [LidarRoomBox], by motion: simd_float4x4) -> [LidarRoomBox] {
        boxes.map { box in
            var result = box
            if let transform = matrix(box) {
                let next = motion * transform
                result.transform = [next.columns.0, next.columns.1, next.columns.2, next.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
            }
            if let corners = box.corners {
                result.corners = corners.map { corner in
                    guard corner.count == 3 else { return corner }
                    let point = apply(motion, SIMD3<Float>(corner[0], corner[1], corner[2]))
                    return [point.x, point.y, point.z]
                }
            }
            return result
        }
    }

    struct PointGrid {
        let points: [SIMD3<Float>]
        let cell: Float
        var buckets: [SIMD3<Int32>: [Int32]] = [:]

        init(points: [SIMD3<Float>], cell: Float) {
            self.points = points
            self.cell = cell
            for (index, point) in points.enumerated() {
                buckets[key(point), default: []].append(Int32(index))
            }
        }

        func key(_ point: SIMD3<Float>) -> SIMD3<Int32> {
            SIMD3<Int32>(Int32((point.x / cell).rounded(.down)), Int32((point.y / cell).rounded(.down)), Int32((point.z / cell).rounded(.down)))
        }

        func nearest(_ point: SIMD3<Float>, cap: Float) -> (index: Int, distance: Float)? {
            let centre = key(point)
            let maxRing = Int32((cap / cell).rounded(.up)) + 1
            var best: (index: Int, distance: Float)?
            var ring: Int32 = 0
            while ring <= maxRing {
                for dx in -ring...ring {
                    for dy in -ring...ring {
                        for dz in -ring...ring where max(abs(dx), abs(dy), abs(dz)) == ring {
                            guard let bucket = buckets[centre &+ SIMD3<Int32>(dx, dy, dz)] else { continue }
                            for candidate in bucket {
                                let distance = simd_distance(points[Int(candidate)], point)
                                if distance <= cap, best.map({ distance < $0.distance }) ?? true {
                                    best = (Int(candidate), distance)
                                }
                            }
                        }
                    }
                }
                if let found = best, found.distance <= Float(ring) * cell { break }
                ring += 1
            }
            return best
        }
    }

    static func medianDistance(_ samples: [SIMD3<Float>], _ grid: PointGrid) -> Float {
        var distances = samples.map { grid.nearest($0, cap: searchCap)?.distance ?? searchCap }
        guard !distances.isEmpty else { return searchCap }
        distances.sort()
        return distances[distances.count / 2]
    }

    static func coarse(samples: [SIMD3<Float>], walls: [SIMD3<Float>]) -> (turn: Float, shift: SIMD3<Float>, centre: SIMD3<Float>)? {
        var low = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        var wallSum = SIMD2<Float>(repeating: 0)
        for point in walls {
            let flat = SIMD2<Float>(point.x, point.z)
            low = simd_min(low, flat)
            high = simd_max(high, flat)
            wallSum += flat
        }
        low -= SIMD2<Float>(repeating: reach)
        high += SIMD2<Float>(repeating: reach)
        let width = Int(((high.x - low.x) / fieldCell).rounded(.up)) + 1
        let depth = Int(((high.y - low.y) / fieldCell).rounded(.up)) + 1
        guard width > 2, depth > 2, width * depth <= maxFieldCells else { return nil }
        let far = fieldClip / fieldCell
        var field = [Float](repeating: far, count: width * depth)
        for point in walls {
            let i = min(max(Int((point.x - low.x) / fieldCell), 0), width - 1)
            let j = min(max(Int((point.z - low.y) / fieldCell), 0), depth - 1)
            field[j * width + i] = 0
        }
        let diagonal: Float = 1.4142135
        for j in 0..<depth {
            for i in 0..<width {
                var value = field[j * width + i]
                if i > 0 { value = min(value, field[j * width + i - 1] + 1) }
                if j > 0 {
                    value = min(value, field[(j - 1) * width + i] + 1)
                    if i > 0 { value = min(value, field[(j - 1) * width + i - 1] + diagonal) }
                    if i < width - 1 { value = min(value, field[(j - 1) * width + i + 1] + diagonal) }
                }
                field[j * width + i] = value
            }
        }
        for j in stride(from: depth - 1, through: 0, by: -1) {
            for i in stride(from: width - 1, through: 0, by: -1) {
                var value = field[j * width + i]
                if i < width - 1 { value = min(value, field[j * width + i + 1] + 1) }
                if j < depth - 1 {
                    value = min(value, field[(j + 1) * width + i] + 1)
                    if i < width - 1 { value = min(value, field[(j + 1) * width + i + 1] + diagonal) }
                    if i > 0 { value = min(value, field[(j + 1) * width + i - 1] + diagonal) }
                }
                field[j * width + i] = min(value, far)
            }
        }
        let centre = samples.reduce(SIMD3<Float>(repeating: 0), +) / Float(samples.count)
        let every = max(1, samples.count / maxCoarseSamples)
        let picked = stride(from: 0, to: samples.count, by: every).map { samples[$0] }
        let base = wallSum / Float(walls.count) - SIMD2<Float>(centre.x, centre.z)
        let steps = Int((reach / shiftStep).rounded())
        var best: (score: Float, turn: Float, shift: SIMD2<Float>) = (.greatestFiniteMagnitude, 0, .zero)
        var degrees: Float = 0
        var flat = [SIMD2<Float>](repeating: .zero, count: picked.count)
        while degrees < 360 {
            let angle = degrees * .pi / 180
            let rotation = turn(angle)
            for (index, point) in picked.enumerated() {
                let placed = rotation * (point - centre) + centre
                flat[index] = SIMD2<Float>(placed.x, placed.z) + base - low
            }
            for a in -steps...steps {
                for b in -steps...steps {
                    let shift = SIMD2<Float>(Float(a), Float(b)) * shiftStep
                    var total: Float = 0
                    for point in flat {
                        let spot = point + shift
                        let i = min(max(Int(spot.x / fieldCell), 0), width - 1)
                        let j = min(max(Int(spot.y / fieldCell), 0), depth - 1)
                        total += field[j * width + i]
                    }
                    if total < best.score {
                        best = (total, angle, shift + base)
                    }
                }
            }
            degrees += turnStepDegrees
        }
        return (best.turn, SIMD3<Float>(best.shift.x, 0, best.shift.y), centre)
    }

    static func refine(samples: [SIMD3<Float>], grid: PointGrid, normals: [SIMD3<Float>], centre: SIMD3<Float>, turn start: Float, shift startShift: SIMD3<Float>) -> simd_float4x4 {
        var angle = start
        var shift = startShift
        for round in 0..<rounds {
            let gate = gateStart + (gateEnd - gateStart) * Float(round) / Float(max(rounds - 1, 1))
            let rotation = turn(angle)
            var normal = simd_double3x3(0)
            var right = SIMD3<Double>(repeating: 0)
            var used = 0
            for sample in samples {
                let placed = rotation * (sample - centre) + centre + shift
                guard let found = grid.nearest(placed, cap: gate) else { continue }
                let facing = normals[found.index]
                let residual = simd_dot(placed - grid.points[found.index], facing)
                guard abs(residual) < gate else { continue }
                let offset = placed - centre
                let row = SIMD3<Double>(Double(offset.z * facing.x - offset.x * facing.z), Double(facing.x), Double(facing.z))
                normal += simd_double3x3(rows: [row * row.x, row * row.y, row * row.z])
                right += row * -Double(residual)
                used += 1
            }
            guard used >= minPoints, abs(normal.determinant) > 1e-12 else { break }
            let step = normal.inverse * right
            guard step.x.isFinite, step.y.isFinite, step.z.isFinite else { break }
            let small = turn(Float(step.x))
            angle += Float(step.x)
            shift = small * shift + SIMD3<Float>(Float(step.y), 0, Float(step.z))
        }
        return motion(turn: angle, centre: centre, shift: shift)
    }

    static func objectFit(_ boxes: [LidarRoomBox], points: [SIMD3<Float>]) -> Int {
        var total = 0
        for box in boxes where box.kind == "object" {
            guard let transform = matrix(box), box.dimensions.count == 3 else { continue }
            let inverse = transform.inverse
            let half = SIMD3<Float>(box.dimensions[0], box.dimensions[1], box.dimensions[2]) / 2 + SIMD3<Float>(repeating: objectMargin)
            for point in points {
                let local = inverse * SIMD4<Float>(point, 1)
                if abs(local.x) <= half.x, abs(local.y) <= half.y, abs(local.z) <= half.z { total += 1 }
            }
        }
        return total
    }

    static func lowestFloor(_ surface: Surface, outline: [SIMD2<Float>]) -> Float? {
        var heights: [Float] = []
        var weights: [Float] = []
        for (index, normal) in surface.normals.enumerated() where normal.y > upMin {
            let point = surface.centroids[index]
            guard DepthMeshFusion.polygonContains(outline, SIMD2<Float>(point.x, point.z)) else { continue }
            heights.append(point.y)
            weights.append(surface.areas[index])
        }
        guard heights.count >= minPoints, let lowest = heights.min(), let highest = heights.max() else { return nil }
        let bins = Int(((highest - lowest) / floorBin).rounded(.down)) + 1
        var counts = [Float](repeating: 0, count: bins)
        for (height, weight) in zip(heights, weights) {
            counts[min(Int((height - lowest) / floorBin), bins - 1)] += weight
        }
        guard let peak = counts.max(), peak > 0, let first = counts.firstIndex(where: { $0 >= peak * floorShare }) else { return nil }
        let centre = lowest + (Float(first) + 0.5) * floorBin
        var sum: Float = 0
        var total: Float = 0
        for (height, weight) in zip(heights, weights) where abs(height - centre) <= floorBand {
            sum += height * weight
            total += weight
        }
        return total > 0 ? sum / total : nil
    }

    static func trusted(_ report: Report) -> Bool {
        if report.aligned { return true }
        guard let before = report.misfitBefore else { return true }
        return before < startMisfit
    }

    static func align(_ boxes: [LidarRoomBox], surface: Surface) -> (boxes: [LidarRoomBox], report: Report) {
        var report = Report()
        let samples = wallSamples(boxes)
        guard samples.count >= minPoints else { return (boxes, report) }
        var walls: [SIMD3<Float>] = []
        var wallNormals: [SIMD3<Float>] = []
        for (index, normal) in surface.normals.enumerated() where abs(normal.y) < uprightMax {
            walls.append(surface.centroids[index])
            wallNormals.append(normal)
        }
        guard walls.count >= minPoints else { return (boxes, report) }
        let grid = PointGrid(points: walls, cell: searchCell)
        let before = medianDistance(samples, grid)
        report.misfitBefore = before
        guard before >= startMisfit, let start = coarse(samples: samples, walls: walls) else { return (boxes, report) }
        var options: [(misfit: Float, objects: Int, motion: simd_float4x4)] = []
        for flip in [Float(0), .pi] {
            let candidate = refine(samples: samples, grid: grid, normals: wallNormals, centre: start.centre, turn: start.turn + flip, shift: start.shift)
            let misfit = medianDistance(samples.map { apply(candidate, $0) }, grid)
            options.append((misfit, objectFit(moved(boxes, by: candidate), points: surface.centroids), candidate))
        }
        var bestIndex = 0
        for index in options.indices where options[index].misfit < options[bestIndex].misfit {
            bestIndex = index
        }
        let closest = bestIndex
        for index in options.indices where index != closest && options[index].misfit <= options[closest].misfit * flipSlack && Float(options[index].objects) > Float(options[closest].objects) * flipObjects {
            bestIndex = index
        }
        let best = options[bestIndex]
        report.misfitAfter = best.misfit
        guard best.misfit <= doneMisfit, best.misfit <= before * requiredGain else { return (boxes, report) }
        var chosen = best.motion
        var aligned = moved(boxes, by: chosen)
        let floors = aligned.filter { $0.kind == "floor" && ($0.corners?.count ?? 0) >= 3 }
        let lowestOutline = floors.min { median($0.corners ?? []) < median($1.corners ?? []) }
        if let floor = lowestOutline, let corners = floor.corners {
            let outline = corners.compactMap { $0.count == 3 ? SIMD2<Float>($0[0], $0[2]) : nil }
            if outline.count >= 3, let level = lowestFloor(surface, outline: outline) {
                let lift = level - median(corners)
                if lift.isFinite {
                    chosen.columns.3.y += lift
                    aligned = moved(boxes, by: chosen)
                }
            }
        }
        report.aligned = true
        report.turnedDegrees = (atan2(chosen.columns.2.x, chosen.columns.0.x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        report.moved = SIMD3<Float>(chosen.columns.3.x, chosen.columns.3.y, chosen.columns.3.z)
        return (aligned, report)
    }

    static func median(_ corners: [[Float]]) -> Float {
        let heights = corners.compactMap { $0.count == 3 ? $0[1] : nil }.sorted()
        return heights.isEmpty ? 0 : heights[heights.count / 2]
    }

    static func store(_ aligned: [LidarRoomBox]?, captureURL: URL) -> Error? {
        let url = captureURL.appendingPathComponent(alignedName)
        do {
            if let aligned {
                try JSONEncoder().encode(aligned).write(to: url, options: .atomic)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return nil
        } catch {
            return error
        }
    }
}
