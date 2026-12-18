import Foundation
import simd

enum MeshPlaneFill {
    static let cellM: Float = 0.05
    static let gapM: Float = 0.06
    static let planeReachM: Float = 0.15
    static let wallMinVertices = 200
    static let wallMinHeightM: Float = 1.8
    static let wallMaxHeightM: Float = 4.0
    static let columnShare: Float = 0.3
    static let openingReachM: Float = 0.25
    static let stairsMarginM: Float = 0.15
    static let belowFloorM: Float = 0.3
    static let overlapCells = 2
    static let behindM: Float = 0.005
    static let maxCells = 400_000

    struct Grid {
        let columns: Int
        let rows: Int
        var cells: [Bool]

        init(columns: Int, rows: Int) {
            self.columns = columns
            self.rows = rows
            cells = [Bool](repeating: false, count: columns * rows)
        }

        subscript(u: Int, v: Int) -> Bool {
            get { cells[u * rows + v] }
            set { cells[u * rows + v] = newValue }
        }

        func dilated(_ rings: Int) -> Grid {
            var grown = self
            for _ in 0..<rings {
                var step = grown
                for u in 0..<columns {
                    for v in 0..<rows where grown[u, v] {
                        if u > 0 { step[u - 1, v] = true }
                        if u + 1 < columns { step[u + 1, v] = true }
                        if v > 0 { step[u, v - 1] = true }
                        if v + 1 < rows { step[u, v + 1] = true }
                    }
                }
                grown = step
            }
            return grown
        }

        var count: Int { cells.reduce(0) { $0 + ($1 ? 1 : 0) } }
    }

    struct Fill {
        var piece: MeshHoleFill.Piece?
        var floorCells = 0
        var wallCells = 0
        var walls = 0
    }

    struct Opening {
        let centre: SIMD3<Float>
        let xAxis: SIMD3<Float>
        let width: Float
        let height: Float
    }

    struct Stairs {
        let centre: SIMD3<Float>
        let xAxis: SIMD3<Float>
        let zAxis: SIMD3<Float>
        let width: Float
        let depth: Float
    }

    final class Builder {
        var vertices: [Float] = []
        var normals: [Float] = []
        var faces: [UInt32] = []
        var classes: [UInt8] = []

        func add(mask: Grid, origin: SIMD3<Float>, axisU: SIMD3<Float>, axisV: SIMD3<Float>, normal: SIMD3<Float>, classId: UInt8) {
            var index: [Int: UInt32] = [:]
            func corner(_ u: Int, _ v: Int) -> UInt32 {
                let key = u * (mask.rows + 1) + v
                if let found = index[key] { return found }
                let point = origin + Float(u) * cellM * axisU + Float(v) * cellM * axisV
                let mapped = UInt32(vertices.count / 3)
                vertices.append(contentsOf: [point.x, point.y, point.z])
                normals.append(contentsOf: [normal.x, normal.y, normal.z])
                index[key] = mapped
                return mapped
            }
            let facing = simd_dot(simd_cross(axisU, axisV), normal) >= 0
            for u in 0..<mask.columns {
                for v in 0..<mask.rows where mask[u, v] {
                    let a = corner(u, v), b = corner(u + 1, v), c = corner(u + 1, v + 1), d = corner(u, v + 1)
                    faces.append(contentsOf: facing ? [a, b, c, a, c, d] : [a, c, b, a, d, c])
                    classes.append(contentsOf: [classId, classId])
                }
            }
        }

        var piece: MeshHoleFill.Piece? {
            guard !faces.isEmpty else { return nil }
            return MeshHoleFill.Piece(vertices: vertices, normals: normals, faces: faces, classes: classes)
        }
    }

    static func fill(points: [SIMD3<Float>], boxes: [LidarRoomBox], below: [SIMD3<Float>]? = nil) -> Fill {
        var result = Fill()
        let builder = Builder()
        let holes = openings(boxes)
        let stairs = stairsFootprints(boxes)
        for box in boxes where box.kind == "floor" {
            guard let outline = outline(box), outline.count >= 3 else { continue }
            let level = median(outline.map { $0.y })
            let flat = outline.map { SIMD2<Float>($0.x, $0.z) }
            result.floorCells += floorFill(points: points, below: below ?? points, flat: flat, level: level, stairs: stairs, builder: builder)
            let (cells, walls) = wallFill(points: points, flat: flat, level: level, holes: holes, builder: builder)
            result.wallCells += cells
            result.walls += walls
        }
        result.piece = builder.piece
        return result
    }

