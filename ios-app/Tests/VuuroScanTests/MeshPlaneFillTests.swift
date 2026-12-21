import XCTest
import simd
@testable import VuuroScan

final class MeshPlaneFillTests: XCTestCase {
    private func floorBox() -> LidarRoomBox {
        LidarRoomBox(kind: "floor", category: "floor", transform: [], dimensions: [], corners: [[0, 0, 0], [2, 0, 0], [2, 0, 2], [0, 0, 2]])
    }

    private func floorPoints(hole: ClosedRange<Float>) -> [SIMD3<Float>] {
        var points: [SIMD3<Float>] = []
        for i in 0..<80 {
            for j in 0..<80 {
                let x = (Float(i) + 0.5) * 0.025
                let z = (Float(j) + 0.5) * 0.025
                if hole.contains(x) && hole.contains(z) { continue }
                points.append(SIMD3<Float>(x, 0, z))
            }
        }
        return points
    }

    func testAHoleInTheFloorIsFilledFacingUp() throws {
        let fill = MeshPlaneFill.fill(points: floorPoints(hole: 0.75...1.25), boxes: [floorBox()])
        XCTAssertGreaterThan(fill.floorCells, 0)
        XCTAssertLessThan(fill.floorCells, 400)
        XCTAssertEqual(fill.walls, 0)
        let piece = try XCTUnwrap(fill.piece)
        let v = piece.vertices
        let f = piece.faces.prefix(3).map(Int.init)
        let a = SIMD3<Float>(v[f[0] * 3], v[f[0] * 3 + 1], v[f[0] * 3 + 2])
        let b = SIMD3<Float>(v[f[1] * 3], v[f[1] * 3 + 1], v[f[1] * 3 + 2])
        let c = SIMD3<Float>(v[f[2] * 3], v[f[2] * 3 + 1], v[f[2] * 3 + 2])
        XCTAssertGreaterThan(simd_cross(b - a, c - a).y, 0)
        XCTAssertTrue(piece.classes.allSatisfy { $0 == DepthMeshFusion.floorClass })
        XCTAssertTrue(stride(from: 0, to: v.count, by: 3).allSatisfy { v[$0] > 0.5 && v[$0] < 1.5 && v[$0 + 2] > 0.5 && v[$0 + 2] < 1.5 })
    }

    func testAWholeFloorNeedsNoFill() {
        let fill = MeshPlaneFill.fill(points: floorPoints(hole: 5...6), boxes: [floorBox()])
        XCTAssertEqual(fill.floorCells, 0)
        XCTAssertNil(fill.piece)
    }

    func testAWallWithAGapIsFilledFacingIntoTheRoom() throws {
        var points = floorPoints(hole: 5...6)
        for i in 12..<68 {
            for k in 0..<100 {
                let x = (Float(i) + 0.5) * 0.025
                let y = 0.15 + Float(k) * 0.025
                if x > 0.8 && x < 1.2 && y > 1.0 && y < 1.5 { continue }
                points.append(SIMD3<Float>(x, y, 0))
            }
        }
        let fill = MeshPlaneFill.fill(points: points, boxes: [floorBox()])
        XCTAssertEqual(fill.walls, 1)
        XCTAssertGreaterThan(fill.wallCells, 0)
        let piece = try XCTUnwrap(fill.piece)
        let v = piece.vertices
        let f = piece.faces.prefix(3).map(Int.init)
        let a = SIMD3<Float>(v[f[0] * 3], v[f[0] * 3 + 1], v[f[0] * 3 + 2])
        let b = SIMD3<Float>(v[f[1] * 3], v[f[1] * 3 + 1], v[f[1] * 3 + 2])
        let c = SIMD3<Float>(v[f[2] * 3], v[f[2] * 3 + 1], v[f[2] * 3 + 2])
        XCTAssertGreaterThan(simd_cross(b - a, c - a).z, 0)
    }

    private let backing = MeshPlaneFill.backingM

    private func room() -> LidarRoomBox {
        LidarRoomBox(kind: "floor", category: "floor", transform: [], dimensions: [], corners: [[0, 0, 0], [4, 0, 0], [4, 0, 3], [0, 0, 3]])
    }

