import ARKit
import Combine
import Foundation
import QuartzCore
import simd

struct CoverageCell: Hashable, Sendable {
    let x: Int32
    let z: Int32
}

struct HeadroomGrid: Codable, Equatable {
    let cellM: Double
    let cells: [[Int]]

    enum CodingKeys: String, CodingKey {
        case cellM = "cell_m"
        case cells
    }

    static func merged(_ grids: [HeadroomGrid], maximumCells: Int) -> HeadroomGrid? {
        guard let coarsest = grids.map(\.cellM).max() else { return nil }
        var flags: [[Int]: Int] = [:]
        for grid in grids {
            let factor = max(1, Int((coarsest / grid.cellM).rounded()))
            for cell in grid.cells where cell.count >= 3 {
                let key = [Int((Double(cell[0]) / Double(factor)).rounded(.down)), Int((Double(cell[1]) / Double(factor)).rounded(.down))]
                flags[key] = min(flags[key] ?? 1, cell[2])
            }
        }
        guard !flags.isEmpty else { return nil }
        return HeadroomGrid(cellM: coarsest, cells: rows(from: flags)).limited(to: maximumCells)
    }

    func limited(to maximumCells: Int) -> HeadroomGrid {
        var grid = self
        while grid.cells.count > maximumCells {
            var flags: [[Int]: Int] = [:]
            for cell in grid.cells where cell.count >= 3 {
                let key = [Int((Double(cell[0]) / 2).rounded(.down)), Int((Double(cell[1]) / 2).rounded(.down))]
                flags[key] = min(flags[key] ?? 1, cell[2])
            }
            grid = HeadroomGrid(cellM: grid.cellM * 2, cells: HeadroomGrid.rows(from: flags))
        }
        return grid
    }

    private static func rows(from flags: [[Int]: Int]) -> [[Int]] {
        flags.keys
            .sorted { $0[0] != $1[0] ? $0[0] < $1[0] : $0[1] < $1[1] }
            .map { [$0[0], $0[1], flags[$0] ?? 0] }
    }
}

struct ScanCoverageFace: Sendable {
    let center: SIMD3<Float>
    let normalY: Float
    let classification: UInt8
}

struct ScanCoverageWall: Equatable, Sendable {
    let start: SIMD2<Float>
    let end: SIMD2<Float>
    let topY: Float?

    var lengthM: Float { simd_distance(start, end) }

    init(start: SIMD2<Float>, end: SIMD2<Float>, topY: Float? = nil) {
        self.start = start
        self.end = end
        self.topY = topY
    }

    init?(transform: simd_float4x4, widthM: Float, heightM: Float? = nil) {
        let center = SIMD2<Float>(transform.columns.3.x, transform.columns.3.z)
        let axis = SIMD2<Float>(transform.columns.0.x, transform.columns.0.z)
        guard widthM.isFinite, widthM > 0, simd_length(axis) > 0.01,
              abs(center.x) < ScanCoverageGrid.maxCoordinateM, abs(center.y) < ScanCoverageGrid.maxCoordinateM else { return nil }
        let half = simd_normalize(axis) * (widthM / 2)
        var top: Float?
        if let heightM, heightM.isFinite, heightM > 0.5, heightM < ScanCoverageGrid.maxWallLengthM, transform.columns.3.y.isFinite {
            top = transform.columns.3.y + heightM / 2
        }
        self.init(start: center - half, end: center + half, topY: top)
    }
}

struct ScanCoverageStair: Equatable, Sendable {
    let center: SIMD2<Float>
    let axis: SIMD2<Float>
    let halfLength: Float
    let halfDepth: Float

    init(center: SIMD2<Float>, axis: SIMD2<Float>, lengthM: Float, depthM: Float) {
        self.center = center
        self.axis = simd_length(axis) > 0 ? simd_normalize(axis) : SIMD2<Float>(1, 0)
        halfLength = lengthM / 2
        halfDepth = depthM / 2
    }

    init?(transform: simd_float4x4, dimensions: simd_float3) {
        let center = SIMD2<Float>(transform.columns.3.x, transform.columns.3.z)
        let axis = SIMD2<Float>(transform.columns.0.x, transform.columns.0.z)
        guard dimensions.x.isFinite, dimensions.z.isFinite, dimensions.x > 0.05, dimensions.z > 0.05,
              dimensions.x < ScanCoverageGrid.maxWallLengthM, dimensions.z < ScanCoverageGrid.maxWallLengthM,
              simd_length(axis) > 0.01,
              abs(center.x) < ScanCoverageGrid.maxCoordinateM, abs(center.y) < ScanCoverageGrid.maxCoordinateM else { return nil }
        self.init(center: center, axis: axis, lengthM: dimensions.x, depthM: dimensions.z)
    }

    var areaM2: Double { Double(4 * halfLength * halfDepth) }

    func contains(_ point: SIMD2<Float>) -> Bool {
        let offset = point - center
        let side = SIMD2<Float>(-axis.y, axis.x)
        let pad = ScanCoverageGrid.cellM / 2
        return abs(simd_dot(offset, axis)) <= halfLength + pad && abs(simd_dot(offset, side)) <= halfDepth + pad
    }

    func cells() -> Set<CoverageCell> {
        let reach = (halfLength * halfLength + halfDepth * halfDepth).squareRoot() + ScanCoverageGrid.cellM
        let low = ScanCoverageGrid.cell(center - SIMD2<Float>(reach, reach))
        let high = ScanCoverageGrid.cell(center + SIMD2<Float>(reach, reach))
        var result: Set<CoverageCell> = []
        for x in low.x...high.x {
            for z in low.z...high.z {
                let cell = CoverageCell(x: x, z: z)
                if contains(ScanCoverageGrid.center(cell)) { result.insert(cell) }
            }
        }
        return result
    }
}

struct ScanCoverageFloorHintWatch: Sendable {
    static let stuckAfterS: TimeInterval = 10
    static let sameTargetM: Float = 1.0
    static let shrinkCells = 2

    private(set) var skipped: [SIMD2<Float>] = []
    private var target: SIMD2<Float>?
    private var cells = 0
    private var since: TimeInterval = 0

    mutating func update(_ hint: ScanCoverageHint?, at time: TimeInterval) -> Bool {
        guard let hint, hint.target == .floor else {
            target = nil
            return false
        }
        if let target, simd_distance(target, hint.center) <= Self.sameTargetM, hint.cells > cells - Self.shrinkCells {
            guard time - since >= Self.stuckAfterS else { return false }
            skipped.append(hint.center)
            self.target = nil
            return true
        }
        target = hint.center
        cells = hint.cells
        since = time
        return false
    }
}

struct ScanCoverageWallStrip: Equatable, Sendable {
    let start: SIMD2<Float>
    let end: SIMD2<Float>
    let seen: Bool
}

struct ScanCoverageCorner: Equatable, Sendable {
    let point: SIMD2<Float>
    let seen: Bool
}

struct ScanCoverageHint: Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        case ahead, left, right, behind
    }

    enum Target: Equatable, Sendable {
        case floor, corner, wall, wallTop, ceilingEdge
    }

    var target: Target = .floor
    let direction: Direction
    let distanceM: Float
    let center: SIMD2<Float>
    var cells = 0
}

