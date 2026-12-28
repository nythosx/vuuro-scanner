import Foundation

enum CeilingLine {
    static let cellM: Float = 0.1
    static let reachCells = 5
    static let minPoints = 200
    static let strayM: Float = 0.05
    static let liftBandM: Float = 0.3
    static let liftGapM: Float = 0.02
    static let wallNormalY: Float = 0.5
    static let storeyBinM: Float = 0.1
    static let storeyGapM: Float = 1.5
    static let storeyMarginM: Float = 0.1
    static let storeyMinShare = 0.05
    static let storeyMinPoints = 50
    static let cellSpreadM: Float = 0.3
    static let lowDropM: Float = 0.5

    struct Report: Equatable {
        var straysMoved = 0
        var gapPointsRaised = 0
    }

    struct Field {
        let x0: Float
        let z0: Float
        let nx: Int
        let nz: Int
        let heights: [Float]

        func height(x: Float, z: Float) -> Float? {
            guard x.isFinite, z.isFinite else { return nil }
            let gx = Int(((x - x0) / CeilingLine.cellM).rounded(.towardZero))
            let gz = Int(((z - z0) / CeilingLine.cellM).rounded(.towardZero))
            guard x >= x0, z >= z0, gx >= 0, gz >= 0, gx < nx, gz < nz else { return nil }
            let value = heights[gx * nz + gz]
            return value.isNaN ? nil : value
        }
    }

    struct Levels {
        let floors: [Float]
        let fields: [Field?]

        func storey(y: Float) -> Int {
            var index = 0
            for (at, floor) in floors.enumerated() where at > 0 && y >= floor - CeilingLine.storeyMarginM {
                index = at
            }
            return index
        }

        func height(x: Float, y: Float, z: Float) -> Float? {
            guard y.isFinite, !fields.isEmpty else { return nil }
            let index = storey(y: y)
            guard fields.indices.contains(index), let field = fields[index] else { return nil }
            return field.height(x: x, z: z)
        }
    }

    static func storeyFloors(floorHeights: [Float]) -> [Float] {
        let heights = floorHeights.filter { $0.isFinite }
        guard !heights.isEmpty else { return [] }
        var bins: [Int: (count: Int, low: Float)] = [:]
        for y in heights {
            let bin = Int((y / storeyBinM).rounded(.down))
            let entry = bins[bin] ?? (0, y)
            bins[bin] = (entry.count + 1, min(entry.low, y))
        }
        let needed = max(storeyMinPoints, Int((Double(heights.count) * storeyMinShare).rounded(.up)))
        let strong = bins.filter { $0.value.count >= needed }.sorted { $0.key < $1.key }
        var floors: [Float] = []
        var last: Float?
        for (_, entry) in strong {
            let y = entry.low
            if let last, y - last < storeyGapM { continue }
            floors.append(y)
            last = y
        }
        return floors
    }

    static func levels(ceilingPoints points: [SIMD3<Float>], floorHeights: [Float]) -> Levels? {
        let floors = storeyFloors(floorHeights: floorHeights)
        guard floors.count > 1 else {
            guard let single = field(ceilingPoints: points) else { return nil }
            return Levels(floors: floors, fields: [single])
        }
        let split = Levels(floors: floors, fields: Array(repeating: nil, count: floors.count))
        var groups = [[SIMD3<Float>]](repeating: [], count: floors.count)
        for point in points where point.y.isFinite {
            groups[split.storey(y: point.y)].append(point)
        }
        let fields = groups.map { field(ceilingPoints: $0) }
        guard fields.contains(where: { $0 != nil }) else { return nil }
        return Levels(floors: floors, fields: fields)
    }