    static func outline(_ box: LidarRoomBox) -> [SIMD3<Float>]? {
        guard let corners = box.corners else { return nil }
        let points = corners.compactMap { corner -> SIMD3<Float>? in
            guard corner.count == 3, corner.allSatisfy({ $0.isFinite }) else { return nil }
            return SIMD3<Float>(corner[0], corner[1], corner[2])
        }
        return points.count == corners.count ? points : nil
    }

    static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func inside(_ point: SIMD2<Float>, _ polygon: [SIMD2<Float>]) -> Bool {
        var result = false
        for index in polygon.indices {
            let a = polygon[index]
            let b = polygon[(index + 1) % polygon.count]
            guard (a.y > point.y) != (b.y > point.y) else { continue }
            let at = a.x + (point.y - a.y) * (b.x - a.x) / (b.y - a.y)
            if point.x < at { result.toggle() }
        }
        return result
    }

    static func floorFill(points: [SIMD3<Float>], below: [SIMD3<Float>], flat: [SIMD2<Float>], level: Float, stairs: [Stairs], builder: Builder) -> Int {
        let low = flat.reduce(SIMD2<Float>(repeating: .greatestFiniteMagnitude)) { simd_min($0, $1) }
        let high = flat.reduce(SIMD2<Float>(repeating: -.greatestFiniteMagnitude)) { simd_max($0, $1) }
        let columns = Int(((high.x - low.x) / cellM).rounded(.up))
        let rows = Int(((high.y - low.y) / cellM).rounded(.up))
        guard columns > 0, rows > 0, columns * rows <= maxCells else { return 0 }
        var covered = Grid(columns: columns, rows: rows)
        var dropped = Grid(columns: columns, rows: rows)
        for point in points where abs(point.y - level) < gapM {
            let u = Int(((point.x - low.x) / cellM).rounded(.down))
            let v = Int(((point.z - low.y) / cellM).rounded(.down))
            guard u >= 0, v >= 0, u < columns, v < rows else { continue }
            covered[u, v] = true
        }
        for point in below where point.y < level - belowFloorM {
            let u = Int(((point.x - low.x) / cellM).rounded(.down))
            let v = Int(((point.z - low.y) / cellM).rounded(.down))
            guard u >= 0, v >= 0, u < columns, v < rows else { continue }
            covered[u, v] = true
            dropped[u, v] = true
        }
        let grown = covered.dilated(1)
        var inside = Grid(columns: columns, rows: rows)
        var open = Grid(columns: columns, rows: rows)
        for u in 0..<columns {
            for v in 0..<rows {
                let centre = low + (SIMD2<Float>(Float(u), Float(v)) + 0.5) * cellM
                guard Self.inside(centre, flat) else { continue }
                inside[u, v] = true
                open[u, v] = !grown[u, v]
            }
        }
        let reach = open.dilated(overlapCells)
        let blocked = dropped.dilated(1)
        var mask = Grid(columns: columns, rows: rows)
        for u in 0..<columns {
            for v in 0..<rows where reach[u, v] && inside[u, v] && !blocked[u, v] {
                let centre = low + (SIMD2<Float>(Float(u), Float(v)) + 0.5) * cellM
                let point = SIMD3<Float>(centre.x, level, centre.y)
                let onStairs = stairs.contains { step in
                    let rel = point - step.centre
                    return abs(simd_dot(rel, step.xAxis)) <= step.width / 2 + stairsMarginM && abs(simd_dot(rel, step.zAxis)) <= step.depth / 2 + stairsMarginM
                }
                if !onStairs { mask[u, v] = true }
            }
        }
        let filled = mask.count
        guard filled > 0 else { return 0 }
        builder.add(mask: mask, origin: SIMD3<Float>(low.x, level - behindM, low.y), axisU: SIMD3<Float>(1, 0, 0), axisV: SIMD3<Float>(0, 0, 1), normal: SIMD3<Float>(0, 1, 0), classId: DepthMeshFusion.floorClass)
        return filled
    }