    private func door(height: Float, centreY: Float) -> LidarRoomBox {
        LidarRoomBox(kind: "door", category: "door", transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1.0, centreY, 0, 1], dimensions: [1.0, height, 0], corners: nil)
    }

    private func plane(_ origin: SIMD3<Float>, _ axisU: SIMD3<Float>, _ axisV: SIMD3<Float>, _ sizeU: Float, _ sizeV: Float, skip: (Float, Float) -> Bool = { _, _ in false }) -> [SIMD3<Float>] {
        var points: [SIMD3<Float>] = []
        for i in 0..<Int((sizeU / 0.02).rounded()) {
            for j in 0..<Int((sizeV / 0.02).rounded()) {
                let u = Float(i) * 0.02
                let v = Float(j) * 0.02
                if !skip(u, v) { points.append(origin + u * axisU + v * axisV) }
            }
        }
        return points
    }

    private func roomFloor() -> [SIMD3<Float>] {
        plane(.zero, SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 1), 4, 3)
    }

    private func wall(skip: (Float, Float) -> Bool) -> [SIMD3<Float>] {
        plane(.zero, SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), 4, 2.6, skip: skip)
    }

    private func triangles(_ fill: MeshPlaneFill.Fill, _ classId: UInt8) -> [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] {
        guard let piece = fill.piece else { return [] }
        let v = piece.vertices
        func point(_ index: UInt32) -> SIMD3<Float> {
            let i = Int(index) * 3
            return SIMD3<Float>(v[i], v[i + 1], v[i + 2])
        }
        return piece.classes.indices.compactMap { face in
            guard piece.classes[face] == classId else { return nil }
            return (point(piece.faces[face * 3]), point(piece.faces[face * 3 + 1]), point(piece.faces[face * 3 + 2]))
        }
    }

    private func frontWall(_ fill: MeshPlaneFill.Fill) -> [SIMD3<Float>] {
        triangles(fill, DepthMeshFusion.wallClass).map { ($0.0 + $0.1 + $0.2) / 3 }.filter { abs($0.z + backing) < 1e-4 }
    }

    func testTheBackingCoversTheWholeWallBehindTheMeshButNotTheDoor() {
        let points = roomFloor() + wall { u, v in (u > 2.0 && u < 2.04) || (u > 0.5 && u < 1.5 && v < 2.1) }
        let fill = MeshPlaneFill.fill(points: points, boxes: [room(), door(height: 2.1, centreY: 1.05)], backing: true)
        let front = frontWall(fill)
        XCTAssertFalse(front.isEmpty)
        XCTAssertTrue(front.contains { $0.x > 1.95 && $0.x < 2.1 && $0.y > 1.0 })
        XCTAssertTrue(front.contains { $0.x > 2.5 && $0.x < 3.5 && $0.y > 0.5 && $0.y < 2.0 })
        XCTAssertFalse(front.contains { $0.x > 0.6 && $0.x < 1.4 && $0.y < 2.0 })
    }

    func testAWideOpenPassageStaysOpenAndAShortEndIsClosed() {
        let points = roomFloor() + wall { u, _ in (u > 1.0 && u < 2.2) || u < 0.4 }
        let front = frontWall(MeshPlaneFill.fill(points: points, boxes: [room()], backing: true))
        XCTAssertFalse(front.contains { $0.x > 1.2 && $0.x < 2.0 })
        XCTAssertTrue(front.contains { $0.x < 0.3 })
    }

    func testAWideGapIsClosedBehindFurnitureButStaysOpenWhereTheCameraSawPastTheWall() {
        let points = roomFloor() + wall { u, _ in u > 0.8 && u < 3.2 }
        let fill = MeshPlaneFill.fill(points: points, boxes: [room()], backing: true) { cells in
            cells.map { MeshPlaneFill.SeenPast(through: $0.x < 2.0 ? 5 : 0, hit: 0) }
        }
        let front = frontWall(fill)
        XCTAssertFalse(front.contains { $0.x > 1.0 && $0.x < 1.9 })
        let shelf = front.filter { $0.x > 2.1 && $0.x < 3.1 }
        XCTAssertFalse(shelf.isEmpty)
        XCTAssertGreaterThan(shelf.map(\.y).max() ?? 0, 2.4)
        XCTAssertGreaterThan(fill.wallCellsBehindFurniture, 300)
    }

    func testWallSeenAboveATooTallDoorBoxIsBackedButTheOpenDoorwayIsNot() {
        let doorway: (Float, Float) -> Bool = { u, v in u > 0.5 && u < 1.5 && v < 2.1 }
        let points = roomFloor() + wall { u, v in doorway(u, v) || (u > 0.5 && u < 1.5 && v > 2.2 && v < 2.5) }
        let fill = MeshPlaneFill.fill(points: points, boxes: [room(), door(height: 2.6, centreY: 1.3)], backing: true) { cells in
            cells.map { doorway($0.x, $0.y) ? MeshPlaneFill.SeenPast(through: 6, hit: 0) : MeshPlaneFill.SeenPast(through: 0, hit: 6) }
        }
        let front = frontWall(fill)
        XCTAssertTrue(front.contains { $0.x > 0.6 && $0.x < 1.4 && $0.y > 2.25 && $0.y < 2.45 })
        XCTAssertFalse(front.contains { $0.x > 0.6 && $0.x < 1.4 && $0.y < 2.0 })
        XCTAssertGreaterThan(fill.doorCellsSeenSolid, 0)
    }

    private func gableProfile(_ u: Float) -> Float {
        2.0 + 0.8 * (1 - abs(u - 2) / 2)
    }

    private func gableWithNotches() -> [SIMD3<Float>] {
        let notch: (Float) -> Bool = { u in (u > 1.0 && u < 1.5) || (u > 2.5 && u < 2.9) }
        return roomFloor() + plane(.zero, SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), 4, 2.8) { u, v in v > self.gableProfile(u) || (notch(u) && v > 1.9) }
    }

    func testNarrowNotchesAtTheTopOfAGableWallAreClosedWithoutGoingPastTheSlope() {
        let fill = MeshPlaneFill.fill(points: gableWithNotches(), boxes: [room()], backing: true)
        let front = frontWall(fill)
        XCTAssertTrue(front.contains { $0.x > 1.2 && $0.x < 1.3 && $0.y > 2.2 })
        XCTAssertTrue(front.contains { $0.x > 2.65 && $0.x < 2.75 && $0.y > 2.2 })
        XCTAssertLessThan(front.map { $0.y - gableProfile($0.x) }.max() ?? 0, 0.2)
        XCTAssertGreaterThan(fill.wallTopNotchCells, 10)
    }

    func testANotchTheCameraSawThroughStaysOpen() {
        let fill = MeshPlaneFill.fill(points: gableWithNotches(), boxes: [room()], backing: true) { cells in
            cells.map { $0.x > 1.0 && $0.x < 1.5 && $0.y > 1.9 ? MeshPlaneFill.SeenPast(through: 6, hit: 0) : MeshPlaneFill.SeenPast(through: 0, hit: 6) }
        }
        let front = frontWall(fill)
        XCTAssertFalse(front.contains { $0.x > 1.2 && $0.x < 1.3 && $0.y > 2.2 })
        XCTAssertTrue(front.contains { $0.x > 2.65 && $0.x < 2.75 && $0.y > 2.2 })
    }

    func testDepthCountsAPointInFrontOfTheSurfaceAsSeenPastAndAPointOnItAsHit() {
        let view = MeshSeenPast.View(view: matrix_identity_float4x4, width: 100, height: 100, fx: 50, fy: 50, cx: 50, cy: 50, depth: [UInt16](repeating: 2000, count: 100), depthWidth: 10, depthHeight: 10)
        let counts = MeshSeenPast.counts([SIMD3<Float>(0, 0, -1), SIMD3<Float>(0, 0, -2), SIMD3<Float>(0, 0, -3), SIMD3<Float>(0, 0, 1), SIMD3<Float>(5, 0, -1)], views: [view, view])
        XCTAssertEqual(counts[0], MeshPlaneFill.SeenPast(through: 2, hit: 0))
        XCTAssertEqual(counts[1], MeshPlaneFill.SeenPast(through: 0, hit: 2))
        XCTAssertEqual(counts[2], MeshPlaneFill.SeenPast(through: 0, hit: 0))
        XCTAssertEqual(counts[3], MeshPlaneFill.SeenPast(through: 0, hit: 0))
        XCTAssertEqual(counts[4], MeshPlaneFill.SeenPast(through: 0, hit: 0))
        XCTAssertTrue(counts[0].open)
        XCTAssertFalse(counts[1].open)
    }

    func testTheBackingFloorFollowsASlantedOutlineExactly() {
        let angle = Float.pi / 6
        let turn: (SIMD2<Float>) -> SIMD2<Float> = { p in SIMD2<Float>(p.x * cos(angle) - p.y * sin(angle), p.x * sin(angle) + p.y * cos(angle)) + 0.013 }
        let back: (SIMD2<Float>) -> SIMD2<Float> = { p in
            let q = p - 0.013
            return SIMD2<Float>(q.x * cos(angle) + q.y * sin(angle), -q.x * sin(angle) + q.y * cos(angle))
        }
        let corners = [SIMD2<Float>(0, 0), SIMD2<Float>(4, 0), SIMD2<Float>(4, 3), SIMD2<Float>(0, 3)].map(turn)
        let box = LidarRoomBox(kind: "floor", category: "floor", transform: [], dimensions: [], corners: corners.map { [$0.x, 0, $0.y] })
        let floor = triangles(MeshPlaneFill.fill(points: [], boxes: [box], backing: true), DepthMeshFusion.floorClass)
        var area: Float = 0
        for (a, b, c) in floor {
            let cross: SIMD3<Float> = simd_cross(b - a, c - a)
            area += 0.5 * simd_length(cross)
        }
        XCTAssertEqual(area, 12, accuracy: 0.02)
        for (a, b, c) in floor {
            XCTAssertGreaterThan(simd_cross(b - a, c - a).y, 0)
            for point in [a, b, c] {
                let local = back(SIMD2<Float>(point.x, point.z))
                XCTAssertGreaterThan(local.x, -1e-3)
                XCTAssertGreaterThan(local.y, -1e-3)
                XCTAssertLessThan(local.x, 4 + 1e-3)
                XCTAssertLessThan(local.y, 3 + 1e-3)
            }
        }
    }
}