    static func field(ceilingPoints points: [SIMD3<Float>]) -> Field? {
        guard points.count >= minPoints else { return nil }
        var x0 = Float.greatestFiniteMagnitude
        var z0 = Float.greatestFiniteMagnitude
        var x1 = -Float.greatestFiniteMagnitude
        var z1 = -Float.greatestFiniteMagnitude
        for point in points where point.x.isFinite && point.y.isFinite && point.z.isFinite {
            x0 = min(x0, point.x)
            z0 = min(z0, point.z)
            x1 = max(x1, point.x)
            z1 = max(z1, point.z)
        }
        guard x1 >= x0, z1 >= z0 else { return nil }
        let nx = Int((x1 - x0) / cellM) + 1
        let nz = Int((z1 - z0) / cellM) + 1
        guard nx > 0, nz > 0, nx * nz <= 4_000_000 else { return nil }
        var top = [Float](repeating: -.infinity, count: nx * nz)
        for point in points where point.x.isFinite && point.y.isFinite && point.z.isFinite {
            let index = Int((point.x - x0) / cellM) * nz + Int((point.z - z0) / cellM)
            top[index] = max(top[index], point.y)
        }
        var grid = [Float](repeating: .infinity, count: nx * nz)
        for point in points where point.x.isFinite && point.y.isFinite && point.z.isFinite {
            let index = Int((point.x - x0) / cellM) * nz + Int((point.z - z0) / cellM)
            if point.y >= top[index] - cellSpreadM {
                grid[index] = min(grid[index], point.y)
            }
        }
        grid = withoutLowCells(grid, nx: nx, nz: nz)
        guard grid.contains(where: { $0.isFinite }) else { return nil }
        var filled = [Float](repeating: .nan, count: nx * nz)
        let reachSquared = Float(reachCells * reachCells)
        for gx in 0..<nx {
            for gz in 0..<nz {
                let own = grid[gx * nz + gz]
                if own.isFinite {
                    filled[gx * nz + gz] = own
                    continue
                }
                var best = Float.infinity
                var value = Float.nan
                for dx in -reachCells...reachCells {
                    let sx = gx + dx
                    if sx < 0 || sx >= nx { continue }
                    for dz in -reachCells...reachCells {
                        let sz = gz + dz
                        if sz < 0 || sz >= nz { continue }
                        let distance = Float(dx * dx + dz * dz)
                        if distance > reachSquared || distance >= best { continue }
                        let candidate = grid[sx * nz + sz]
                        if candidate.isFinite {
                            best = distance
                            value = candidate
                        }
                    }
                }
                filled[gx * nz + gz] = value
            }
        }
        var smooth = [Float](repeating: .nan, count: nx * nz)
        let floorValue: Float = -1e9
        var window = [Float](repeating: 0, count: 9)
        for gx in 0..<nx {
            for gz in 0..<nz {
                var slot = 0
                for dx in -1...1 {
                    for dz in -1...1 {
                        let sx = reflect(gx + dx, nx)
                        let sz = reflect(gz + dz, nz)
                        let value = filled[sx * nz + sz]
                        window[slot] = value.isNaN ? floorValue : value
                        slot += 1
                    }
                }
                window.sort()
                let median = window[4]
                let own = filled[gx * nz + gz]
                smooth[gx * nz + gz] = own.isNaN || median < -1e8 ? .nan : median
            }
        }
        return Field(x0: x0, z0: z0, nx: nx, nz: nz, heights: smooth)
    }

    static func withoutLowCells(_ grid: [Float], nx: Int, nz: Int) -> [Float] {
        var result = grid
        var window: [Float] = []
        window.reserveCapacity((2 * reachCells + 1) * (2 * reachCells + 1))
        for gx in 0..<nx {
            for gz in 0..<nz {
                let own = grid[gx * nz + gz]
                guard own.isFinite else { continue }
                window.removeAll(keepingCapacity: true)
                for sx in max(0, gx - reachCells)...min(nx - 1, gx + reachCells) {
                    for sz in max(0, gz - reachCells)...min(nz - 1, gz + reachCells) {
                        let value = grid[sx * nz + sz]
                        if value.isFinite { window.append(value) }
                    }
                }
                window.sort()
                let middle = window.count / 2
                let median = window.count % 2 == 1 ? window[middle] : (window[middle - 1] + window[middle]) / 2
                if own < median - lowDropM {
                    result[gx * nz + gz] = .infinity
                }
            }
        }
        return result
    }

    private static func reflect(_ index: Int, _ count: Int) -> Int {
        if index < 0 { return -index - 1 }
        if index >= count { return 2 * count - index - 1 }
        return index
    }

    static func trim(world: inout [Float], indices: [UInt32], field: Field) -> Report {
        trim(world: &world, indices: indices, levels: Levels(floors: [], fields: [field]))
    }

