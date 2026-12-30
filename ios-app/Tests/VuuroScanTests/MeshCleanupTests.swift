import XCTest
import simd
@testable import VuuroScan

final class MeshCleanupTests: XCTestCase {
    private let boxes = [
        LidarRoomBox(kind: "floor", category: "floor", transform: [], dimensions: [], corners: [[0, 0, 0], [4, 0, 0], [4, 0, 4], [0, 0, 4]])
    ]
    private var room: MeshCleanup.Room { MeshCleanup.Room(boxes: boxes) }

    private struct Sheet {
        var vertices: [Float] = []
        var faces: [UInt32] = []
        var classes: [UInt8] = []

        mutating func add(x: ClosedRange<Float>, z: ClosedRange<Float>, y: Float, classId: UInt8, steps: Int = 10) -> Range<Int> {
            let start = faces.count / 3
            let base = UInt32(vertices.count / 3)
            for i in 0...steps {
                for j in 0...steps {
                    let px = x.lowerBound + (x.upperBound - x.lowerBound) * Float(i) / Float(steps)
                    let pz = z.lowerBound + (z.upperBound - z.lowerBound) * Float(j) / Float(steps)
                    vertices.append(contentsOf: [px, y, pz])
                }
            }
            func at(_ i: Int, _ j: Int) -> UInt32 { base + UInt32(i * (steps + 1) + j) }
            for i in 0..<steps {
                for j in 0..<steps {
                    faces.append(contentsOf: [at(i, j), at(i, j + 1), at(i + 1, j + 1)])
                    faces.append(contentsOf: [at(i, j), at(i + 1, j + 1), at(i + 1, j)])
                    classes.append(contentsOf: [classId, classId])
                }
            }
            return start..<(faces.count / 3)
        }

        var part: MeshRawPart {
            MeshRawPart(
                vertices: vertices.withUnsafeBufferPointer { Data(buffer: $0) },
                vertexCount: vertices.count / 3,
                normals: nil,
                faces: faces.withUnsafeBufferPointer { Data(buffer: $0) },
                faceCount: faces.count / 3,
                classes: Data(classes),
                transform: matrix_identity_float4x4
            )
        }
    }

    func testTrianglesBelowTheFloorAreLeftOut() {
        var sheet = Sheet()
        let floor = sheet.add(x: 0...2, z: 0...2, y: 0, classId: 2)
        let below = sheet.add(x: 1...3, z: 1...3, y: -0.5, classId: 2)
        let result = MeshCleanup.keep(sheet.part, kept: Array(0..<(sheet.faces.count / 3)), room: room)
        XCTAssertEqual(result.removed.belowFloor, below.count)
        XCTAssertTrue(result.kept.allSatisfy { floor.contains($0) })
        XCTAssertGreaterThan(result.kept.count, floor.count * 9 / 10)
    }

    func testSmallLoosePiecesAreLeftOutButTheRoomStays() {
        var sheet = Sheet()
        let floor = sheet.add(x: 0...2, z: 0...2, y: 0, classId: 2)
        let small = sheet.add(x: 3...3.3, z: 3...3.3, y: 1, classId: 0)
        let result = MeshCleanup.keep(sheet.part, kept: Array(0..<(sheet.faces.count / 3)), room: room)
        XCTAssertEqual(result.removed.fragments, small.count)
        XCTAssertTrue(result.kept.allSatisfy { floor.contains($0) })
        XCTAssertGreaterThan(result.kept.count, floor.count * 9 / 10)
    }

    func testASmallThingStaysInTheDepthMesh() {
        var sheet = Sheet()
        _ = sheet.add(x: 0...2, z: 0...2, y: 0, classId: 2)
        let small = sheet.add(x: 3...3.3, z: 3...3.3, y: 1, classId: 0)
        let all = Array(0..<(sheet.faces.count / 3))
        let result = MeshCleanup.keep(sheet.part, kept: all, room: room, fused: true)
        XCTAssertEqual(result.removed.fragments, 0)
        XCTAssertEqual(result.removed.spurs, 0)
        let keptSet = Set(result.kept)
        XCTAssertGreaterThan(small.filter { keptSet.contains($0) }.count, small.count * 9 / 10)
    }