struct ScanCoverageSnapshot: Equatable, Sendable {
    var floor: Set<CoverageCell> = []
    var wall: Set<CoverageCell> = []
    var furniture: Set<CoverageCell> = []
    var missing: Set<CoverageCell> = []
    var oneSided: Set<CoverageCell> = []
    var stairs: Set<CoverageCell> = []
    var wallStrips: [ScanCoverageWallStrip] = []
    var ceilingEdges: [ScanCoverageWallStrip] = []
    var wallTops: [ScanCoverageWallStrip] = []
    var tallWalls = false
    var corners: [ScanCoverageCorner] = []
    var ceilingSeen = false
    var floorPercent: Double?
    var measuredFloorPercent: Double?
    var path: [SIMD2<Float>] = []
    var camera: SIMD2<Float>?
    var cameraForward: SIMD2<Float>?
    var hint: ScanCoverageHint?
    var wallPercentAtLeast: Double?
    var headroomShare: Double?
    var headroomGrid: HeadroomGrid?

    var isEmpty: Bool {
        floor.isEmpty && wall.isEmpty && furniture.isEmpty && missing.isEmpty
    }

    var fullHeightStrips: [ScanCoverageWallStrip] {
        wallStrips.map { strip in
            ScanCoverageWallStrip(start: strip.start, end: strip.end, seen: Self.seenFloorToCeiling(strip, wallTops: wallTops, ceilingEdges: ceilingEdges))
        }
    }

    static func seenFloorToCeiling(_ strip: ScanCoverageWallStrip, wallTops: [ScanCoverageWallStrip], ceilingEdges: [ScanCoverageWallStrip]) -> Bool {
        guard strip.seen else { return false }
        let same: (ScanCoverageWallStrip) -> Bool = { $0.start == strip.start && $0.end == strip.end }
        if wallTops.first(where: same)?.seen == false { return false }
        if ceilingEdges.first(where: same)?.seen == false { return false }
        return true
    }

    var wallPercent: Double? {
        var total: Float = 0
        var seen: Float = 0
        for strip in wallStrips {
            let length = simd_distance(strip.start, strip.end)
            total += length
            if strip.seen { seen += length }
        }
        guard total > 0 else { return wallPercentAtLeast }
        return max(Double(seen / total * 100), wallPercentAtLeast ?? 0)
    }

    var wallMissingM: Double {
        Double(wallStrips.filter { !$0.seen }.reduce(Float(0)) { $0 + simd_distance($1.start, $1.end) })
    }

    var cornersSeen: Int { corners.filter(\.seen).count }

    var ceilingEdgeMissingM: Double {
        Double(ceilingEdges.filter { !$0.seen }.reduce(Float(0)) { $0 + simd_distance($1.start, $1.end) })
    }

    var ceilingEdgeTotalM: Double {
        Double(ceilingEdges.reduce(Float(0)) { $0 + simd_distance($1.start, $1.end) })
    }

    var wallTopMissingM: Double {
        Double(wallTops.filter { !$0.seen }.reduce(Float(0)) { $0 + simd_distance($1.start, $1.end) })
    }

    var ceilingEdgePercent: Double? {
        let total = ceilingEdgeTotalM
        guard total > 0 else { return nil }
        return (total - ceilingEdgeMissingM) / total * 100
    }

    var floorSeenM2: Double { Double(floor.union(furniture).count) * ScanCoverageGrid.cellAreaM2 }
    var floorMissingM2: Double { Double(missing.count) * ScanCoverageGrid.cellAreaM2 }
}

struct ScanCoverageGrid: Sendable {
    static let cellM: Float = 0.25
    static let cellAreaM2 = Double(cellM * cellM)
    static let upNormalMin: Float = 0.85
    static let sideNormalMax: Float = 0.5
    static let otherTopMinSpanM: Float = 1.0
    static let unclassifiedFloorToleranceM: Float = 0.15
    static let hintMinCells = 4
    static let maxCoordinateM: Float = 10_000
    static let fallbackFloorMinCells = 20
    static let fallbackCeilingAboveFloorM: Float = 1.8
    static let wallStripM: Float = 0.5
    static let wallMatchRadiusCells: Int32 = 1
    static let ceilingEdgeRadiusCells: Int32 = 2
    static let wallTopRadiusCells: Int32 = 1
    static let wallTopCeilingRadiusCells: Int32 = 2
    static let wallTopToleranceM: Float = 0.3
    static let wallTopToleranceFraction: Float = 0.06
    static let tallRoomM: Float = 4.0
    static let headroomM: Float = 1.5
    static let minimumHeadroomCells = 16
    static let maximumUnknownHeadroomShare = 0.3
    static let maximumHeadroomCells = 6000
    static let maxWallLengthM: Float = 100
    static let cornerJoinM: Float = 0.35
    static let cornerMatchRadiusCells: Int32 = 1
    static let stripSeenFraction = 0.5
    static let cornerMinTurnCos: Float = 0.866
    static let sameFloorToleranceM: Float = 1.0
    static let roomAreaTrustFraction = 0.8
    static let underCeilingFloorFraction = 0.5
    static let floorHintSkipM: Float = 1.0

    static let wallClass: UInt8 = 1
    static let floorClass: UInt8 = 2
    static let ceilingClass: UInt8 = 3
    static let tableClass: UInt8 = 4
    static let seatClass: UInt8 = 5
    static let windowClass: UInt8 = 6
    static let doorClass: UInt8 = 7

    struct AnchorCells: Equatable, Sendable {
        var floor: Set<CoverageCell> = []
        var wall: Set<CoverageCell> = []
        var furniture: Set<CoverageCell> = []
        var ceiling: Set<CoverageCell> = []
        var wallTop: [CoverageCell: CoverageExtreme] = [:]
        var otherTop: [CoverageCell: CoverageExtreme] = [:]
        var otherLow: [CoverageCell: CoverageExtreme] = [:]
        var ceilingLow: [CoverageCell: CoverageExtreme] = [:]
        var flatUnclassified: [CoverageCell: Float] = [:]
        var floorHeightSum: Double = 0
        var floorHeightCount = 0
        var floorCellHeights: [CoverageCell: Float] = [:]
    }

    struct ContextWall: Equatable, Sendable {
        let cells: Set<CoverageCell>
        let floorY: Float
    }

    private(set) var anchors: [UUID: AnchorCells] = [:]
    var contextWalls: [ContextWall] = []

    var ownWall: Set<CoverageCell> {
        anchors.values.reduce(into: Set<CoverageCell>()) { $0.formUnion($1.wall) }
    }

    func roomContext() -> [ContextWall] {
        let wall = ownWall
        guard !wall.isEmpty, let floorY = floorHeight() else { return contextWalls }
        return contextWalls + [ContextWall(cells: wall, floorY: floorY)]
    }

    func floorHeight() -> Float? {
        floorReference().y
    }

    func floorReference() -> (y: Float?, cellHeights: [CoverageCell: Float], flat: [CoverageCell: Float]) {
        var cellHeights: [CoverageCell: Float] = [:]
        var flat: [CoverageCell: Float] = [:]
        for cells in anchors.values {
            cellHeights.merge(cells.floorCellHeights) { max($0, $1) }
            flat.merge(cells.flatUnclassified) { min($0, $1) }
        }
        let y = Self.dominantFloorHeight(Array(cellHeights.values)) ?? Self.fallbackFloorHeight(Array(flat.values))
        return (y, cellHeights, flat)
    }

