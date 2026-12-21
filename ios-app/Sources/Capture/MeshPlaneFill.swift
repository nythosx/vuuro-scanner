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
    static let backingM: Float = 0.02
    static let endReachCells = 12
    static let columnGapCells = 6
    static let topSpreadCells = 3
    static let topMinCells = 10
    static let upperReachM: Float = 0.25
    static let upperMinM: Float = 1.0
    static let upperPoints = 10
    static let upperPercentile: Float = 25
    static let upperJumpCells = 20
    static let runGapCells = 12
    static let seenPastMin: Int32 = 2
    static let topCloseCells = 8
    static let maxCells = 400_000

    struct SeenPast: Equatable {
        var through: Int32
        var hit: Int32

        var open: Bool { through >= MeshPlaneFill.seenPastMin && through > hit }
    }

    typealias SeenPastCounter = ([SIMD3<Float>]) -> [SeenPast]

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
        var wallCellsBehindFurniture = 0
        var wallTopNotchCells = 0
        var doorCellsSeenSolid = 0
    }

    struct WallResult {
        var cells = 0
        var walls = 0
        var behindFurniture = 0
        var notches = 0
        var doorSolid = 0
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

        func addTriangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, normal: SIMD3<Float>, classId: UInt8) {
            let first = UInt32(vertices.count / 3)
            let corners = simd_dot(simd_cross(b - a, c - a), normal) >= 0 ? [a, b, c] : [a, c, b]
            for point in corners {
                vertices.append(contentsOf: [point.x, point.y, point.z])
                normals.append(contentsOf: [normal.x, normal.y, normal.z])
            }
            faces.append(contentsOf: [first, first + 1, first + 2])
            classes.append(classId)
        }

        var piece: MeshHoleFill.Piece? {
            guard !faces.isEmpty else { return nil }
            return MeshHoleFill.Piece(vertices: vertices, normals: normals, faces: faces, classes: classes)
        }
    }

    static func fill(points: [SIMD3<Float>], boxes: [LidarRoomBox], below: [SIMD3<Float>]? = nil, backing: Bool = false, seenPast: SeenPastCounter? = nil) -> Fill {
        var result = Fill()
        let builder = Builder()
        let holes = openings(boxes)
        let stairs = stairsFootprints(boxes)
        for box in boxes where box.kind == "floor" {
            guard let outline = outline(box), outline.count >= 3 else { continue }
            let level = median(outline.map { $0.y })
            let flat = outline.map { SIMD2<Float>($0.x, $0.z) }
            if backing {
                result.floorCells += backingFloorFill(points: points, below: below ?? points, flat: flat, level: level, stairs: stairs, builder: builder)
            } else {
                result.floorCells += floorFill(points: points, below: below ?? points, flat: flat, level: level, stairs: stairs, builder: builder)
            }
            let wall = wallFill(points: points, flat: flat, level: level, holes: holes, builder: builder, backing: backing, seenPast: backing ? seenPast : nil)
            result.wallCells += wall.cells
            result.walls += wall.walls
            result.wallCellsBehindFurniture += wall.behindFurniture
            result.wallTopNotchCells += wall.notches
            result.doorCellsSeenSolid += wall.doorSolid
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

    static func backingFloorFill(points: [SIMD3<Float>], below: [SIMD3<Float>], flat: [SIMD2<Float>], level: Float, stairs: [Stairs], builder: Builder) -> Int {
        let low = flat.reduce(SIMD2<Float>(repeating: .greatestFiniteMagnitude)) { simd_min($0, $1) }
        let high = flat.reduce(SIMD2<Float>(repeating: -.greatestFiniteMagnitude)) { simd_max($0, $1) }
        let columns = Int(((high.x - low.x) / cellM).rounded(.up))
        let rows = Int(((high.y - low.y) / cellM).rounded(.up))
        guard columns > 0, rows > 0, columns * rows <= maxCells else { return 0 }
        var dropped = Grid(columns: columns, rows: rows)
        for point in below where point.y < level - belowFloorM {
            let u = Int(((point.x - low.x) / cellM).rounded(.down))
            let v = Int(((point.z - low.y) / cellM).rounded(.down))
            guard u >= 0, v >= 0, u < columns, v < rows else { continue }
            dropped[u, v] = true
        }
        var cornerInside = Grid(columns: columns + 1, rows: rows + 1)
        for u in 0...columns {
            for v in 0...rows {
                cornerInside[u, v] = inside(low + SIMD2<Float>(Float(u), Float(v)) * cellM, flat)
            }
        }
        var insideCells = Grid(columns: columns, rows: rows)
        for u in 0..<columns {
            for v in 0..<rows {
                let centre = low + (SIMD2<Float>(Float(u), Float(v)) + 0.5) * cellM
                insideCells[u, v] = inside(centre, flat) || cornerInside[u, v] || cornerInside[u + 1, v] || cornerInside[u, v + 1] || cornerInside[u + 1, v + 1]
            }
        }
        for tip in flat {
            let u = min(max(Int(((tip.x - low.x) / cellM).rounded(.down)), 0), columns - 1)
            let v = min(max(Int(((tip.y - low.y) / cellM).rounded(.down)), 0), rows - 1)
            insideCells[u, v] = true
        }
        let blocked = dropped.dilated(1)
        var mask = Grid(columns: columns, rows: rows)
        var edge = Grid(columns: columns, rows: rows)
        for u in 0..<columns {
            for v in 0..<rows where insideCells[u, v] && !blocked[u, v] {
                let centre = low + (SIMD2<Float>(Float(u), Float(v)) + 0.5) * cellM
                let point = SIMD3<Float>(centre.x, level, centre.y)
                let onStairs = stairs.contains { step in
                    let rel = point - step.centre
                    return abs(simd_dot(rel, step.xAxis)) <= step.width / 2 + stairsMarginM && abs(simd_dot(rel, step.zAxis)) <= step.depth / 2 + stairsMarginM
                }
                guard !onStairs else { continue }
                mask[u, v] = true
                edge[u, v] = !(cornerInside[u, v] && cornerInside[u + 1, v] && cornerInside[u, v + 1] && cornerInside[u + 1, v + 1])
            }
        }
        let filled = mask.count
        guard filled > 0 else { return 0 }
        let height = level - backingM
        var whole = mask
        for index in whole.cells.indices where edge.cells[index] { whole.cells[index] = false }
        let up = SIMD3<Float>(0, 1, 0)
        builder.add(mask: whole, origin: SIMD3<Float>(low.x, height, low.y), axisU: SIMD3<Float>(1, 0, 0), axisV: SIMD3<Float>(0, 0, 1), normal: up, classId: DepthMeshFusion.floorClass)
        for u in 0..<columns {
            for v in 0..<rows where edge[u, v] {
                let cellLow = low + SIMD2<Float>(Float(u), Float(v)) * cellM
                for (a, b, c) in earTriangles(clip(flat, low: cellLow, high: cellLow + cellM)) {
                    builder.addTriangle(SIMD3<Float>(a.x, height, a.y), SIMD3<Float>(b.x, height, b.y), SIMD3<Float>(c.x, height, c.y), normal: up, classId: DepthMeshFusion.floorClass)
                }
            }
        }
        return filled
    }

    static func clip(_ polygon: [SIMD2<Float>], low: SIMD2<Float>, high: SIMD2<Float>) -> [SIMD2<Float>] {
        var points = polygon
        for axis in 0..<2 {
            for (bound, keepBelow) in [(low[axis], false), (high[axis], true)] {
                var result: [SIMD2<Float>] = []
                for index in points.indices {
                    let current = points[index]
                    let previous = points[(index + points.count - 1) % points.count]
                    let insideNow = keepBelow ? current[axis] <= bound : current[axis] >= bound
                    let insideBefore = keepBelow ? previous[axis] <= bound : previous[axis] >= bound
                    if insideNow != insideBefore {
                        let share = (bound - previous[axis]) / (current[axis] - previous[axis])
                        var cross = previous + share * (current - previous)
                        cross[axis] = bound
                        result.append(cross)
                    }
                    if insideNow { result.append(current) }
                }
                points = result
                if points.isEmpty { return [] }
            }
        }
        return points
    }

    static func earTriangles(_ polygon: [SIMD2<Float>]) -> [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)] {
        let points = polygon.indices.compactMap { index -> SIMD2<Float>? in
            let previous = polygon[(index + polygon.count - 1) % polygon.count]
            return simd_length(polygon[index] - previous) > 1e-6 ? polygon[index] : nil
        }
        guard points.count >= 3 else { return [] }
        var twiceArea: Float = 0
        for index in points.indices {
            let previous = points[(index + points.count - 1) % points.count]
            twiceArea += previous.x * points[index].y - points[index].x * previous.y
        }
        guard abs(twiceArea) > 1e-10 else { return [] }
        var order = twiceArea > 0 ? Array(points.indices) : Array(points.indices.reversed())
        var triangles: [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)] = []
        func turn(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: SIMD2<Float>) -> Float {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        var guardCount = 0
        while order.count > 3, guardCount < 200 {
            guardCount += 1
            var clipped = false
            for k in order.indices {
                let a = order[(k + order.count - 1) % order.count], b = order[k], c = order[(k + 1) % order.count]
                let pa = points[a], pb = points[b], pc = points[c]
                guard turn(pa, pb, pc) > 1e-12 else { continue }
                let blocked = order.contains { other in
                    guard other != a, other != b, other != c else { return false }
                    let q = points[other]
                    return turn(pa, pb, q) > 0 && turn(pb, pc, q) > 0 && turn(pc, pa, q) > 0
                }
                guard !blocked else { continue }
                triangles.append((pa, pb, pc))
                order.remove(at: k)
                clipped = true
                break
            }
            if !clipped { break }
        }
        if order.count == 3 {
            triangles.append((points[order[0]], points[order[1]], points[order[2]]))
        }
        return triangles
    }

    static func wallFill(points: [SIMD3<Float>], flat: [SIMD2<Float>], level: Float, holes: [Opening], builder: Builder, backing: Bool = false, seenPast: SeenPastCounter? = nil) -> WallResult {
        var twiceArea: Float = 0
        for index in flat.indices {
            let a = flat[index]
            let b = flat[(index + 1) % flat.count]
            twiceArea += a.x * b.y - b.x * a.y
        }
        var result = WallResult()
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
            let top = percentile(sortedHeights, 98)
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
            let axisU = SIMD3<Float>(direction.x, 0, direction.y)
            let axisV = SIMD3<Float>(0, 1, 0)
            let normal = SIMD3<Float>(inward.x, 0, inward.y)
            let plane = SIMD3<Float>(a.x, level, a.y) + shift * normal
            let cellPoints: ([(Int, Int)]) -> [SIMD3<Float>] = { cells in
                cells.map { cell -> SIMD3<Float> in
                    let along: Float = (Float(cell.0) + 0.5) * cellM
                    let up: Float = (Float(cell.1) + 0.5) * cellM
                    return plane + along * axisU + up * axisV
                }
            }
            var mask: Grid
            if backing {
                let built = backingWall(points: points, covered: covered, level: level, a: a, direction: direction, inward: inward, shift: shift, seenPast: seenPast, cellPoints: cellPoints)
                mask = built.mask
                result.notches += built.notches
                result.behindFurniture += built.behindFurniture
            } else {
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
                mask = Grid(columns: columns, rows: rows)
                for u in 0..<columns where wallColumn[u] {
                    for v in 0..<rows where reach[u, v] { mask[u, v] = true }
                }
            }
            let base = plane - (backing ? backingM : behindM) * normal
            for hole in holes {
                guard abs(simd_dot(hole.centre - base, normal)) <= openingReachM else { continue }
                let s = simd_dot(hole.centre - base, axisU)
                let h = hole.centre.y - level
                let halfWidth = 0.5 * hole.width * max(abs(simd_dot(hole.xAxis, axisU)), 1e-3)
                let u0 = max(0, floorDivide(s - halfWidth, cellM))
                let u1 = min(columns, Int(((s + halfWidth) / cellM).rounded(.up)))
                let v0 = max(0, floorDivide(h - hole.height / 2, cellM))
                let v1 = min(rows, Int(((h + hole.height / 2) / cellM).rounded(.up)))
                guard u0 < u1, v0 < v1 else { continue }
                guard let seenPast else {
                    for u in u0..<u1 {
                        for v in v0..<v1 { mask[u, v] = false }
                    }
                    continue
                }
                var cells: [(Int, Int)] = []
                for u in u0..<u1 {
                    for v in v0..<v1 where mask[u, v] { cells.append((u, v)) }
                }
                guard !cells.isEmpty else { continue }
                let counts = seenPast(cellPoints(cells))
                for (position, cell) in cells.enumerated() {
                    let count = position < counts.count ? counts[position] : SeenPast(through: 0, hit: 0)
                    if count.hit >= seenPastMin && !count.open {
                        result.doorSolid += 1
                    } else {
                        mask[cell.0, cell.1] = false
                    }
                }
            }
            let count = mask.count
            guard count > 0 else { continue }
            result.walls += 1
            result.cells += count
            builder.add(mask: mask, origin: base, axisU: axisU, axisV: axisV, normal: normal, classId: DepthMeshFusion.wallClass)
        }
        return result
    }

    static func backingWall(points: [SIMD3<Float>], covered: Grid, level: Float, a: SIMD2<Float>, direction: SIMD2<Float>, inward: SIMD2<Float>, shift: Float, seenPast: SeenPastCounter?, cellPoints: ([(Int, Int)]) -> [SIMD3<Float>]) -> (mask: Grid, notches: Int, behindFurniture: Int) {
        let columns = covered.columns
        let rows = covered.rows
        let solid = spreadMax(solidTops(covered, gap: runGapCells), reach: topSpreadCells)
        let upperHeights = upperTops(points: points, level: level, a: a, direction: direction, inward: inward, shift: shift, columns: columns)
        var top = [Int](repeating: 0, count: columns)
        var wallColumn = [Bool](repeating: false, count: columns)
        for u in 0..<columns {
            var upper = Int((upperHeights[u] / cellM).rounded(.up))
            if upper - solid[u] > upperJumpCells { upper = 0 }
            top[u] = min(max(solid[u], upper), rows)
            var seen = 0
            for v in 0..<rows where covered[u, v] { seen += 1 }
            wallColumn[u] = Float(seen) / Float(max(top[u], 1)) >= columnShare && top[u] >= topMinCells
        }
        let closed = closeRuns(wallColumn, gap: columnGapCells, reach: endReachCells)
        if wallColumn.contains(true) {
            top = closeTops(zip(top, wallColumn).map { $1 ? $0 : 0 }, wallColumn)
        }
        wallColumn = closed
        var mask = Grid(columns: columns, rows: rows)
        for u in 0..<columns where wallColumn[u] {
            for v in 0..<min(top[u], rows) { mask[u, v] = true }
        }
        let wallTops = zip(top, wallColumn).map { $1 ? $0 : 0 }
        let notchTop = closeProfile(wallTops, reach: topCloseCells).map { min($0, rows) }
        var notchCells: [(Int, Int)] = []
        for u in 0..<columns where wallColumn[u] {
            for v in 0..<max(notchTop[u], 0) where !mask[u, v] { notchCells.append((u, v)) }
        }
        if let seenPast, !notchCells.isEmpty {
            let counts = seenPast(cellPoints(notchCells))
            notchCells = notchCells.enumerated().filter { !($0.offset < counts.count && counts[$0.offset].open) }.map { $0.element }
        }
        for cell in notchCells { mask[cell.0, cell.1] = true }
        var behindFurniture = 0
        if let seenPast, wallColumn.contains(true) {
            let closedTops = closeTops(wallTops, wallColumn)
            let highest = seenTops(covered)
            var extra: [(Int, Int)] = []
            for u in 0..<columns {
                let reach = min(max(closedTops[u], highest[u]), rows)
                for v in 0..<max(reach, 0) where !mask[u, v] { extra.append((u, v)) }
            }
            if !extra.isEmpty {
                let counts = seenPast(cellPoints(extra))
                for (position, cell) in extra.enumerated() where (position < counts.count ? counts[position].through : 0) < seenPastMin {
                    mask[cell.0, cell.1] = true
                    behindFurniture += 1
                }
            }
        }
        return (mask, notchCells.count, behindFurniture)
    }

    static func solidTops(_ covered: Grid, gap: Int) -> [Int] {
        (0..<covered.columns).map { u in
            var previous: Int?
            for v in 0..<covered.rows where covered[u, v] {
                if let previous, v - previous > gap + 1 { return previous + 1 }
                previous = v
            }
            return previous.map { $0 + 1 } ?? 0
        }
    }

    static func seenTops(_ covered: Grid) -> [Int] {
        (0..<covered.columns).map { u in
            for v in stride(from: covered.rows - 1, through: 0, by: -1) where covered[u, v] { return v + 1 }
            return 0
        }
    }

    static func spreadMax(_ values: [Int], reach: Int) -> [Int] {
        values.indices.map { index in
            values[max(0, index - reach)...min(values.count - 1, index + reach)].max() ?? 0
        }
    }

    static func upperTops(points: [SIMD3<Float>], level: Float, a: SIMD2<Float>, direction: SIMD2<Float>, inward: SIMD2<Float>, shift: Float, columns: Int) -> [Float] {
        var byColumn = [[Float]](repeating: [], count: columns)
        for point in points {
            let height = point.y - level
            guard height > upperMinM else { continue }
            let rel = SIMD2<Float>(point.x, point.z) - a
            let off = simd_dot(rel, inward) - shift
            guard off > gapM, off < upperReachM else { continue }
            let u = min(max(Int(simd_dot(rel, direction) / cellM), 0), columns - 1)
            byColumn[u].append(height)
        }
        return (0..<columns).map { u in
            var pick: [Float] = []
            for near in max(0, u - topSpreadCells)...min(columns - 1, u + topSpreadCells) {
                pick.append(contentsOf: byColumn[near])
            }
            guard pick.count >= upperPoints else { return 0 }
            return percentile(pick.sorted(), upperPercentile)
        }
    }

    static func floorDivide(_ value: Float, _ step: Float) -> Int {
        let remainder = value.truncatingRemainder(dividingBy: step)
        var whole = ((value - remainder) / step).rounded()
        if remainder != 0 && (remainder < 0) != (step < 0) { whole -= 1 }
        return Int(whole)
    }

    static func percentile(_ sorted: [Float], _ percent: Float) -> Float {
        guard sorted.count > 1 else { return sorted.first ?? 0 }
        let position = percent / 100 * Float(sorted.count - 1)
        let lower = min(Int(position.rounded(.down)), sorted.count - 2)
        return sorted[lower] + (sorted[lower + 1] - sorted[lower]) * (position - Float(lower))
    }

    static func closeTops(_ top: [Int], _ flags: [Bool]) -> [Int] {
        let wall = flags.indices.filter { flags[$0] }
        return top.indices.map { index in
            guard !flags[index] else { return top[index] }
            var sides: [Int] = []
            if let left = wall.last(where: { $0 < index }) { sides.append(top[left]) }
            if let right = wall.first(where: { $0 > index }) { sides.append(top[right]) }
            return sides.min() ?? 0
        }
    }

    static func closeRuns(_ flags: [Bool], gap: Int, reach: Int) -> [Bool] {
        var result = flags
        let wall = flags.indices.filter { flags[$0] }
        guard let first = wall.first, let last = wall.last else { return result }
        for (left, right) in zip(wall, wall.dropFirst()) where right - left > 1 && right - left <= gap + 1 {
            for index in left..<right { result[index] = true }
        }
        if first <= reach {
            for index in 0..<first { result[index] = true }
        }
        if flags.count - 1 - last <= reach {
            for index in last..<flags.count { result[index] = true }
        }
        return result
    }

    static func closeProfile(_ top: [Int], reach: Int) -> [Int] {
        top.indices.map { index in
            let left = top[max(0, index - reach)...index].max() ?? top[index]
            let right = top[index...min(top.count - 1, index + reach)].max() ?? top[index]
            return max(top[index], min(left, right))
        }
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