    func testPiecesOutsideTheRoomWallsAreLeftOutButNotAtAWindowOrFarAway() {
        XCTAssertFalse(room.isOutside(SIMD3<Float>(2, 1, 2)))
        XCTAssertFalse(room.isOutside(SIMD3<Float>(4.1, 1, 2)))
        XCTAssertTrue(room.isOutside(SIMD3<Float>(4.4, 1, 2)))
        XCTAssertFalse(room.isOutside(SIMD3<Float>(5.5, 1, 2)))
        let window = LidarRoomBox(kind: "window", category: "window", transform: [0, 0, 1, 0, 0, 1, 0, 0, -1, 0, 0, 0, 4, 1, 2, 1], dimensions: [1, 1, 0])
        let withWindow = MeshCleanup.Room(boxes: boxes + [window])
        XCTAssertFalse(withWindow.isOutside(SIMD3<Float>(4.4, 1, 2)))
        XCTAssertTrue(withWindow.isOutside(SIMD3<Float>(4.4, 1, 3.5)))
        XCTAssertFalse(MeshCleanup.Room(boxes: []).isOutside(SIMD3<Float>(9, 1, 9)))
        var sheet = Sheet()
        let floor = sheet.add(x: 0...2, z: 0...2, y: 0, classId: 2)
        let outside = sheet.add(x: 4.3...4.8, z: 1...1.5, y: 1, classId: 0)
        let result = MeshCleanup.keep(sheet.part, kept: Array(0..<(sheet.faces.count / 3)), room: room)
        XCTAssertEqual(result.removed.outsideRoom, outside.count)
        XCTAssertTrue(result.kept.allSatisfy { floor.contains($0) })
    }

    func testASmallPieceHangingOnAThinStripIsLeftOut() {
        var sheet = Sheet()
        let floor = sheet.add(x: 0...2, z: 0...2, y: 0, classId: 2)
        let floorBase = UInt32(0)
        let small = sheet.add(x: 2.4...2.7, z: 0.9...1.2, y: 0, classId: 0, steps: 6)
        let smallBase = UInt32(121)
        let p0 = floorBase + 10 * 11 + 5
        let q0 = floorBase + 10 * 11 + 6
        let p2 = smallBase + 2
        let q2 = smallBase + 3
        let p1 = UInt32(sheet.vertices.count / 3)
        sheet.vertices.append(contentsOf: [2.2, 0, 1.0])
        let q1 = p1 + 1
        sheet.vertices.append(contentsOf: [2.2, 0, 1.1])
        let strip = (sheet.faces.count / 3)..<(sheet.faces.count / 3 + 4)
        sheet.faces.append(contentsOf: [p0, p1, q1, p0, q1, q0, p1, p2, q2, p1, q2, q1])
        sheet.classes.append(contentsOf: [0, 0, 0, 0])
        let all = Array(0..<(sheet.faces.count / 3))
        XCTAssertEqual(MeshCleanup.pieceKeep(faces: sheet.faces, world: MeshCleanup.worldPoints(sheet.part), kept: all).count, all.count)
        XCTAssertTrue(Set(strip).isSubset(of: Set(MeshCleanup.spurKeep(faces: sheet.faces, kept: all))))
        let result = MeshCleanup.keep(sheet.part, kept: all, room: room)
        XCTAssertTrue(result.kept.allSatisfy { !small.contains($0) })
        XCTAssertGreaterThanOrEqual(result.removed.bridged, small.count - 4)
        XCTAssertGreaterThanOrEqual(result.kept.filter { floor.contains($0) }.count, floor.count - 4)
        XCTAssertLessThanOrEqual(result.kept.filter { strip.contains($0) }.count, 2)
    }

    func testThinSpursArePeeledButAWholeSheetStays() {
        let faces: [UInt32] = [0, 1, 2, 1, 3, 2, 3, 4, 2]
        XCTAssertEqual(MeshCleanup.spurKeep(faces: faces, kept: [0, 1, 2]), [])
        var sheet = Sheet()
        let floor = sheet.add(x: 0...2, z: 0...2, y: 0, classId: 2)
        let kept = MeshCleanup.spurKeep(faces: sheet.faces, kept: Array(floor))
        XCTAssertGreaterThan(kept.count, floor.count * 9 / 10)
    }