    static func dominantFloorHeight(_ heights: [Float]) -> Float? {
        guard !heights.isEmpty else { return nil }
        return heights.sorted()[heights.count / 2]
    }

    static func dilated(_ cells: Set<CoverageCell>) -> Set<CoverageCell> {
        var result = cells
        for cell in cells {
            for dx: Int32 in -1...1 {
                for dz: Int32 in -1...1 {
                    result.insert(CoverageCell(x: cell.x + dx, z: cell.z + dz))
                }
            }
        }
        return result
    }

    static let shownDropTolerance = 5.0

    static func steady(_ latest: Double?, shown: Double?) -> Double? {
        guard let latest else { return shown }
        guard let shown else { return latest }
        if latest >= shown { return latest }
        return shown - latest <= shownDropTolerance ? shown : latest
    }

    func contextWall(floorY: Float?) -> Set<CoverageCell> {
        guard let floorY else { return [] }
        return contextWalls
            .filter { abs($0.floorY - floorY) <= Self.sameFloorToleranceM }
            .reduce(into: Set<CoverageCell>()) { $0.formUnion($1.cells) }
    }

    static func cell(_ point: SIMD2<Float>) -> CoverageCell {
        CoverageCell(x: Int32((point.x / cellM).rounded(.down)), z: Int32((point.y / cellM).rounded(.down)))
    }

    static func center(_ cell: CoverageCell) -> SIMD2<Float> {
        SIMD2<Float>((Float(cell.x) + 0.5) * cellM, (Float(cell.z) + 0.5) * cellM)
    }

    static func cells(from faces: [ScanCoverageFace]) -> AnchorCells {
        var result = AnchorCells()
        for face in faces {
            guard face.center.y.isFinite, abs(face.center.x) < maxCoordinateM, abs(face.center.z) < maxCoordinateM else { continue }
            let key = Self.cell(SIMD2<Float>(face.center.x, face.center.z))
            switch face.classification {
            case floorClass:
                result.floor.insert(key)
                result.floorHeightSum += Double(face.center.y)
                result.floorHeightCount += 1
                result.floorCellHeights[key] = max(result.floorCellHeights[key] ?? -.infinity, face.center.y)
            case wallClass, windowClass, doorClass:
                result.wall.insert(key)
                if face.classification == wallClass {
                    if result.wallTop[key] != nil {
                        result.wallTop[key]?.add(face.center.y)
                    } else {
                        result.wallTop[key] = CoverageExtreme(face.center.y, higher: true)
                    }
                }
            case tableClass, seatClass:
                result.furniture.insert(key)
            case ceilingClass:
                result.ceiling.insert(key)
                if result.ceilingLow[key] != nil {
                    result.ceilingLow[key]?.add(face.center.y)
                } else {
                    result.ceilingLow[key] = CoverageExtreme(face.center.y, higher: false)
                }
            default:
                if abs(face.normalY) <= sideNormalMax {
                    if result.otherTop[key] != nil {
                        result.otherTop[key]?.add(face.center.y)
                    } else {
                        result.otherTop[key] = CoverageExtreme(face.center.y, higher: true)
                    }
                    if result.otherLow[key] != nil {
                        result.otherLow[key]?.add(face.center.y)
                    } else {
                        result.otherLow[key] = CoverageExtreme(face.center.y, higher: false)
                    }
                }
                if abs(face.normalY) >= upNormalMin {
                    result.flatUnclassified[key] = min(result.flatUnclassified[key] ?? .infinity, face.center.y)
                }
            }
        }
        return result
    }

    mutating func set(_ id: UUID, cells: AnchorCells) {
        anchors[id] = cells
    }

    mutating func keepOnly(_ ids: Set<UUID>) {
        anchors = anchors.filter { ids.contains($0.key) }
    }

    static func strips(for walls: [ScanCoverageWall], meshWall: Set<CoverageCell>) -> [ScanCoverageWallStrip] {
        pieces(of: walls).map { ScanCoverageWallStrip(start: $0.start, end: $0.end, seen: touches(meshWall, from: $0.start, to: $0.end)) }
    }

    static func ceilingEdges(for walls: [ScanCoverageWall], ceiling: Set<CoverageCell>) -> [ScanCoverageWallStrip] {
        guard !ceiling.isEmpty else { return [] }
        return pieces(of: walls).map { ScanCoverageWallStrip(start: $0.start, end: $0.end, seen: touches(ceiling, from: $0.start, to: $0.end, radius: ceilingEdgeRadiusCells)) }
    }

    static func wallTops(for walls: [ScanCoverageWall], wallTop: [CoverageCell: Float], otherTop: [CoverageCell: Float] = [:], ceilingLow: [CoverageCell: Float], floorY: Float? = nil) -> [ScanCoverageWallStrip] {
        var result: [ScanCoverageWallStrip] = []
        for piece in pieces(of: walls) {
            let samples = max(2, Int((simd_distance(piece.start, piece.end) / cellM).rounded(.up)) + 1)
            var good = 0
            var bad = 0
            for index in 0..<samples {
                let point = piece.start + (piece.end - piece.start) * (Float(index) / Float(samples - 1))
                let top = CoverageExtreme.median(heights(wallTop, around: point, radius: wallTopRadiusCells))
                let blockedUpTo = heights(otherTop, around: point, radius: wallTopRadiusCells).max()
                guard top != nil || blockedUpTo != nil else { continue }
                guard let expected = CoverageExtreme.median(heights(ceilingLow, around: point, radius: wallTopCeilingRadiusCells)) ?? piece.topY else { continue }
                let tolerance = floorY.map { max(wallTopToleranceM, (expected - $0) * wallTopToleranceFraction) } ?? wallTopToleranceM
                let reached = [top, blockedUpTo].compactMap { $0 }.contains { expected - $0 <= tolerance }
                if reached { good += 1 } else if top != nil { bad += 1 }
            }
            guard good + bad > 0 else { continue }
            result.append(ScanCoverageWallStrip(start: piece.start, end: piece.end, seen: Double(good) >= Double(good + bad) * stripSeenFraction))
        }
        return result
    }

    static func tallOtherTops(top: [CoverageCell: Float], low: [CoverageCell: Float]) -> [CoverageCell: Float] {
        top.filter { cell, height in
            guard let bottom = low[cell] else { return false }
            return height - bottom >= otherTopMinSpanM
        }
    }

    static func heights(_ field: [CoverageCell: Float], around point: SIMD2<Float>, radius: Int32) -> [Float] {
        let base = cell(point)
        var values: [Float] = []
        for dx in -radius...radius {
            for dz in -radius...radius {
                if let value = field[CoverageCell(x: base.x + dx, z: base.z + dz)] { values.append(value) }
            }
        }
        return values
    }

    static func pieces(of walls: [ScanCoverageWall]) -> [(start: SIMD2<Float>, end: SIMD2<Float>, topY: Float?)] {
        var result: [(start: SIMD2<Float>, end: SIMD2<Float>, topY: Float?)] = []
        for wall in walls {
            let length = wall.lengthM
            guard length.isFinite, length > 0.01, length < maxWallLengthM else { continue }
            let count = max(1, Int((length / wallStripM).rounded(.up)))
            for index in 0..<count {
                let a = wall.start + (wall.end - wall.start) * (Float(index) / Float(count))
                let b = wall.start + (wall.end - wall.start) * (Float(index + 1) / Float(count))
                result.append((start: a, end: b, topY: wall.topY))
            }
        }
        return result
    }