    static func trim(world: inout [Float], indices: [UInt32], levels: Levels) -> Report {
        var report = Report()
        let vertexCount = world.count / 3
        guard vertexCount > 0, indices.count >= 3 else { return report }

        struct Position: Hashable {
            let x: UInt32
            let y: UInt32
            let z: UInt32
        }
        var weld: [Position: Int] = [:]
        weld.reserveCapacity(vertexCount)
        var welded = [Int](repeating: 0, count: vertexCount)
        var members: [[Int]] = []
        for vertex in 0..<vertexCount {
            let key = Position(x: world[vertex * 3].bitPattern, y: world[vertex * 3 + 1].bitPattern, z: world[vertex * 3 + 2].bitPattern)
            if let id = weld[key] {
                welded[vertex] = id
                members[id].append(vertex)
            } else {
                let id = members.count
                weld[key] = id
                welded[vertex] = id
                members.append([vertex])
            }
        }
        let count = members.count
        var y = [Float](repeating: 0, count: count)
        var top = [Float?](repeating: nil, count: count)
        var used = [Bool](repeating: false, count: count)
        for id in 0..<count {
            let first = members[id][0]
            y[id] = world[first * 3 + 1]
        }
        for index in indices where Int(index) < vertexCount {
            used[welded[Int(index)]] = true
        }
        for id in 0..<count where used[id] {
            let first = members[id][0]
            top[id] = levels.height(x: world[first * 3], y: y[id], z: world[first * 3 + 2])
            if let ceiling = top[id], y[id] > ceiling + strayM {
                y[id] = ceiling
                report.straysMoved += 1
            }
        }

        func point(_ id: Int) -> SIMD3<Float> {
            let first = members[id][0]
            return SIMD3<Float>(world[first * 3], y[id], world[first * 3 + 2])
        }
        var wallVertex = [Bool](repeating: false, count: count)
        var edgeKeys: [UInt64] = []
        edgeKeys.reserveCapacity(indices.count)
        func edgeKey(_ a: Int, _ b: Int) -> UInt64 {
            let low = UInt64(min(a, b))
            let high = UInt64(max(a, b))
            return low << 32 | high
        }
        var face = 0
        while face + 2 < indices.count {
            let a = indices[face]
            let b = indices[face + 1]
            let c = indices[face + 2]
            face += 3
            guard Int(a) < vertexCount, Int(b) < vertexCount, Int(c) < vertexCount else { continue }
            let ia = welded[Int(a)]
            let ib = welded[Int(b)]
            let ic = welded[Int(c)]
            let pa = point(ia)
            let cross = simd_cross3(point(ib) - pa, point(ic) - pa)
            let length = max((cross.x * cross.x + cross.y * cross.y + cross.z * cross.z).squareRoot(), 1e-12)
            if abs(cross.y / length) < wallNormalY {
                wallVertex[ia] = true
                wallVertex[ib] = true
                wallVertex[ic] = true
            }
            edgeKeys.append(edgeKey(ia, ib))
            edgeKeys.append(edgeKey(ib, ic))
            edgeKeys.append(edgeKey(ic, ia))
        }
        var edge = [Bool](repeating: false, count: count)
        for key in singleEdges(&edgeKeys) {
            edge[Int(key >> 32)] = true
            edge[Int(key & 0xFFFF_FFFF)] = true
        }
        for id in 0..<count where used[id] && edge[id] && wallVertex[id] {
            guard let ceiling = top[id] else { continue }
            let low = y[id]
            if low >= ceiling - liftBandM, low <= ceiling - liftGapM {
                y[id] = ceiling
                report.gapPointsRaised += 1
            }
        }
        for id in 0..<count {
            for vertex in members[id] {
                world[vertex * 3 + 1] = y[id]
            }
        }
        return report
    }

    static func singleEdges(_ keys: inout [UInt64]) -> [UInt64] {
        keys.sort()
        var single: [UInt64] = []
        var at = 0
        while at < keys.count {
            var next = at + 1
            while next < keys.count && keys[next] == keys[at] {
                next += 1
            }
            if next - at == 1 {
                single.append(keys[at])
            }
            at = next
        }
        return single
    }

    private static func simd_cross3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}
