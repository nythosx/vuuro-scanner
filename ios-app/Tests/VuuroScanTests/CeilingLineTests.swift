import XCTest
@testable import VuuroScan

final class CeilingLineTests: XCTestCase {
    private func ceiling(_ height: Float) -> [SIMD3<Float>] {
        var points: [SIMD3<Float>] = []
        var x: Float = 0
        while x <= 4 {
            var z: Float = 0
            while z <= 4 {
                points.append(SIMD3<Float>(x, height, z))
                z += 0.05
            }
            x += 0.05
        }
        return points
    }

    private func wall(top: Float) -> (world: [Float], indices: [UInt32]) {
        var world: [Float] = []
        var rows = 0
        var y: Float = 0
        while y <= top + 1e-6 {
            var x: Float = 1
            while x <= 3 + 1e-6 {
                world += [x, y, 2]
                x += 0.2
            }
            rows += 1
            y += 0.2
        }
        let width = 11
        var indices: [UInt32] = []
        for row in 0..<(rows - 1) {
            for column in 0..<(width - 1) {
                let a = UInt32(row * width + column)
                let w = UInt32(width)
                indices += [a, a + 1, a + w, a + 1, a + w + 1, a + w]
            }
        }
        return (world, indices)
    }

    private func highest(_ world: [Float]) -> Float {
        stride(from: 1, to: world.count, by: 3).map { world[$0] }.max() ?? 0
    }

    func testWallTopBelowTheCeilingIsRaisedToIt() throws {
        let field = try XCTUnwrap(CeilingLine.field(ceilingPoints: ceiling(2.4)))
        var scene = wall(top: 2.2)
        let report = CeilingLine.trim(world: &scene.world, indices: scene.indices, field: field)
        XCTAssertEqual(highest(scene.world), 2.4, accuracy: 1e-4)
        XCTAssertGreaterThan(report.gapPointsRaised, 0)
    }

    func testPointAboveTheCeilingIsMovedDown() throws {
        let field = try XCTUnwrap(CeilingLine.field(ceilingPoints: ceiling(2.4)))
        var scene = wall(top: 2.4)
        scene.world[5 * 3 + 1] = 2.9
        let report = CeilingLine.trim(world: &scene.world, indices: scene.indices, field: field)
        XCTAssertEqual(scene.world[5 * 3 + 1], 2.4, accuracy: 1e-4)
        XCTAssertEqual(report.straysMoved, 1)
    }

    func testWallFarBelowTheCeilingIsNotStretched() throws {
        let field = try XCTUnwrap(CeilingLine.field(ceilingPoints: ceiling(2.4)))
        var scene = wall(top: 1.2)
        _ = CeilingLine.trim(world: &scene.world, indices: scene.indices, field: field)
        XCTAssertEqual(highest(scene.world), 1.2, accuracy: 1e-4)
    }

    func testAShelfUnderTheCeilingDoesNotPullTheCeilingDown() throws {
        var points = ceiling(2.4)
        for i in 0...16 {
            for j in 0...16 {
                points.append(SIMD3<Float>(0.8 + Float(i) * 0.05, 1.2, 1.4 + Float(j) * 0.05))
            }
        }
        let field = try XCTUnwrap(CeilingLine.field(ceilingPoints: points))
        XCTAssertEqual(try XCTUnwrap(field.height(x: 1.2, z: 1.8)), 2.4, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(field.height(x: 3, z: 3)), 2.4, accuracy: 1e-4)
    }

    func testASmallLowLightWithNoCeilingSeenAboveItIsLeftOut() throws {
        var points = ceiling(2.4).filter { point in
            !(point.x > 1.8 && point.x < 2.1 && point.z > 1.8 && point.z < 2.1)
        }
        for i in 0...6 {
            for j in 0...6 {
                points.append(SIMD3<Float>(1.8 + Float(i) * 0.05, 1.6, 1.8 + Float(j) * 0.05))
            }
        }
        let field = try XCTUnwrap(CeilingLine.field(ceilingPoints: points))
        XCTAssertEqual(try XCTUnwrap(field.height(x: 1.95, z: 1.95)), 2.4, accuracy: 1e-4)
    }

    func testNoCeilingGivesNoField() {
        XCTAssertNil(CeilingLine.field(ceilingPoints: []))
    }
}