    static func corners(for walls: [ScanCoverageWall], meshWall: Set<CoverageCell>) -> [ScanCoverageCorner] {
        var groups: [(sum: SIMD2<Float>, count: Int, walls: Set<Int>, directions: [SIMD2<Float>])] = []
        for (wallIndex, wall) in walls.enumerated() {
            let length = wall.lengthM
            guard length.isFinite, length > 0.01, length < maxWallLengthM else { continue }
            let direction = (wall.end - wall.start) / length
            for end in [wall.start, wall.end] {
                var nearest: (index: Int, distance: Float)?
                for (index, group) in groups.enumerated() where !group.walls.contains(wallIndex) {
                    let distance = simd_distance(group.sum / Float(group.count), end)
                    if distance <= cornerJoinM, distance < (nearest?.distance ?? .infinity) {
                        nearest = (index: index, distance: distance)
                    }
                }
                if let index = nearest?.index {
                    groups[index].sum += end
                    groups[index].count += 1
                    groups[index].walls.insert(wallIndex)
                    groups[index].directions.append(direction)
                } else {
                    groups.append((sum: end, count: 1, walls: [wallIndex], directions: [direction]))
                }
            }
        }
        return groups.filter { group in
            guard group.count >= 2 else { return false }
            for i in 0..<group.directions.count {
                for j in (i + 1)..<group.directions.count where abs(simd_dot(group.directions[i], group.directions[j])) < cornerMinTurnCos {
                    return true
                }
            }
            return false
        }.map { group in
            let point = group.sum / Float(group.count)
            return ScanCoverageCorner(point: point, seen: near(meshWall, point, radius: cornerMatchRadiusCells))
        }
    }

    static func near(_ cells: Set<CoverageCell>, _ point: SIMD2<Float>, radius: Int32) -> Bool {
        let base = cell(point)
        for dx in -radius...radius {
            for dz in -radius...radius where cells.contains(CoverageCell(x: base.x + dx, z: base.z + dz)) {
                return true
            }
        }
        return false
    }

    static func touches(_ cells: Set<CoverageCell>, from a: SIMD2<Float>, to b: SIMD2<Float>, radius: Int32 = wallMatchRadiusCells) -> Bool {
        guard !cells.isEmpty else { return false }
        let samples = max(2, Int((simd_distance(a, b) / cellM).rounded(.up)) + 1)
        var hits = 0
        for index in 0..<samples where near(cells, a + (b - a) * (Float(index) / Float(samples - 1)), radius: radius) {
            hits += 1
        }
        return Double(hits) >= Double(samples) * stripSeenFraction
    }

    func snapshot(cameraTransform: simd_float4x4?, path: [SIMD2<Float>], walls: [ScanCoverageWall] = [], roomAreaM2: Double? = nil, stairs: [ScanCoverageStair] = [], skipFloorNear: [SIMD2<Float>] = []) -> ScanCoverageSnapshot {
        var snapshot = ScanCoverageSnapshot()
        var ceiling: Set<CoverageCell> = []
        var wallTop: [CoverageCell: CoverageExtreme] = [:]
        var otherTop: [CoverageCell: CoverageExtreme] = [:]
        var otherLow: [CoverageCell: CoverageExtreme] = [:]
        var ceilingLow: [CoverageCell: CoverageExtreme] = [:]
        for cells in anchors.values {
            if !walls.isEmpty {
                for (cell, extreme) in cells.wallTop { wallTop[cell] = CoverageExtreme.merged(wallTop[cell], extreme) }
                for (cell, extreme) in cells.otherTop { otherTop[cell] = CoverageExtreme.merged(otherTop[cell], extreme) }
                for (cell, extreme) in cells.otherLow { otherLow[cell] = CoverageExtreme.merged(otherLow[cell], extreme) }
                for (cell, extreme) in cells.ceilingLow { ceilingLow[cell] = CoverageExtreme.merged(ceilingLow[cell], extreme) }
            }
            snapshot.floor.formUnion(cells.floor)
            snapshot.wall.formUnion(cells.wall)
            snapshot.furniture.formUnion(cells.furniture)
            ceiling.formUnion(cells.ceiling)
        }
        let reference = floorReference()
        let floorY = reference.y
        let flat = reference.flat
        var lowerLevel: Set<CoverageCell> = []
        if let floorY {
            for (cell, y) in reference.cellHeights where abs(y - floorY) > Self.sameFloorToleranceM {
                snapshot.floor.remove(cell)
                if y < floorY { lowerLevel.insert(cell) }
            }
        }
        if let floorY {
            for (cell, y) in flat {
                if abs(y - floorY) <= Self.unclassifiedFloorToleranceM {
                    snapshot.floor.insert(cell)
                } else if y - floorY >= Self.fallbackCeilingAboveFloorM {
                    ceiling.insert(cell)
                }
            }
        }
        snapshot.ceilingSeen = !ceiling.isEmpty
        let earlierWall = contextWall(floorY: floorY)
        snapshot.stairs = stairs.reduce(into: Set<CoverageCell>()) { $0.formUnion($1.cells()) }.union(Self.dilated(lowerLevel))
        snapshot.missing = ceiling.subtracting(snapshot.floor).subtracting(snapshot.wall).subtracting(snapshot.furniture).subtracting(earlierWall).subtracting(snapshot.stairs)
        let stairsM2 = stairs.reduce(0) { $0 + $1.areaM2 }
        let floorUnderCeiling = ceiling.subtracting(snapshot.wall).subtracting(earlierWall).subtracting(snapshot.stairs)
        snapshot.floorPercent = Self.floorPercent(
            seenCells: snapshot.floor.union(snapshot.furniture).subtracting(snapshot.stairs).count,
            missingCells: snapshot.missing.count,
            ceilingSeen: snapshot.ceilingSeen,
            roomAreaM2: roomAreaM2.map { $0 - stairsM2 },
            seenUnderCeilingCells: floorUnderCeiling.intersection(snapshot.floor.union(snapshot.furniture)).count,
            floorUnderCeilingCells: floorUnderCeiling.count
        )
        if let floorY, !walls.isEmpty {
            let lowestCeiling = ceilingLow.compactMapValues { $0.robust }
            let floorSeen = snapshot.floor.subtracting(snapshot.furniture).subtracting(snapshot.stairs).subtracting(snapshot.wall).subtracting(earlierWall)
            let unmeasured = floorSeen.filter { lowestCeiling[$0] == nil }.count
            snapshot.headroomShare = Self.headroomShare(cells: floorUnderCeiling, ceilingLow: lowestCeiling, floorY: floorY, unmeasuredFloorCells: unmeasured)
            if snapshot.headroomShare != nil {
                snapshot.headroomGrid = Self.headroomGrid(cells: floorUnderCeiling, ceilingLow: lowestCeiling, floorY: floorY)
            }
        }
        let matchWall = snapshot.wall.union(earlierWall)
        snapshot.wallStrips = Self.strips(for: walls, meshWall: matchWall)
        snapshot.corners = Self.corners(for: walls, meshWall: matchWall)
        snapshot.ceilingEdges = Self.ceilingEdges(for: walls, ceiling: ceiling)
        snapshot.wallTops = Self.wallTops(for: walls, wallTop: wallTop.compactMapValues { $0.robust }, otherTop: Self.tallOtherTops(top: otherTop.compactMapValues { $0.robust }, low: otherLow.compactMapValues { $0.robust }), ceilingLow: ceilingLow.compactMapValues { $0.robust }, floorY: floorY)
        if let floorY {
            snapshot.tallWalls = walls.contains { ($0.topY ?? -.infinity) - floorY > Self.tallRoomM }
        }
        snapshot.path = path
        if let cameraTransform {
            let cameraPose = Self.pose(cameraTransform)
            snapshot.camera = cameraPose.position
            snapshot.cameraForward = cameraPose.forward
            snapshot.hint = Self.bestHint(snapshot, skipFloorNear: skipFloorNear)
        }
        return snapshot
    }