    static func wallFill(points: [SIMD3<Float>], flat: [SIMD2<Float>], level: Float, holes: [Opening], builder: Builder) -> (cells: Int, walls: Int) {
        var twiceArea: Float = 0
        for index in flat.indices {
            let a = flat[index]
            let b = flat[(index + 1) % flat.count]
            twiceArea += a.x * b.y - b.x * a.y
        }
        var filled = 0
        var walls = 0
        for index in flat.indices {
            let a = flat[index]
            let b = flat[(index + 1) % flat.count]
            let length = simd_length(b - a)
            guard length >= 2 * cellM else { continue }
            let direction = (b - a) / length
            let inward = SIMD2<Float>(-direction.y, direction.x) * (twiceArea > 0 ? 1 : -1)
            var signedNear: [Float] = []
            var heights: [Float] = []
            for point in points where point.y > level + 0.1 {
                let rel = SIMD2<Float>(point.x, point.z) - a
                let t = simd_dot(rel, direction)
                let signed = simd_dot(rel, inward)
                guard t >= 0, t <= length, abs(signed) < planeReachM else { continue }
                signedNear.append(signed)
                heights.append(point.y - level)
            }
            guard signedNear.count >= wallMinVertices else { continue }
            let shift = median(signedNear)
            let sortedHeights = heights.sorted()
            let top = sortedHeights[min(sortedHeights.count - 1, Int(Float(sortedHeights.count - 1) * 0.98))]
            let height = min(max(top, wallMinHeightM), wallMaxHeightM)
            let columns = Int((length / cellM).rounded(.up))
            let rows = Int((height / cellM).rounded(.up))
            guard columns > 0, rows > 0, columns * rows <= maxCells else { continue }
            var covered = Grid(columns: columns, rows: rows)
            for point in points {
                let rel = SIMD2<Float>(point.x, point.z) - a
                let t = simd_dot(rel, direction)
                guard t >= 0, t <= length, abs(simd_dot(rel, inward) - shift) < gapM else { continue }
                let u = min(max(Int(t / cellM), 0), columns - 1)
                let v = min(max(Int((point.y - level) / cellM), 0), rows - 1)
                covered[u, v] = true
            }
            var wallColumn = [Bool](repeating: false, count: columns)
            for u in 0..<columns {
                var seen = 0
                for v in 0..<rows where covered[u, v] { seen += 1 }
                wallColumn[u] = Float(seen) / Float(rows) >= columnShare
            }
            var open = Grid(columns: columns, rows: rows)
            for u in 0..<columns where wallColumn[u] {
                for v in 0..<rows where !covered[u, v] { open[u, v] = true }
            }
            let reach = open.dilated(overlapCells)
            var mask = Grid(columns: columns, rows: rows)
            for u in 0..<columns where wallColumn[u] {
                for v in 0..<rows where reach[u, v] { mask[u, v] = true }
            }
            let base = SIMD3<Float>(a.x, level, a.y) + (shift - behindM) * SIMD3<Float>(inward.x, 0, inward.y)
            let axisU = SIMD3<Float>(direction.x, 0, direction.y)
            let normal = SIMD3<Float>(inward.x, 0, inward.y)
            for hole in holes {
                guard abs(simd_dot(hole.centre - base, normal)) <= openingReachM else { continue }
                let s = simd_dot(hole.centre - base, axisU)
                let h = hole.centre.y - level
                let halfWidth = 0.5 * hole.width * max(abs(simd_dot(hole.xAxis, axisU)), 1e-3)
                let u0 = max(0, Int(((s - halfWidth) / cellM).rounded(.down)))
                let u1 = min(columns, Int(((s + halfWidth) / cellM).rounded(.up)))
                let v0 = max(0, Int(((h - hole.height / 2) / cellM).rounded(.down)))
                let v1 = min(rows, Int(((h + hole.height / 2) / cellM).rounded(.up)))
                guard u0 < u1, v0 < v1 else { continue }
                for u in u0..<u1 {
                    for v in v0..<v1 { mask[u, v] = false }
                }
            }
            let count = mask.count
            guard count > 0 else { continue }
            walls += 1
            filled += count
            builder.add(mask: mask, origin: base, axisU: axisU, axisV: SIMD3<Float>(0, 1, 0), normal: normal, classId: DepthMeshFusion.wallClass)
        }
        return (filled, walls)
    }

    static func openings(_ boxes: [LidarRoomBox]) -> [Opening] {
        boxes.compactMap { box in
            guard box.kind == "door" || box.kind == "window", box.transform.count == 16, box.dimensions.count >= 2 else { return nil }
            let t = box.transform
            return Opening(centre: SIMD3<Float>(t[12], t[13], t[14]), xAxis: SIMD3<Float>(t[0], t[1], t[2]), width: box.dimensions[0], height: box.dimensions[1])
        }
    }

    static func stairsFootprints(_ boxes: [LidarRoomBox]) -> [Stairs] {
        boxes.compactMap { box in
            guard box.category == "stairs", box.transform.count == 16, box.dimensions.count >= 3 else { return nil }
            let t = box.transform
            return Stairs(centre: SIMD3<Float>(t[12], t[13], t[14]), xAxis: SIMD3<Float>(t[0], t[1], t[2]), zAxis: SIMD3<Float>(t[8], t[9], t[10]), width: box.dimensions[0], depth: box.dimensions[2])
        }
    }
}
