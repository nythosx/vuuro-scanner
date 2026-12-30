import XCTest
import SceneKit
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
        XCTAssertTrue(front.contains(SIMD3(2, 1.2, 0.7)))
        XCTAssertFalse(front.contains(SIMD3(2, 1.2, 1.2)))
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
        XCTAssertEqual(split.slabs[[front ?? -1]], [[0, 1, 2], []])
    }

    func testFurnitureAgainstTheWallStaysAndOnlyItsFaceOnTheWallIsHidden() throws {
        let slabs = FacingWallHide.slabs(from: room())
        let front = try XCTUnwrap(slabs.first { abs($0.mid.y) < 1e-5 })
        let bedTop: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.1), SIMD3(2, 0.5, 0.1), SIMD3(1, 0.5, 0.4)]
        let wardrobeSide: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.05), SIMD3(1, 0.5, 0.45), SIMD3(1, 1.5, 0.05)]
        let wardrobeBack: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.1), SIMD3(2, 0.5, 0.1), SIMD3(1, 1.5, 0.1)]
        let neighbourFront: [SIMD3<Float>] = [SIMD3(1, 0.5, -0.6), SIMD3(2, 0.5, -0.6), SIMD3(1, 1.5, -0.6)]
        let cabinetFront: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.9), SIMD3(2, 0.5, 0.9), SIMD3(1, 1.5, 0.9)]
        let shelfFront: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.35), SIMD3(2, 0.5, 0.35), SIMD3(1, 1.5, 0.35)]
        let wallOutside: [SIMD3<Float>] = [SIMD3(1, 0.5, -0.6), SIMD3(2, 0.5, -0.6), SIMD3(1, 1.5, -0.6)]
        XCTAssertFalse(front.hides(bedTop, classId: 0))
        XCTAssertFalse(front.hides(wardrobeSide, classId: 0))
        XCTAssertTrue(front.hides(wardrobeBack, classId: 0))
        XCTAssertFalse(front.hides(neighbourFront, classId: 4))
        XCTAssertFalse(front.hides(cabinetFront, classId: 0))
        XCTAssertTrue(front.hides(shelfFront, classId: 0))
        XCTAssertFalse(front.hides(neighbourFront, classId: 0))
        XCTAssertTrue(front.hides(wallOutside, classId: DepthMeshFusion.wallClass))
        XCTAssertTrue(front.hides(bedTop, classId: DepthMeshFusion.windowClass))
        XCTAssertTrue(front.hides(bedTop.map { $0 + SIMD3(0, 0, 0.5) }, classId: DepthMeshFusion.wallClass))
        XCTAssertFalse(front.hides(bedTop.map { $0 + SIMD3(0, 0, 1.0) }, classId: DepthMeshFusion.wallClass))
    }

    func testWallNearACornerGoesWithTheWallItIsOnNotTheNeighbour() throws {
        let slabs = FacingWallHide.slabs(from: room())
        let front = try XCTUnwrap(slabs.firstIndex { abs($0.mid.y) < 1e-5 })
        let left = try XCTUnwrap(slabs.firstIndex { abs($0.mid.x) < 1e-5 })
        let leftWallNearCorner: [SIMD3<Float>] = [SIMD3(0.02, 0.5, 0.2), SIMD3(0.02, 0.5, 0.5), SIMD3(0.02, 1.5, 0.2)]
        XCTAssertTrue(slabs[front].hides(leftWallNearCorner, classId: DepthMeshFusion.wallClass))
        XCTAssertEqual(FacingWallHide.owners(of: leftWallNearCorner, classId: DepthMeshFusion.wallClass, slabs: slabs), [left])
        let frontWall: [SIMD3<Float>] = [SIMD3(1, 0.5, 0.01), SIMD3(2, 0.5, 0.01), SIMD3(1, 1.5, 0.01)]
        XCTAssertEqual(FacingWallHide.owners(of: frontWall, classId: DepthMeshFusion.wallClass, slabs: slabs), [front])
    }

    private func onFrontWall(x: Float, z: Float, turnedDegrees: Float) -> [SIMD3<Float>] {
        let angle = turnedDegrees * .pi / 180
        let start = SIMD3<Float>(x, 0.5, z)
        return [start, start + SIMD3(cos(angle), 0, -sin(angle)) * 0.2, start + SIMD3(0, 1, 0)]
    }

    func testCurtainFoldsOnTheWallAreHiddenButSidewaysFurnitureStays() throws {
        let slabs = FacingWallHide.slabs(from: room())
        let front = try XCTUnwrap(slabs.first { abs($0.mid.y) < 1e-5 })
        XCTAssertTrue(front.hides(onFrontWall(x: 2, z: 0.1, turnedDegrees: 50), classId: 0))
        XCTAssertTrue(front.hides(onFrontWall(x: 2, z: 0.15, turnedDegrees: 30), classId: 0))
        XCTAssertFalse(front.hides(onFrontWall(x: 2, z: 0.1, turnedDegrees: 70), classId: 0))
        XCTAssertTrue(front.hides(onFrontWall(x: 2, z: 0.35, turnedDegrees: 0), classId: 0))
        XCTAssertTrue(front.hides(onFrontWall(x: 2, z: 0.65, turnedDegrees: 0), classId: 0))
        XCTAssertFalse(front.hides(onFrontWall(x: 2, z: 0.85, turnedDegrees: 0), classId: 0))
        XCTAssertFalse(front.hides(onFrontWall(x: 2, z: -0.5, turnedDegrees: 0), classId: 0))
    }

    func testWallJustPastTheCornerIsHiddenWithItsWall() throws {
        let slabs = FacingWallHide.slabs(from: room())
        let front = try XCTUnwrap(slabs.firstIndex { abs($0.mid.y) < 1e-5 })
        let pastCorner = onFrontWall(x: 4.05, z: 0.02, turnedDegrees: 0)
        XCTAssertEqual(FacingWallHide.owners(of: pastCorner, classId: 0, slabs: slabs), [front])
        XCTAssertEqual(FacingWallHide.owners(of: pastCorner, classId: DepthMeshFusion.wallClass, slabs: slabs), [front])
        XCTAssertEqual(FacingWallHide.owners(of: onFrontWall(x: 4.4, z: 0.02, turnedDegrees: 0), classId: 0, slabs: slabs), [])
    }

    func testCornerPieceOnBothWallsGoesWhenEitherWallIsHidden() throws {
        let slabs = FacingWallHide.slabs(from: room())
        let front = try XCTUnwrap(slabs.firstIndex { abs($0.mid.y) < 1e-5 })
        let left = try XCTUnwrap(slabs.firstIndex { abs($0.mid.x) < 1e-5 })
        let diagonal: [SIMD3<Float>] = [SIMD3(0.05, 0.5, 0.15), SIMD3(0.15, 0.5, 0.05), SIMD3(0.05, 1.5, 0.15)]
        let owners = FacingWallHide.owners(of: diagonal, classId: 0, slabs: slabs)
        XCTAssertEqual(Set(owners), [front, left])

        let node = SCNNode()
        let hider = FacingWallHider()
        hider.set([(owners.map { slabs[$0] }, node)])
        hider.setEnabled(true)
        hider.update(camera: SIMD3(2, 2, -5))
        XCTAssertTrue(node.isHidden)
        hider.update(camera: SIMD3(-5, 2, 1.5))
        XCTAssertTrue(node.isHidden)
        hider.update(camera: SIMD3(2, 2, 1.5))
        XCTAssertFalse(node.isHidden)
        hider.setShowsAll(true)
        hider.update(camera: SIMD3(2, 2, -5))
        XCTAssertFalse(node.isHidden)
        hider.setShowsAll(false)
        hider.update(camera: SIMD3(2, 2, -5))
        XCTAssertTrue(node.isHidden)
        hider.setEnabled(false)
        hider.setShowsAll(true)
        hider.update(camera: SIMD3(2, 2, 1.5))
        XCTAssertTrue(node.isHidden)
        hider.clear()
    }

    private func twoRooms() -> [LidarRoomBox] {
        let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        let first: [[Float]] = [[0, 0, 0], [4, 0, 0], [4, 0, 3], [0, 0, 3]]
        let second: [[Float]] = [[0, 0, 3.15], [4, 0, 3.15], [4, 0, 6.15], [0, 0, 6.15]]
        return [
            LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [4, 0, 3], corners: first),
            LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [4, 0, 3], corners: second),
            LidarRoomBox(kind: "wall", category: "wall", transform: identity, dimensions: [4, 2.5, 0])
        ]
    }

    func testWallSharedByTwoRoomsStaysVisibleFromEachRoom() throws {
        let slabs = FacingWallHide.slabs(from: twoRooms())
        XCTAssertEqual(slabs.count, 8)
        let firstBack = try XCTUnwrap(slabs.firstIndex { abs($0.mid.y - 3) < 1e-4 })
        let secondFront = try XCTUnwrap(slabs.firstIndex { abs($0.mid.y - 3.15) < 1e-4 })
        let firstFace: [SIMD3<Float>] = [SIMD3(1, 0.5, 2.98), SIMD3(2, 0.5, 2.98), SIMD3(1, 1.5, 2.98)]
        let secondFace: [SIMD3<Float>] = [SIMD3(1, 0.5, 3.17), SIMD3(2, 0.5, 3.17), SIMD3(1, 1.5, 3.17)]
        for classId in [UInt8(0), DepthMeshFusion.wallClass] {
            XCTAssertEqual(FacingWallHide.owners(of: firstFace, classId: classId, slabs: slabs), [firstBack])
            XCTAssertEqual(FacingWallHide.owners(of: secondFace, classId: classId, slabs: slabs), [secondFront])
        }

        let firstNode = SCNNode()
        let secondNode = SCNNode()
        let hider = FacingWallHider()
        hider.set([([slabs[firstBack]], firstNode), ([slabs[secondFront]], secondNode)])
        hider.setEnabled(true)
        hider.update(camera: SIMD3(2, 1.5, 1.5))
        XCTAssertFalse(firstNode.isHidden)
        XCTAssertTrue(secondNode.isHidden)
        hider.update(camera: SIMD3(2, 1.5, 4.6))
        XCTAssertTrue(firstNode.isHidden)
        XCTAssertFalse(secondNode.isHidden)
        hider.clear()
    }

    func testNoFloorOutlineMeansNothingIsHidden() {
        let boxes = room().filter { $0.kind != "floor" }
        XCTAssertTrue(FacingWallHide.slabs(from: boxes).isEmpty)
    }
}
