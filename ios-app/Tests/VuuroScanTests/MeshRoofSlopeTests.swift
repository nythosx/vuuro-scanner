import XCTest
import simd
@testable import VuuroScan

final class MeshRoofSlopeTests: XCTestCase {
    private func part(_ triangles: [[SIMD3<Float>]], classes: [UInt8]) -> MeshRawPart {
        var floats: [Float] = []
        var indices: [UInt32] = []
        for triangle in triangles {
            for point in triangle {
                indices.append(UInt32(floats.count / 3))
                floats.append(contentsOf: [point.x, point.y, point.z])
            }
        }
        return MeshRawPart(
            vertices: floats.withUnsafeBufferPointer { Data(buffer: $0) },
            vertexCount: floats.count / 3,
            normals: nil,
            faces: indices.withUnsafeBufferPointer { Data(buffer: $0) },
            faceCount: triangles.count,
            classes: Data(classes),
            transform: matrix_identity_float4x4
        )
    }

    private func floorTriangles(y: Float, count: Int) -> [[SIMD3<Float>]] {
        (0..<count).map { index in
            let x = Float(index % 5) * 0.4
            let z = Float(index / 5) * 0.4
            return [SIMD3(x, y, z), SIMD3(x + 0.3, y, z), SIMD3(x, y, z + 0.3)]
        }
    }

    private func roof(atHeight y: Float) -> [SIMD3<Float>] {
        [SIMD3(0.5, y, 0.5), SIMD3(1.0, y + 0.4, 0.5), SIMD3(0.5, y, 1.0)]
    }

    func testALowSlopedRoofBecomesWallAndAHighOneStaysCeiling() throws {
        let floor = floorTriangles(y: 0, count: 25)
        let mesh = part(floor + [roof(atHeight: 1.0), roof(atHeight: 2.6)], classes: Array(repeating: 2, count: 25) + [3, 3])
        let floors = try XCTUnwrap(MeshRoofSlope.floorLevels([mesh]))
        let result = MeshRoofSlope.reclassified(mesh, floors: floors)
        XCTAssertEqual(result.moved, 1)
        let classes = try XCTUnwrap(result.part.classes)
        XCTAssertEqual(classes[25], MeshRoofSlope.wallClass)
        XCTAssertEqual(classes[26], MeshRoofSlope.ceilingClass)
    }

    func testTheUpperFloorUsesItsOwnFloorHeight() throws {
        let lower = floorTriangles(y: 0, count: 25)
        let upper = floorTriangles(y: 2.8, count: 25)
        let highCeiling: [SIMD3<Float>] = [SIMD3(0.5, 5.0, 0.5), SIMD3(1.0, 5.0, 0.5), SIMD3(0.5, 5.0, 1.0)]
        let mesh = part(lower + upper + [roof(atHeight: 3.8), highCeiling], classes: Array(repeating: 2, count: 50) + [3, 3])
        let floors = try XCTUnwrap(MeshRoofSlope.floorLevels([mesh]))
        XCTAssertEqual(floors.floorY(below: SIMD3(0.7, 3.9, 0.7)), 2.8, accuracy: 0.001)
        XCTAssertEqual(MeshRoofSlope.reclassified(mesh, floors: floors).moved, 1)
    }

    func testALowRoomKeepsItsNoisyCeilingBecauseTheCutFollowsTheCeilingHeight() throws {
        let flat: [SIMD3<Float>] = [SIMD3(0.5, 2.1, 0.5), SIMD3(1.0, 2.1, 0.5), SIMD3(0.5, 2.1, 1.0)]
        let mesh = part(floorTriangles(y: 0, count: 25) + [flat, roof(atHeight: 1.9)], classes: Array(repeating: 2, count: 25) + [3, 3])
        let floors = try XCTUnwrap(MeshRoofSlope.floorLevels([mesh]))
        XCTAssertEqual(floors.keepBelow, 2.1 * MeshRoofSlope.keepShareOfCeiling, accuracy: 0.001)
        XCTAssertEqual(MeshRoofSlope.reclassified(mesh, floors: floors).moved, 0)
    }

    func testATallRoofKeepsTheFullCut() throws {
        let ridge: [SIMD3<Float>] = [SIMD3(0.5, 3.6, 0.5), SIMD3(1.0, 3.6, 0.5), SIMD3(0.5, 3.6, 1.0)]
        let mesh = part(floorTriangles(y: 0, count: 25) + [ridge], classes: Array(repeating: 2, count: 25) + [3])
        let floors = try XCTUnwrap(MeshRoofSlope.floorLevels([mesh]))
        XCTAssertEqual(floors.keepBelow, MeshRoofSlope.keepBelowM, accuracy: 0.001)
    }

    func testOneHighCeilingPieceDoesNotRaiseTheCutInALowRoom() throws {
        var ceiling: [[SIMD3<Float>]] = (0..<20).map { index in
            let x = Float(index % 5) * 0.4
            let z = Float(index / 5) * 0.4
            return [SIMD3(x, 2.0, z), SIMD3(x + 0.3, 2.0, z), SIMD3(x, 2.0, z + 0.3)]
        }
        ceiling.append([SIMD3(0.5, 3.0, 0.5), SIMD3(1.0, 3.0, 0.5), SIMD3(0.5, 3.0, 1.0)])
        let mesh = part(floorTriangles(y: 0, count: 25) + ceiling, classes: Array(repeating: 2, count: 25) + Array(repeating: 3, count: 21))
        let floors = try XCTUnwrap(MeshRoofSlope.floorLevels([mesh]))
        XCTAssertEqual(floors.keepBelow, 2.0 * MeshRoofSlope.keepShareOfCeiling, accuracy: 0.001)
    }

    func testAFlatCeilingIsNeverMoved() throws {
        let flat: [SIMD3<Float>] = [SIMD3(0.5, 1.9, 0.5), SIMD3(1.0, 1.9, 0.5), SIMD3(0.5, 1.9, 1.0)]
        let mesh = part(floorTriangles(y: 0, count: 25) + [flat], classes: Array(repeating: 2, count: 25) + [3])
        let floors = try XCTUnwrap(MeshRoofSlope.floorLevels([mesh]))
        XCTAssertEqual(MeshRoofSlope.reclassified(mesh, floors: floors).moved, 0)
    }
}
