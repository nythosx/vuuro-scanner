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
}
