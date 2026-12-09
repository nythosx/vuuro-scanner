import XCTest
import simd
@testable import VuuroScan

final class FacingWallHideTests: XCTestCase {
    private func room(clockwise: Bool = false) -> [LidarRoomBox] {
        var corners: [[Float]] = [[0, 0, 0], [4, 0, 0], [4, 0, 3], [0, 0, 3]]
        if clockwise { corners.reverse() }
        let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        return [
            LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [4, 0, 3], corners: corners),
            LidarRoomBox(kind: "wall", category: "wall", transform: identity, dimensions: [4, 2.5, 0])
        ]
    }

    func testEveryWallPointsIntoTheRoomWhicheverWayItWasDrawn() {
        for clockwise in [false, true] {
            let slabs = FacingWallHide.slabs(from: room(clockwise: clockwise))
            XCTAssertEqual(slabs.count, 4)
            for slab in slabs {
                let toCentre = SIMD2<Float>(2, 1.5) - slab.mid
                XCTAssertGreaterThan(simd_dot(toCentre, slab.inward), 0)
                XCTAssertEqual(slab.y1, 2.5 + FacingWallHide.heightM, accuracy: 1e-5)
            }
        }
    }

    func testBoxReachesOutsideAndALittleIntoTheRoom() throws {
        let slabs = FacingWallHide.slabs(from: room())
        let front = try XCTUnwrap(slabs.first { abs($0.mid.y) < 1e-5 })
        XCTAssertTrue(front.contains(SIMD3(2, 1.2, 0)))
        XCTAssertTrue(front.contains(SIMD3(2, 1.2, -0.5)))
        XCTAssertTrue(front.contains(SIMD3(2, 1.2, 0.2)))
        XCTAssertTrue(front.contains(SIMD3(2, 2.7, 0.1)))
        XCTAssertFalse(front.contains(SIMD3(2, 1.2, 0.7)))
        XCTAssertFalse(front.contains(SIMD3(2, 1.2, -1.2)))
        XCTAssertFalse(front.contains(SIMD3(5, 1.2, 0)))
        XCTAssertFalse(front.contains(SIMD3(2, 3.3, 0)))
    }

    func testOnlyTheWallBetweenTheCameraAndTheRoomIsHidden() {
        let slabs = FacingWallHide.slabs(from: room())
        let camera = SIMD3<Float>(2, 4, -5)
        let facing = slabs.filter { $0.faces(camera: camera) }
        XCTAssertEqual(facing.count, 1)
        XCTAssertEqual(facing.first?.mid.y ?? 9, 0, accuracy: 1e-5)
        XCTAssertTrue(slabs.allSatisfy { !$0.faces(camera: SIMD3(2, 1.5, 1.5)) })
    }

    func testSplitMovesWallTrianglesOutOfTheMainMesh() {
        let slabs = FacingWallHide.slabs(from: room())
        let positions: [Float] = [
            1, 0.5, 0, 2, 0.5, 0, 1, 1.5, 0,
            1, 0, 1, 3, 0, 1, 1, 0, 2,
            2, 0, 1.5, 2.5, 0, 1.5, 2, 0, 2
        ]
        let groups = [
            MeshPhotoTexturer.Group(slot: 0, classId: 1, start: 0, count: 3),
            MeshPhotoTexturer.Group(slot: 0, classId: 2, start: 3, count: 6)
        ]
        let split = FacingWallHide.split(positions: positions, groups: groups, vertexCount: 9, transform: matrix_identity_float4x4, slabs: slabs)
        XCTAssertEqual(split.main, [[], [3, 4, 5, 6, 7, 8]])
        XCTAssertEqual(split.slabs.count, 1)
        let front = slabs.firstIndex { abs($0.mid.y) < 1e-5 }
        XCTAssertEqual(split.slabs[front ?? -1], [[0, 1, 2], []])
    }

    func testFurnitureAgainstTheWallStaysAndOnlyItsFaceOnTheWallIsHidden() throws {
        let slabs = FacingWallHide.slabs(from: room())
        let front = try XCTUnwrap(slabs.first { abs($0.mid.y) < 1e-5 })
        let bedTop: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.1), SIMD3(2, 0.5, 0.1), SIMD3(1, 0.5, 0.4)]
        let wardrobeSide: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.05), SIMD3(1, 0.5, 0.45), SIMD3(1, 1.5, 0.05)]
        let wardrobeBack: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.1), SIMD3(2, 0.5, 0.1), SIMD3(1, 1.5, 0.1)]
        let neighbourFront: [SIMD3<Float>] = [SIMD3(1, 0.5, -0.6), SIMD3(2, 0.5, -0.6), SIMD3(1, 1.5, -0.6)]
        let cabinetFront: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.4), SIMD3(2, 0.5, 0.4), SIMD3(1, 1.5, 0.4)]
        let wallOutside: [SIMD3<Float>] = [SIMD3(1, 0.5, -0.6), SIMD3(2, 0.5, -0.6), SIMD3(1, 1.5, -0.6)]
        XCTAssertFalse(front.hides(bedTop, classId: 0))
        XCTAssertFalse(front.hides(wardrobeSide, classId: 0))
        XCTAssertTrue(front.hides(wardrobeBack, classId: 0))
        XCTAssertFalse(front.hides(neighbourFront, classId: 4))
        XCTAssertFalse(front.hides(cabinetFront, classId: 0))
        XCTAssertFalse(front.hides(neighbourFront, classId: 0))
        XCTAssertTrue(front.hides(wallOutside, classId: DepthMeshFusion.wallClass))
        XCTAssertTrue(front.hides(bedTop, classId: DepthMeshFusion.windowClass))
        XCTAssertFalse(front.hides(bedTop.map { $0 + SIMD3(0, 0, 0.5) }, classId: DepthMeshFusion.wallClass))
    }

    func testNoFloorOutlineMeansNothingIsHidden() {
        let boxes = room().filter { $0.kind != "floor" }
        XCTAssertTrue(FacingWallHide.slabs(from: boxes).isEmpty)
    }
}