    static func headroomGrid(cells: Set<CoverageCell>, ceilingLow: [CoverageCell: Float], floorY: Float) -> HeadroomGrid? {
        var rows: [[Int]] = []
        for cell in cells.sorted(by: { $0.x != $1.x ? $0.x < $1.x : $0.z < $1.z }) {
            guard let top = ceilingLow[cell] else { continue }
            rows.append([Int(cell.x), Int(cell.z), top - floorY >= headroomM ? 1 : 0])
        }
        return rows.isEmpty ? nil : HeadroomGrid(cellM: Double(cellM), cells: rows).limited(to: maximumHeadroomCells)
    }

    static func headroomShare(cells: Set<CoverageCell>, ceilingLow: [CoverageCell: Float], floorY: Float, unmeasuredFloorCells: Int = 0) -> Double? {
        var measured = 0
        var high = 0
        for cell in cells {
            guard let top = ceilingLow[cell] else { continue }
            measured += 1
            if top - floorY >= headroomM {
                high += 1
            }
        }
        guard measured >= minimumHeadroomCells else { return nil }
        let unknown = Double(unmeasuredFloorCells) / Double(measured + unmeasuredFloorCells)
        guard unknown <= maximumUnknownHeadroomShare else { return nil }
        return Double(high) / Double(measured)
    }

    static func bestHint(_ snapshot: ScanCoverageSnapshot, skipFloorNear: [SIMD2<Float>]) -> ScanCoverageHint? {
        guard let camera = snapshot.camera else { return nil }
        return hint(missing: snapshot.missing, camera: camera, forward: snapshot.cameraForward, skipNear: skipFloorNear)
            ?? cornerHint(snapshot.corners, camera: camera, forward: snapshot.cameraForward)
            ?? wallHint(snapshot.wallStrips, camera: camera, forward: snapshot.cameraForward)
            ?? wallHint(snapshot.wallTops, camera: camera, forward: snapshot.cameraForward, target: .wallTop)
            ?? wallHint(snapshot.ceilingEdges, camera: camera, forward: snapshot.cameraForward, target: .ceilingEdge)
    }

    static func pose(_ transform: simd_float4x4) -> (position: SIMD2<Float>, forward: SIMD2<Float>?) {
        let position = SIMD2<Float>(transform.columns.3.x, transform.columns.3.z)
        let back = SIMD2<Float>(transform.columns.2.x, transform.columns.2.z)
        return (position, simd_length(back) > 0.01 ? -simd_normalize(back) : nil)
    }

    static func moved(_ snapshot: ScanCoverageSnapshot, to transform: simd_float4x4) -> ScanCoverageSnapshot {
        var result = snapshot
        let cameraPose = Self.pose(transform)
        result.camera = cameraPose.position
        result.cameraForward = cameraPose.forward
        if let hint = snapshot.hint {
            if let forward = cameraPose.forward {
                result.hint = ScanCoverageHint(target: hint.target, direction: direction(to: hint.center, camera: cameraPose.position, forward: forward), distanceM: simd_distance(hint.center, cameraPose.position), center: hint.center, cells: hint.cells)
            } else {
                result.hint = nil
            }
        }
        return result
    }

    static func floorPercent(seenCells: Int, missingCells: Int, ceilingSeen: Bool, roomAreaM2: Double?, seenUnderCeilingCells: Int = 0, floorUnderCeilingCells: Int = 0) -> Double? {
        let underCeiling = ceilingSeen ? Double(seenCells + missingCells) : 0
        let area = roomAreaM2 ?? 0
        let room = area.isFinite && area > 0 ? area / cellAreaM2 : 0
        let total = underCeiling > 0 && underCeiling >= room * roomAreaTrustFraction ? underCeiling : max(underCeiling, room)
        guard total > 0 else { return nil }
        var percent = min(100, Double(seenCells) / total * 100)
        if ceilingSeen, floorUnderCeilingCells > 0, Double(floorUnderCeilingCells) >= room * underCeilingFloorFraction {
            let scanned = Double(min(seenUnderCeilingCells, floorUnderCeilingCells)) / Double(floorUnderCeilingCells) * 100
            percent = max(percent, scanned)
        }
        return percent
    }

    static func fallbackFloorHeight(_ heights: [Float]) -> Float? {
        guard heights.count >= fallbackFloorMinCells else { return nil }
        let sorted = heights.sorted()
        return sorted[sorted.count * 5 / 100]
    }

    static func largestCluster(_ cells: Set<CoverageCell>) -> [CoverageCell] {
        clusters(cells).first ?? []
    }

    static func clusters(_ cells: Set<CoverageCell>) -> [[CoverageCell]] {
        var remaining = cells
        var found: [(cells: [CoverageCell], first: CoverageCell)] = []
        while let start = remaining.first {
            remaining.remove(start)
            var cluster = [start]
            var index = 0
            while index < cluster.count {
                let current = cluster[index]
                index += 1
                for (dx, dz) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let next = CoverageCell(x: current.x + Int32(dx), z: current.z + Int32(dz))
                    if remaining.remove(next) != nil {
                        cluster.append(next)
                    }
                }
            }
            let first = cluster.min(by: lessCell) ?? start
            found.append((cells: cluster, first: first))
        }
        return found
            .sorted { $0.cells.count != $1.cells.count ? $0.cells.count > $1.cells.count : lessCell($0.first, $1.first) }
            .map { $0.cells }
    }

    static func lessCell(_ a: CoverageCell, _ b: CoverageCell) -> Bool {
        a.x != b.x ? a.x < b.x : a.z < b.z
    }

    static func direction(to target: SIMD2<Float>, camera: SIMD2<Float>, forward: SIMD2<Float>) -> ScanCoverageHint.Direction {
        let right = SIMD2<Float>(-forward.y, forward.x)
        let toTarget = target - camera
        let ahead = simd_dot(toTarget, forward)
        let side = simd_dot(toTarget, right)
        if ahead >= abs(side) { return .ahead }
        if -ahead >= abs(side) { return .behind }
        return side > 0 ? .right : .left
    }

    static func cornerHint(_ corners: [ScanCoverageCorner], camera: SIMD2<Float>, forward: SIMD2<Float>?) -> ScanCoverageHint? {
        guard let forward,
              let target = corners.filter({ !$0.seen }).min(by: { simd_distance($0.point, camera) < simd_distance($1.point, camera) }) else { return nil }
        return ScanCoverageHint(target: .corner, direction: direction(to: target.point, camera: camera, forward: forward), distanceM: simd_distance(target.point, camera), center: target.point)
    }

    static func wallHint(_ strips: [ScanCoverageWallStrip], camera: SIMD2<Float>, forward: SIMD2<Float>?, target kind: ScanCoverageHint.Target = .wall) -> ScanCoverageHint? {
        guard let forward else { return nil }
        let targets = strips.filter { !$0.seen }.map { ($0.start + $0.end) / 2 }
        guard let target = targets.min(by: { simd_distance($0, camera) < simd_distance($1, camera) }) else { return nil }
        return ScanCoverageHint(target: kind, direction: direction(to: target, camera: camera, forward: forward), distanceM: simd_distance(target, camera), center: target)
    }

    static func hint(missing: Set<CoverageCell>, camera: SIMD2<Float>, forward: SIMD2<Float>?, skipNear: [SIMD2<Float>] = []) -> ScanCoverageHint? {
        guard let forward, missing.count >= hintMinCells else { return nil }
        for cluster in clusters(missing) {
            guard cluster.count >= hintMinCells else { return nil }
            let target = cluster.reduce(SIMD2<Float>(0, 0)) { $0 + center($1) } / Float(cluster.count)
            if skipNear.contains(where: { simd_distance($0, target) <= floorHintSkipM }) { continue }
            return ScanCoverageHint(direction: direction(to: target, camera: camera, forward: forward), distanceM: simd_distance(target, camera), center: target, cells: cluster.count)
        }
        return nil
    }
}

