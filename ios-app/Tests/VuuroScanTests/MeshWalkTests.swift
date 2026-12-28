import XCTest
@testable import VuuroScan

final class MeshWalkTests: XCTestCase {
    private let floorUp = SIMD3<Float>(0, 1, 0)
    private let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]

    private func moved(_ x: Float, _ y: Float, _ z: Float) -> [Float] {
        [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]
    }

    private func room() -> [LidarRoomBox] {
        [
            LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [4, 0, 3], corners: [[0, 0, 0], [4, 0, 0], [4, 0, 3], [0, 0, 3]]),
            LidarRoomBox(kind: "wall", category: "wall", transform: moved(2, 1.25, 0), dimensions: [4, 2.5, 0]),
            LidarRoomBox(kind: "door", category: "door", transform: moved(2, 1, 0), dimensions: [0.9, 2, 0.1]),
            LidarRoomBox(kind: "object", category: "table", transform: moved(3, 0.4, 2), dimensions: [0.8, 0.8, 0.8])
        ]
    }

    private func normalized(_ v: SIMD3<Float>) -> SIMD3<Float> {
        v / (v * v).sum().squareRoot()
    }

    func testThePlanHasTheRoomFloorAndWallsWithTheDoorCutOut() {
        let plan = MeshWalkPlan(boxes: room())
        XCTAssertEqual(plan.floors.count, 1)
        XCTAssertEqual(plan.walls.count, 6)
        XCTAssertEqual(plan.blocks.count, 1)
        let lintel = plan.walls.filter { $0.y0 > 0.5 }
        XCTAssertEqual(lintel.count, 1)
        XCTAssertEqual(lintel.first?.y0 ?? 0, 2, accuracy: 1e-5)
        XCTAssertEqual(lintel.first?.y1 ?? 0, 2.5, accuracy: 1e-5)
        XCTAssertTrue(MeshWalkPlan(boxes: []).isEmpty)
    }

    func testATapHitsThePlanWallsAndFloorAndPassesThroughTheDoor() throws {
        let plan = MeshWalkPlan(boxes: room())
        let eye = SIMD3<Float>(2, 1.5, 1.5)
        XCTAssertNil(plan.hit(origin: eye, direction: SIMD3<Float>(0, 0, -1), maxDistance: 28))
        let wall = try XCTUnwrap(plan.hit(origin: SIMD3<Float>(1, 1.5, 1.5), direction: SIMD3<Float>(0, 0, -1), maxDistance: 28))
        XCTAssertEqual(wall.kind, .wall)
        XCTAssertEqual(wall.distance, 1.5, accuracy: 1e-4)
        XCTAssertEqual(wall.normal.z, 1, accuracy: 1e-5)
        let floor = try XCTUnwrap(plan.hit(origin: eye, direction: normalized(SIMD3<Float>(0, -1.5, -1)), maxDistance: 28))
        XCTAssertEqual(floor.kind, .floor)
        XCTAssertEqual(floor.point.z, 0.5, accuracy: 1e-4)
        let table = try XCTUnwrap(plan.hit(origin: SIMD3<Float>(2, 1.5, 2), direction: normalized(SIMD3<Float>(1, -1.1, 0)), maxDistance: 28))
        XCTAssertEqual(table.kind, .furniture)
        XCTAssertEqual(table.normal.y, 1, accuracy: 1e-5)
        XCTAssertEqual(table.point.y, 0.8, accuracy: 1e-4)
    }

    func testAWallSeenFromOutsideTheRoomIsSkipped() throws {
        let plan = MeshWalkPlan(boxes: room())
        let far = try XCTUnwrap(plan.hit(origin: SIMD3<Float>(1, 1.5, -2), direction: SIMD3<Float>(0, 0, 1), maxDistance: 28))
        XCTAssertEqual(far.kind, .wall)
        XCTAssertEqual(far.point.z, 3, accuracy: 1e-4)
    }

    func testTheWalkStartsInsideTheRoomEvenWhenTheViewLooksOutside() throws {
        let plan = MeshWalkPlan(boxes: room())
        let stand = try XCTUnwrap(plan.startStand(near: SIMD3<Float>(9, 0, 9)))
        XCTAssertEqual(stand.y, 0, accuracy: 1e-5)
        XCTAssertTrue(MeshWalkPlan.inside(SIMD2<Float>(stand.x, stand.z), plan.floors[0].points))
        XCTAssertGreaterThan(MeshWalkPlan.edgeDistance(SIMD2<Float>(stand.x, stand.z), plan.floors[0].points), 1.3)
        let shape: [[Float]] = [[0, 0, 0], [4, 0, 0], [4, 0, 1], [1, 0, 1], [1, 0, 4], [0, 0, 4]]
        let corner = MeshWalkPlan(boxes: [LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [4, 0, 4], corners: shape)])
        let inL = try XCTUnwrap(corner.startStand(near: SIMD3<Float>(2, 0, 2)))
        XCTAssertTrue(MeshWalkPlan.inside(SIMD2<Float>(inL.x, inL.z), corner.floors[0].points))
        XCTAssertNil(MeshWalkPlan().startStand(near: SIMD3<Float>(0, 0, 0)))
    }

    func testEachWallKeepsItsOwnHeight() {
        let boxes = [
            LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [4, 0, 3], corners: [[0, 0, 0], [4, 0, 0], [4, 0, 3], [0, 0, 3]]),
            LidarRoomBox(kind: "wall", category: "wall", transform: moved(2, 1.25, 0), dimensions: [4, 2.5, 0]),
            LidarRoomBox(kind: "wall", category: "wall", transform: moved(2, 1.38, 3), dimensions: [4, 2.76, 0])
        ]
        let plan = MeshWalkPlan(boxes: boxes)
        let front = plan.walls.filter { abs($0.a.y) < 1e-4 && abs($0.b.y) < 1e-4 }
        let back = plan.walls.filter { abs($0.a.y - 3) < 1e-4 && abs($0.b.y - 3) < 1e-4 }
        let side = plan.walls.filter { abs($0.a.x) < 1e-4 && abs($0.b.x) < 1e-4 }
        XCTAssertEqual(front.first?.y1 ?? 0, 2.5, accuracy: 1e-4)
        XCTAssertEqual(back.first?.y1 ?? 0, 2.76, accuracy: 1e-4)
        XCTAssertEqual(side.first?.y1 ?? 0, 2.76, accuracy: 1e-4)
    }

    func testAWallOnTheStoreyAboveDoesNotSetThisWallHeight() {
        let boxes = [
            LidarRoomBox(kind: "wall", category: "wall", transform: moved(2, 4.05, 0), dimensions: [4, 2.5, 0]),
            LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [4, 0, 3], corners: [[0, 0, 0], [4, 0, 0], [4, 0, 3], [0, 0, 3]]),
            LidarRoomBox(kind: "wall", category: "wall", transform: moved(2, 1.3, 0), dimensions: [4, 2.6, 0])
        ]
        let plan = MeshWalkPlan(boxes: boxes)
        let front = plan.walls.filter { abs($0.a.y) < 1e-4 && abs($0.b.y) < 1e-4 && $0.y0 < 1 }
        XCTAssertEqual(front.first?.y1 ?? 0, 2.6, accuracy: 1e-4)
    }

    func testAStandOffThePlanFloorIsNotAllowed() {
        let plan = MeshWalkPlan(boxes: room())
        XCTAssertTrue(plan.allows(SIMD3<Float>(2, 0, 1.5)))
        XCTAssertFalse(plan.allows(SIMD3<Float>(2, 0, -1.5)))
        XCTAssertFalse(plan.allows(SIMD3<Float>(2, 1, 1.5)))
        XCTAssertTrue(MeshWalkPlan().allows(SIMD3<Float>(50, 0, 50)))
    }

    func testThePortraitWalkViewIsWiderAcross() {
        XCTAssertEqual(MeshWalk.viewFieldOfView(65, aspect: 16.0 / 9.0), 65, accuracy: 1e-4)
        let tall = MeshWalk.viewFieldOfView(65, aspect: 9.0 / 19.5)
        XCTAssertEqual(tall, MeshWalk.portraitFieldOfViewMax, accuracy: 1e-4)
        let across = 2 * atan(tan(tall * Float.pi / 360) * 9.0 / 19.5) * 180 / Float.pi
        XCTAssertTrue(across > 55)
        XCTAssertTrue(MeshWalk.viewFieldOfView(22, aspect: 9.0 / 19.5) < 50)
        XCTAssertEqual(MeshWalk.viewFieldOfView(65, aspect: .nan), 65, accuracy: 1e-4)
        XCTAssertEqual(MeshWalk.radiansPerPoint(fieldOfViewDeg: tall, viewHeight: 800), tall * Float.pi / 180 / 800, accuracy: 1e-7)
    }

    func testTheFloorBelowIsOnlyInsideTheRoom() {
        let plan = MeshWalkPlan(boxes: room())
        XCTAssertEqual(plan.floorBelow(x: 2, z: 0.5, fromY: 0.3, drop: 4) ?? -1, 0, accuracy: 1e-5)
        XCTAssertNil(plan.floorBelow(x: 2, z: -0.5, fromY: 0.3, drop: 4))
        XCTAssertNil(plan.floorBelow(x: 2, z: 0.5, fromY: -0.3, drop: 4))
    }

    func testForwardFollowsTheYawAndPitch() {
        let ahead = MeshWalk.forward(yaw: 0, pitch: 0)
        XCTAssertEqual(ahead.x, 0, accuracy: 1e-5)
        XCTAssertEqual(ahead.z, -1, accuracy: 1e-5)
        let left = MeshWalk.forward(yaw: Float.pi / 2, pitch: 0)
        XCTAssertEqual(left.x, -1, accuracy: 1e-5)
        let back = MeshWalk.yaw(looking: MeshWalk.forward(yaw: 1.2, pitch: -0.4))
        XCTAssertEqual(back ?? 0, 1.2, accuracy: 1e-5)
        XCTAssertNil(MeshWalk.yaw(looking: SIMD3<Float>(0, -1, 0)))
        let pose = MeshWalk.Pose(stand: SIMD3<Float>(1, 0.2, 2), yaw: 0, pitch: 0)
        XCTAssertEqual(pose.eye.y, 0.2 + MeshWalk.eyeHeightM, accuracy: 1e-5)
    }

    func testTappingTheFloorStandsThereAndAWallOrTableStandsOnTheFloorInFrontOfIt() throws {
        let camera = SIMD3<Float>(1, 1.5, 2)
        let below: (SIMD3<Float>) -> Float? = { _ in 0 }
        let floor = MeshWalk.SurfaceHit(point: SIMD3<Float>(2, 0.1, -3), normal: SIMD3<Float>(0.1, 0.99, 0), distance: 5, furniture: false)
        let onFloor = try XCTUnwrap(MeshWalk.stand(for: floor, standY: 0, camera: camera, floorBelow: below))
        XCTAssertEqual(onFloor.x, 2, accuracy: 1e-5)
        XCTAssertEqual(onFloor.y, 0.1, accuracy: 1e-5)
        let wall = MeshWalk.SurfaceHit(point: SIMD3<Float>(1, 1.2, 0), normal: SIMD3<Float>(0, 0, 1), distance: 2, furniture: false)
        let byWall = try XCTUnwrap(MeshWalk.stand(for: wall, standY: 0, camera: camera, floorBelow: below))
        XCTAssertEqual(byWall.z, MeshWalk.nearBackM, accuracy: 1e-5)
        XCTAssertEqual(byWall.y, 0, accuracy: 1e-5)
        let table = MeshWalk.SurfaceHit(point: SIMD3<Float>(1, 0.05, 0), normal: floorUp, distance: 2, furniture: true)
        let byTable = try XCTUnwrap(MeshWalk.stand(for: table, standY: 0, camera: camera, floorBelow: below))
        XCTAssertEqual(byTable.z, MeshWalk.nearBackM, accuracy: 1e-5)
        XCTAssertNil(MeshWalk.stand(for: wall, standY: 0, camera: camera, floorBelow: { _ in nil }))
        let far = MeshWalk.SurfaceHit(point: SIMD3<Float>(40, 0, 0), normal: floorUp, distance: 40, furniture: false)
        XCTAssertNil(MeshWalk.stand(for: far, standY: 0, camera: camera, floorBelow: below))
    }

    func testTheStandKeepsAGapFromTheWallsAndFacesTheLongestView() {
        let plan = MeshWalkPlan(boxes: room())
        let distance: (SIMD3<Float>, SIMD3<Float>) -> Float? = { origin, direction in
            plan.hit(origin: origin, direction: direction, maxDistance: 100).map { $0.distance }
        }
        let kept = MeshWalk.clearance(SIMD3<Float>(1, 0, 0.3), distance: distance)
        XCTAssertGreaterThan(kept.z, MeshWalk.wallGapM - 0.01)
        XCTAssertGreaterThan(kept.x, MeshWalk.wallGapM - 0.01)
        XCTAssertEqual(kept.y, 0, accuracy: 1e-5)
        let hall = MeshWalkPlan(boxes: [LidarRoomBox(kind: "floor", category: "floor", transform: identity, dimensions: [8, 0, 1], corners: [[0, 0, 0], [8, 0, 0], [8, 0, 1], [0, 0, 1]])])
        let yaw = MeshWalk.openYaw(stand: SIMD3<Float>(0.5, 0, 0.5), far: 100) { origin, direction in
            hall.hit(origin: origin, direction: direction, maxDistance: 100).map { $0.distance }
        }
        XCTAssertEqual(yaw, 3 * Float.pi / 2, accuracy: 1e-4)
        let throughDoor = MeshWalk.openYaw(stand: SIMD3<Float>(2, 0, 1.5), far: 100, distance: distance)
        XCTAssertEqual(throughDoor, 0, accuracy: 1e-4)
        let hallDistance: (SIMD3<Float>, SIMD3<Float>) -> Float? = { origin, direction in
            hall.hit(origin: origin, direction: direction, maxDistance: 100).map { $0.distance }
        }
        let squeezed = MeshWalk.clearance(SIMD3<Float>(4, 0, 0.3), allowed: { hall.onFloor($0) }, distance: hallDistance)
        XCTAssertTrue(hall.onFloor(squeezed))
        XCTAssertGreaterThan(squeezed.z, 0.04)
        XCTAssertGreaterThan(0.96, squeezed.z)
        let doorway = MeshWalk.clearance(SIMD3<Float>(2, 0, 0.05), allowed: { plan.onFloor($0) }, distance: distance)
        XCTAssertTrue(plan.onFloor(doorway))
    }

    func testDraggingTurnsLikeTheWebTourAndThePitchStopsBeforeStraightUp() {
        let pose = MeshWalk.Pose(stand: SIMD3<Float>(0, 0, 0), yaw: 0, pitch: 0)
        let rate = MeshWalk.radiansPerPoint(fieldOfViewDeg: 60, viewHeight: 600)
        XCTAssertEqual(rate, Float.pi / 3 / 600, accuracy: 1e-7)
        let turned = MeshWalk.looked(pose, dragX: 300, dragY: 0, radiansPerPoint: rate)
        XCTAssertEqual(turned.yaw, Float.pi / 3, accuracy: 1e-5)
        let tilted = MeshWalk.looked(pose, dragX: 0, dragY: 100_000, radiansPerPoint: rate)
        XCTAssertEqual(tilted.pitch, MeshWalk.maxPitch, accuracy: 1e-5)
        XCTAssertEqual(MeshWalk.clampedFieldOfView(500), MeshWalk.fieldOfViewMax, accuracy: 1e-5)
        XCTAssertEqual(MeshWalk.clampedFieldOfView(Float.nan), MeshWalk.fieldOfViewDefault, accuracy: 1e-5)
        XCTAssertEqual(MeshWalk.ringScale(distance: 1), 0.7, accuracy: 1e-5)
        XCTAssertEqual(MeshWalk.ringScale(distance: 100), 2.6, accuracy: 1e-5)
    }
}