    func testAWallFacingOutOfTheRoomIsLeftOut() {
        XCTAssertTrue(room.isOutwardWall(centre: SIMD3<Float>(2, 1, 0.1), normal: SIMD3<Float>(0, 0, -1)))
        XCTAssertFalse(room.isOutwardWall(centre: SIMD3<Float>(2, 1, 0.1), normal: SIMD3<Float>(0, 0, 1)))
        XCTAssertFalse(room.isOutwardWall(centre: SIMD3<Float>(2, 1, 2), normal: SIMD3<Float>(0, 0, -1)))
    }

    func testFloorPointsNearTheFloorAreMadeFlat() {
        var sheet = Sheet()
        _ = sheet.add(x: 0.5...3.5, z: 0.5...3.5, y: 0, classId: 2)
        for index in stride(from: 1, to: sheet.vertices.count, by: 3) {
            sheet.vertices[index] = (index / 3) % 2 == 0 ? 0.01 : -0.01
        }
        let kept = Array(0..<(sheet.faces.count / 3))
        let flat = MeshCleanup.snapFlat([sheet.part], kept: [kept], boxes: boxes, room: room)
        XCTAssertEqual(flat.planes, 1)
        XCTAssertEqual(flat.snapped, sheet.vertices.count / 3)
        let world = MeshCleanup.worldPoints(flat.parts[0])
        let level = world[0].y
        XCTAssertTrue(world.allSatisfy { abs($0.y - level) < 1e-5 })
        XCTAssertLessThan(abs(level), 0.011)
    }

    private func wallBox() -> LidarRoomBox {
        LidarRoomBox(kind: "wall", category: "wall", transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 2, 1.25, 0, 1], dimensions: [4, 2.5, 0])
    }

    private func bumpyWall(offset: Float) -> Sheet {
        var sheet = Sheet()
        _ = sheet.add(x: 0.5...3.5, z: 0.2...2.2, y: 0, classId: 1)
        for start in stride(from: 0, to: sheet.vertices.count, by: 3) {
            let height = sheet.vertices[start + 2]
            sheet.vertices[start + 1] = height
            sheet.vertices[start + 2] = offset + ((start / 3) % 2 == 0 ? 0.015 : -0.015)
        }
        return sheet
    }

    func testBumpyWallPointsAreMadeFlatWhereTheScanPutTheWall() {
        let sheet = bumpyWall(offset: 0.03)
        let kept = Array(0..<(sheet.faces.count / 3))
        let walls = MeshCleanup.snapWalls([sheet.part], kept: [kept], boxes: [wallBox()])
        XCTAssertEqual(walls.planes, 1)
        XCTAssertEqual(walls.snapped, sheet.vertices.count / 3)
        let world = MeshCleanup.worldPoints(walls.parts[0])
        let level = world[0].z
        XCTAssertTrue(world.allSatisfy { abs($0.z - level) < 1e-5 })
        XCTAssertEqual(level, 0.03, accuracy: 0.016)
    }

    func testFloorAndFarPointsAreNotPulledOntoTheWall() {
        var sheet = Sheet()
        _ = sheet.add(x: 0.5...3.5, z: 0.0...0.05, y: 0, classId: 2)
        let floor = MeshCleanup.snapWalls([sheet.part], kept: [Array(0..<(sheet.faces.count / 3))], boxes: [wallBox()])
        XCTAssertEqual(floor.snapped, 0)
        let far = bumpyWall(offset: 0.3)
        let none = MeshCleanup.snapWalls([far.part], kept: [Array(0..<(far.faces.count / 3))], boxes: [wallBox()])
        XCTAssertEqual(none.snapped, 0)
        XCTAssertEqual(none.planes, 0)
    }

    func testOnlyCutEdgePointsAreSmoothedAndNotFar() {
        let world: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(2, 0, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 1.5), SIMD3(2, 0, 1)]
        let faces: [UInt32] = [0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4]
        let kept = [0, 1, 2, 3]
        let none = MeshCleanup.smoothEdges(world: world, faces: faces, kept: kept, movable: [Bool](repeating: false, count: 6))
        XCTAssertEqual(none.moved, 0)
        var movable = [Bool](repeating: false, count: 6)
        movable[4] = true
        let result = MeshCleanup.smoothEdges(world: world, faces: faces, kept: kept, movable: movable)
        XCTAssertEqual(result.moved, 1)
        XCTAssertLessThan(result.world[4].z, 1.5)
        XCTAssertLessThanOrEqual(simd_length(result.world[4] - world[4]), MeshCleanup.edgeMaxMoveM + 1e-5)
        XCTAssertEqual(result.world[3], world[3])
    }
}