struct LidarLiveCoverage: Codable, Equatable {
    var cellM: Double
    var floorSeenM2: Double
    var floorMissingM2: Double
    var floorPercent: Double?
    var wallCells: Int
    var furnitureCells: Int
    var wallSeenPercent: Double?
    var wallMissingM: Double?
    var cornersSeen: Int?
    var cornersTotal: Int?
    var ceilingSeen: Bool?
    var oneSidedCells: Int?
    var ceilingEdgeSeenPercent: Double?
    var wallTopMissingM: Double?
    var ambientMedian: Double?
    var ambientMin: Double?
    var headroomPercent: Double?

    enum CodingKeys: String, CodingKey {
        case cellM = "cell_m"
        case floorSeenM2 = "floor_seen_m2"
        case floorMissingM2 = "floor_missing_under_ceiling_m2"
        case floorPercent = "floor_percent"
        case wallCells = "wall_cells"
        case furnitureCells = "furniture_cells"
        case wallSeenPercent = "wall_seen_percent"
        case wallMissingM = "wall_missing_m"
        case cornersSeen = "corners_seen"
        case cornersTotal = "corners_total"
        case ceilingSeen = "ceiling_seen"
        case oneSidedCells = "one_sided_cells"
        case ceilingEdgeSeenPercent = "ceiling_edge_seen_percent"
        case wallTopMissingM = "wall_top_missing_m"
        case ambientMedian = "ambient_median"
        case ambientMin = "ambient_min"
        case headroomPercent = "headroom_1_5m_percent"
    }

    init(_ snapshot: ScanCoverageSnapshot, ambient: [Float] = []) {
        cellM = Double(ScanCoverageGrid.cellM)
        ambientMedian = CoverageExtreme.median(ambient).map { Double($0) }
        ambientMin = ambient.min().map { Double($0) }
        floorSeenM2 = snapshot.floorSeenM2
        floorMissingM2 = snapshot.floorMissingM2
        floorPercent = snapshot.floorPercent
        wallCells = snapshot.wall.count
        furnitureCells = snapshot.furniture.count
        wallSeenPercent = snapshot.wallPercent
        wallMissingM = snapshot.wallStrips.isEmpty ? nil : snapshot.wallMissingM
        cornersSeen = snapshot.corners.isEmpty ? nil : snapshot.cornersSeen
        cornersTotal = snapshot.corners.isEmpty ? nil : snapshot.corners.count
        ceilingSeen = snapshot.ceilingSeen
        oneSidedCells = snapshot.oneSided.count
        ceilingEdgeSeenPercent = snapshot.ceilingEdgePercent
        wallTopMissingM = snapshot.wallTops.isEmpty ? nil : snapshot.wallTopMissingM
        headroomPercent = snapshot.headroomShare.map { $0 * 100 }
    }
}

struct ScanCoverageMeshCopy: Sendable {
    var transform: simd_float4x4
    var vertices: Data
    var vertexStride: Int
    var vertexCount: Int
    var indices: Data
    var bytesPerIndex: Int
    var faceCount: Int
    var classes: Data
    var classStride: Int
    var classCount: Int

    func faces() -> [ScanCoverageFace] {
        guard vertexStride >= 12, bytesPerIndex == 2 || bytesPerIndex == 4, vertexCount >= 0, faceCount >= 0,
              vertices.count >= vertexStride * vertexCount,
              indices.count >= faceCount * 3 * bytesPerIndex,
              classStride >= 1, classes.count >= classStride * classCount else { return [] }
        var result: [ScanCoverageFace] = []
        result.reserveCapacity(faceCount)
        vertices.withUnsafeBytes { vertexBytes in
            indices.withUnsafeBytes { indexBytes in
                classes.withUnsafeBytes { classBytes in
                    func point(_ face: Int, _ corner: Int) -> SIMD3<Float>? {
                        let byteOffset = (face * 3 + corner) * bytesPerIndex
                        let index = bytesPerIndex == 4
                            ? Int(indexBytes.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self))
                            : Int(indexBytes.loadUnaligned(fromByteOffset: byteOffset, as: UInt16.self))
                        guard index < vertexCount else { return nil }
                        let base = index * vertexStride
                        let world = transform * SIMD4<Float>(
                            vertexBytes.loadUnaligned(fromByteOffset: base, as: Float.self),
                            vertexBytes.loadUnaligned(fromByteOffset: base + 4, as: Float.self),
                            vertexBytes.loadUnaligned(fromByteOffset: base + 8, as: Float.self),
                            1
                        )
                        return SIMD3<Float>(world.x, world.y, world.z)
                    }
                    for face in 0..<faceCount {
                        guard let a = point(face, 0), let b = point(face, 1), let c = point(face, 2) else { continue }
                        let normal = simd_cross(b - a, c - a)
                        let length = simd_length(normal)
                        let normalY = length > 0 ? normal.y / length : 0
                        let classValue: UInt8 = face < classCount ? classBytes.loadUnaligned(fromByteOffset: face * classStride, as: UInt8.self) : 0
                        let center = (a + b + c) / 3
                        result.append(ScanCoverageFace(center: center, normalY: normalY, classification: classValue))
                        let longest = max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
                        if longest > ScanCoverageGrid.cellM {
                            for corner in [a, b, c] {
                                result.append(ScanCoverageFace(center: corner + (center - corner) * 0.1, normalY: normalY, classification: classValue))
                            }
                        }
                    }
                }
            }
        }
        return result
    }
}

