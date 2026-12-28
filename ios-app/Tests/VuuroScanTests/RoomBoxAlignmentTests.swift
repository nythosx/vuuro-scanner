import XCTest
import simd
@testable import VuuroScan

final class RoomBoxAlignmentTests: XCTestCase {
    private let outline: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(5, 0), SIMD2(5, 4), SIMD2(2, 4), SIMD2(2, 2.5), SIMD2(0, 2.5)]

    private func addGrid(_ surface: inout RoomBoxAlignment.Surface, origin: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>, sizeU: Float, sizeV: Float, step: Float = 0.1) {
        let countU = Int((sizeU / step).rounded())
        let countV = Int((sizeV / step).rounded())
        for i in 0..<countU {
            for j in 0..<countV {
                let a = origin + u * (Float(i) * step) + v * (Float(j) * step)
                let b = a + u * step
                let c = b + v * step
                let d = a + v * step
                surface.add(a, b, c)
                surface.add(a, c, d)
            }
        }
    }

    private func room(height: Float = 2.5) -> (RoomBoxAlignment.Surface, [LidarRoomBox]) {
        var surface = RoomBoxAlignment.Surface()
        addGrid(&surface, origin: .zero, u: SIMD3(0, 0, 1), v: SIMD3(1, 0, 0), sizeU: 4, sizeV: 5)
        var boxes = [LidarRoomBox(kind: "floor", category: "floor", transform: [], dimensions: [], corners: outline.map { [$0.x, 0, $0.y] })]
        for index in outline.indices {
            let start = outline[index]
            let end = outline[(index + 1) % outline.count]
            var along = SIMD3<Float>(end.x - start.x, 0, end.y - start.y)
            let width = simd_length(along)
            along /= width
            addGrid(&surface, origin: SIMD3(start.x, 0, start.y), u: along, v: SIMD3(0, 1, 0), sizeU: width, sizeV: height)
            let normal = simd_cross(along, SIMD3<Float>(0, 1, 0))
            let centre = SIMD3<Float>((start.x + end.x) / 2, height / 2, (start.y + end.y) / 2)
            let transform = [along.x, along.y, along.z, 0, 0, 1, 0, 0, normal.x, normal.y, normal.z, 0, centre.x, centre.y, centre.z, 1]
            boxes.append(LidarRoomBox(kind: "wall", category: "wall", transform: transform, dimensions: [width, height, 0]))
        }
        return (surface, boxes)
    }

    func testRoomLayoutThatTrackingMovedIsPutBackOnTheMesh() throws {
        let (surface, boxes) = room()
        let motion = RoomBoxAlignment.motion(turn: 200 * .pi / 180, centre: .zero, shift: SIMD3(0.6, 0.45, -0.3))
        let moved = RoomBoxAlignment.moved(boxes, by: motion)
        let result = RoomBoxAlignment.align(moved, surface: surface)
        XCTAssertTrue(result.report.aligned)
        XCTAssertLessThan(try XCTUnwrap(result.report.misfitAfter), RoomBoxAlignment.doneMisfit)
        let floor = try XCTUnwrap(result.boxes.first { $0.kind == "floor" }?.corners)
        for corner in floor {
            XCTAssertEqual(corner[1], 0, accuracy: 0.03)
            let nearest = outline.map { simd_distance($0, SIMD2(corner[0], corner[2])) }.min() ?? 1
            XCTAssertLessThan(nearest, 0.05)
        }
    }

    func testRoomLayoutThatAlreadyFitsIsLeftAlone() {
        let (surface, boxes) = room()
        let result = RoomBoxAlignment.align(boxes, surface: surface)
        XCTAssertFalse(result.report.aligned)
        XCTAssertEqual(result.boxes, boxes)
        XCTAssertLessThan(result.report.misfitBefore ?? 1, RoomBoxAlignment.startMisfit)
    }

    func testTurnMatrixMatchesTheMotion() {
        let motion = RoomBoxAlignment.motion(turn: .pi / 2, centre: .zero, shift: .zero)
        let moved = RoomBoxAlignment.apply(motion, SIMD3(1, 0, 0))
        XCTAssertEqual(moved.x, 0, accuracy: 1e-5)
        XCTAssertEqual(moved.z, -1, accuracy: 1e-5)
    }

    func testALayoutThatCouldNotBeLinedUpIsNotTrustedForCleanUp() {
        var report = RoomBoxAlignment.Report()
        XCTAssertTrue(RoomBoxAlignment.trusted(report))
        report.misfitBefore = RoomBoxAlignment.startMisfit - 0.01
        XCTAssertTrue(RoomBoxAlignment.trusted(report))
        report.misfitBefore = 0.4
        XCTAssertFalse(RoomBoxAlignment.trusted(report))
        report.aligned = true
        report.misfitAfter = 0.03
        XCTAssertTrue(RoomBoxAlignment.trusted(report))
    }
}
