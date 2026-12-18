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