extension ScanCoverageMeshCopy {
    init?(anchor: ARMeshAnchor) {
        let geometry = anchor.geometry
        let vertices = geometry.vertices
        let faces = geometry.faces
        guard vertices.format == .float3, vertices.stride >= 12, faces.indexCountPerPrimitive == 3,
              faces.bytesPerIndex == 4 || faces.bytesPerIndex == 2 else { return nil }
        let vertexBytes = vertices.stride * vertices.count
        let indexBytes = faces.count * 3 * faces.bytesPerIndex
        guard vertices.offset >= 0, vertices.offset + vertexBytes <= vertices.buffer.length,
              indexBytes <= faces.buffer.length else { return nil }
        var classes = Data()
        var classStride = 1
        var classCount = 0
        if let classification = geometry.classification, classification.format == .uchar, classification.componentsPerVector == 1,
           classification.stride >= 1, classification.offset >= 0,
           classification.offset + classification.stride * classification.count <= classification.buffer.length {
            classes = Data(bytes: classification.buffer.contents().advanced(by: classification.offset), count: classification.stride * classification.count)
            classStride = classification.stride
            classCount = classification.count
        }
        self.init(
            transform: anchor.transform,
            vertices: Data(bytes: vertices.buffer.contents().advanced(by: vertices.offset), count: vertexBytes),
            vertexStride: vertices.stride,
            vertexCount: vertices.count,
            indices: Data(bytes: faces.buffer.contents(), count: indexBytes),
            bytesPerIndex: faces.bytesPerIndex,
            faceCount: faces.count,
            classes: classes,
            classStride: classStride,
            classCount: classCount
        )
    }
}

@MainActor
final class ScanCoverageTracker: ObservableObject {
    static let updateIntervalS: TimeInterval = LidarHeatPlan.normalCoverageIntervalS
    static let maxFacesPerBatch = 150_000
    static let pathSpacingM: Float = 0.25
    static let maxPathPoints = 2000
    static let maxDepthPatches = 240

    @Published private(set) var snapshot = ScanCoverageSnapshot()
    @Published private(set) var hasMesh = false
    @Published private(set) var roomIsDark = false
    private(set) var summary: LidarLiveCoverage?
    private(set) var roomHeadroomShare: Double?
    private(set) var roomHeadroomGrid: HeadroomGrid?

    private var grid = ScanCoverageGrid()
    private var views = CoverageViewMask()
    private var ambient: [Float] = []
    private var anchorKeys: [UUID: AnchorKey] = [:]
    private var earlierRoomKeys: [UUID: AnchorKey] = [:]
    private var path: [SIMD2<Float>] = []
    private var walls: [ScanCoverageWall] = []
    private var roomAreaM2: Double?
    private var stairs: [ScanCoverageStair] = []
    private var floorWatch = ScanCoverageFloorHintWatch()
    private var shownFloorPercent: Double?
    private var shownWallPercent: Double?
    private var lastUpdateAt: TimeInterval = -.infinity
    private var rotation = 0
    private var generation = 0
    private var isWorking = false
    private var work: Task<Void, Never>?
    private var latestCamera: simd_float4x4?
    private var depthPatchIds: [UUID] = []
    private var depthPatchSet: Set<UUID> = []
    private var depthUseLogged = false

    struct AnchorKey: Equatable, Sendable {
        let vertices: Int
        let faces: Int
        let positionMM: SIMD3<Int32>

        init(vertices: Int, faces: Int, position: SIMD3<Float>) {
            self.vertices = vertices
            self.faces = faces
            positionMM = SIMD3<Int32>(Self.millimetres(position.x), Self.millimetres(position.y), Self.millimetres(position.z))
        }

        init(_ anchor: ARMeshAnchor) {
            self.init(
                vertices: anchor.geometry.vertices.count,
                faces: anchor.geometry.faces.count,
                position: SIMD3<Float>(anchor.transform.columns.3.x, anchor.transform.columns.3.y, anchor.transform.columns.3.z)
            )
        }

        static func millimetres(_ value: Float) -> Int32 {
            guard value.isFinite else { return 0 }
            return Int32(max(-1_000_000_000, min(1_000_000_000, (value * 1000).rounded())))
        }
    }

    private enum JobSource: Sendable {
        case mesh(ScanCoverageMeshCopy)
        case depth([ScanCoverageFace])
    }

    private struct Job: Sendable {
        let id: UUID
        let key: AnchorKey
        let source: JobSource
    }

    private struct Done: Sendable {
        let id: UUID
        let key: AnchorKey
        let cells: ScanCoverageGrid.AnchorCells
    }

    func startRoom() {
        work?.cancel()
        work = nil
        latestCamera = nil
        roomHeadroomShare = nil
        roomHeadroomGrid = nil
        generation += 1
        earlierRoomKeys.merge(anchorKeys) { _, latest in latest }
        let earlierWalls = grid.roomContext()
        grid = ScanCoverageGrid()
        grid.contextWalls = earlierWalls
        views.reset()
        ambient = []
        anchorKeys = [:]
        path = []
        walls = []
        roomAreaM2 = nil
        stairs = []
        floorWatch = ScanCoverageFloorHintWatch()
        shownFloorPercent = nil
        shownWallPercent = nil
        lastUpdateAt = -.infinity
        rotation = 0
        isWorking = false
        snapshot = ScanCoverageSnapshot()
        hasMesh = false
        roomIsDark = false
        summary = nil
        depthPatchIds = []
        depthPatchSet = []
        depthUseLogged = false
    }

    func updateWalls(_ walls: [ScanCoverageWall], stairs: [ScanCoverageStair] = [], roomAreaM2: Double?) {
        self.walls = walls
        self.stairs = stairs
        self.roomAreaM2 = roomAreaM2
    }

    func gapReport() -> ScanGapReport {
        ScanGapReport(snapshot, roomIsDark: roomIsDark)
    }

    func finishRoom() -> LidarLiveCoverage? {
        work?.cancel()
        work = nil
        generation += 1
        isWorking = false
        roomHeadroomShare = nil
        roomHeadroomGrid = nil
        guard hasMesh else { return summary }
        if !depthPatchSet.isEmpty {
            DiagnosticsLog.shared.record("Room coverage numbers come from LiDAR depth (\(depthPatchIds.count) depth pieces): ARKit gave no mesh for this room", category: .state)
        }
        var finished = grid.snapshot(cameraTransform: latestCamera, path: path, walls: walls, roomAreaM2: roomAreaM2, stairs: stairs, skipFloorNear: floorWatch.skipped)
        finished.oneSided = views.oneSided(in: finished.wall.union(finished.furniture))
        snapshot = finished
        roomHeadroomShare = finished.headroomShare
        roomHeadroomGrid = finished.headroomGrid
        summary = LidarLiveCoverage(finished, ambient: ambient)
        return summary
    }

    func ingest(frame: ARFrame, meshAnchors: [ARMeshAnchor], intervalS: TimeInterval = ScanCoverageTracker.updateIntervalS) {
        recordPath(frame)
        if let intensity = frame.lightEstimate?.ambientIntensity {
            if ambient.count < Self.maxAmbientSamples { ambient.append(Float(intensity)) }
            let dark = Self.isDark(ambientIntensity: Double(intensity), wasDark: roomIsDark)
            if dark != roomIsDark { roomIsDark = dark }
        }
        latestCamera = frame.camera.transform
        guard !isWorking, frame.timestamp - lastUpdateAt >= intervalS else { return }
        lastUpdateAt = frame.timestamp
        var current: [(anchor: ARMeshAnchor, key: AnchorKey)] = []
        for anchor in meshAnchors {
            let key = AnchorKey(anchor)
            if let earlier = earlierRoomKeys[anchor.identifier] {
                if earlier == key { continue }
                earlierRoomKeys.removeValue(forKey: anchor.identifier)
            }
            current.append((anchor: anchor, key: key))
        }
        let ids = Set(current.map(\.anchor.identifier))
        guard !current.isEmpty else {
            grid.keepOnly(depthPatchSet)
            anchorKeys = [:]
            if ingestDepth(frame) { return }
            if hasMesh, depthPatchSet.isEmpty {
                hasMesh = false
                snapshot = ScanCoverageSnapshot()
                DiagnosticsLog.shared.record("Coverage map hidden: the session reported no new LiDAR mesh for this room (\(meshAnchors.count) mesh pieces, all from an earlier room or none)", category: .state)
            }
            return
        }
        if !depthPatchSet.isEmpty {
            DiagnosticsLog.shared.record("Coverage map: LiDAR mesh arrived, the map built from depth is replaced by the mesh (\(depthPatchIds.count) depth pieces dropped)", category: .state)
            depthPatchIds = []
            depthPatchSet = []
        }
        grid.keepOnly(ids)
        anchorKeys = anchorKeys.filter { ids.contains($0.key) }
        var unseen: [(anchor: ARMeshAnchor, key: AnchorKey)] = []
        var changed: [(anchor: ARMeshAnchor, key: AnchorKey)] = []
        for item in current {
            if anchorKeys[item.anchor.identifier] == nil {
                unseen.append(item)
            } else if anchorKeys[item.anchor.identifier] != item.key {
                changed.append(item)
            }
        }
        if !changed.isEmpty {
            let start = rotation % changed.count
            changed = Array(changed[start...] + changed[..<start])
        }
        var jobs: [Job] = []
        var facesLeft = Self.maxFacesPerBatch
        for item in unseen + changed {
            if !jobs.isEmpty, item.key.faces > facesLeft { break }
            guard let mesh = ScanCoverageMeshCopy(anchor: item.anchor) else {
                grid.set(item.anchor.identifier, cells: ScanCoverageGrid.AnchorCells())
                anchorKeys[item.anchor.identifier] = item.key
                continue
            }
            jobs.append(Job(id: item.anchor.identifier, key: item.key, source: .mesh(mesh)))
            facesLeft -= item.key.faces
        }
        startWork(jobs, frame: frame)
    }

    private func ingestDepth(_ frame: ARFrame) -> Bool {
        guard let faces = ScanCoverageDepth.faces(frame: frame) else { return false }
        let id = UUID()
        depthPatchIds.append(id)
        depthPatchSet.insert(id)
        if depthPatchIds.count > Self.maxDepthPatches {
            let dropped = depthPatchIds.removeFirst()
            depthPatchSet.remove(dropped)
            grid.keepOnly(depthPatchSet)
        }
        if !depthUseLogged {
            depthUseLogged = true
            DiagnosticsLog.shared.record("Coverage map built from LiDAR depth: ARKit gave no mesh for this room yet", category: .state)
        }
        let position = SIMD3<Float>(frame.camera.transform.columns.3.x, frame.camera.transform.columns.3.y, frame.camera.transform.columns.3.z)
        let key = AnchorKey(vertices: 0, faces: faces.count, position: position)
        startWork([Job(id: id, key: key, source: .depth(faces))], frame: frame)
        return true
    }

    private func startWork(_ jobs: [Job], frame: ARFrame) {
        let base = grid
        let walls = walls
        let roomAreaM2 = roomAreaM2
        let stairs = stairs
        let skipFloorNear = floorWatch.skipped
        let path = path
        let transform = frame.camera.transform
        let generation = generation
        isWorking = true
        work = Task.detached(priority: .userInitiated) { [weak self] in
            let workStarted = LidarWorkMeter.threadSeconds()
            var working = base
            var done: [Done] = []
            for job in jobs {
                if Task.isCancelled { return }
                let faces: [ScanCoverageFace]
                switch job.source {
                case .mesh(let mesh):
                    faces = mesh.faces()
                case .depth(let depthFaces):
                    faces = depthFaces
                }
                let cells = ScanCoverageGrid.cells(from: faces)
                working.set(job.id, cells: cells)
                done.append(Done(id: job.id, key: job.key, cells: cells))
            }
            if Task.isCancelled { return }
            let snapshot = working.snapshot(cameraTransform: transform, path: path, walls: walls, roomAreaM2: roomAreaM2, stairs: stairs, skipFloorNear: skipFloorNear)
            LidarWorkMeter.shared.add(.coverage, since: workStarted)
            await self?.apply(done, snapshot: snapshot, generation: generation)
        }
    }

    private func apply(_ done: [Done], snapshot: ScanCoverageSnapshot, generation: Int) {
        guard generation == self.generation else { return }
        isWorking = false
        work = nil
        for item in done {
            grid.set(item.id, cells: item.cells)
            if !depthPatchSet.contains(item.id) {
                anchorKeys[item.id] = item.key
            }
        }
        rotation += done.count
        var current = latestCamera.map { ScanCoverageGrid.moved(snapshot, to: $0) } ?? snapshot
        if floorWatch.update(current.hint, at: ProcessInfo.processInfo.systemUptime) {
            current.hint = ScanCoverageGrid.bestHint(current, skipFloorNear: floorWatch.skipped)
        }
        current.measuredFloorPercent = current.floorPercent
        shownFloorPercent = ScanCoverageGrid.steady(current.floorPercent, shown: shownFloorPercent)
        current.floorPercent = shownFloorPercent
        shownWallPercent = ScanCoverageGrid.steady(current.wallPercent, shown: shownWallPercent)
        current.wallPercentAtLeast = shownWallPercent
        if let camera = current.camera {
            views.observe(current.wall.union(current.furniture), camera: camera, forward: current.cameraForward)
        }
        current.oneSided = views.oneSided(in: current.wall.union(current.furniture))
        self.snapshot = current
        hasMesh = !current.isEmpty
        summary = hasMesh ? LidarLiveCoverage(current, ambient: ambient) : summary
    }

    private func recordPath(_ frame: ARFrame) {
        guard case .normal = frame.camera.trackingState else { return }
        let position = SIMD2<Float>(frame.camera.transform.columns.3.x, frame.camera.transform.columns.3.z)
        if let last = path.last, simd_distance(last, position) < Self.pathSpacingM { return }
        path.append(position)
        if path.count > Self.maxPathPoints {
            path = Self.thinned(path)
        }
    }

    static let maxAmbientSamples = 4000
    static let darkIntensityBelow = 200.0
    static let brightIntensityAbove = 350.0

    nonisolated static func isDark(ambientIntensity: Double, wasDark: Bool) -> Bool {
        wasDark ? ambientIntensity < brightIntensityAbove : ambientIntensity < darkIntensityBelow
    }

    nonisolated static func thinned(_ path: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard let last = path.last else { return path }
        var result = stride(from: 0, to: path.count, by: 2).map { path[$0] }
        if result.last != last { result.append(last) }
        return result
    }
}
