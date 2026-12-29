import ARKit
import XCTest
@testable import VuuroScan

@MainActor
final class RoomPhotoCaptureCoordinatorTests: XCTestCase {

    func testHeadingDegUsesCameraYawDeltaFromStart() {
        let heading = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: 45.0,
            cameraYawAtStartDeg: 0.0,
            cameraYawAtShutterDeg: 10.0
        )
        XCTAssertEqual(heading, 55.0, accuracy: 1e-9)
    }

    func testHeadingDegDiffersWhenSeededFromFloorYawInsteadOfCameraYaw() {
        let correct = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: 45.0,
            cameraYawAtStartDeg: 0.0,
            cameraYawAtShutterDeg: 10.0
        )
        let floorYawSeeded = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: 45.0,
            cameraYawAtStartDeg: 90.0,
            cameraYawAtShutterDeg: 10.0
        )
        XCTAssertEqual(correct, 55.0, accuracy: 1e-9)
        XCTAssertEqual(floorYawSeeded, 325.0, accuracy: 1e-9)
        XCTAssertNotEqual(correct, floorYawSeeded)
    }

    func testHeadingDegWrapsAroundZero() {
        let heading = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: 350.0,
            cameraYawAtStartDeg: 350.0,
            cameraYawAtShutterDeg: 10.0
        )
        XCTAssertEqual(heading, 10.0, accuracy: 1e-9)
    }

    func testHeadingDegWithNilCompassFallsBackToAbsoluteCameraYaw() {
        let heading = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: nil,
            cameraYawAtStartDeg: 90.0,
            cameraYawAtShutterDeg: 100.0
        )
        XCTAssertEqual(heading, 100.0, accuracy: 1e-9)
    }

    func testHeadingDegWithNilCameraYawUsesCompassWithoutDelta() {
        let heading = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: 45.0,
            cameraYawAtStartDeg: nil,
            cameraYawAtShutterDeg: 10.0
        )
        XCTAssertEqual(heading, 45.0, accuracy: 1e-9)
    }

    func testHeadingDegNormalizesNegativeCompass() {
        let heading = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: -10.0,
            cameraYawAtStartDeg: 0.0,
            cameraYawAtShutterDeg: 0.0
        )
        XCTAssertEqual(heading, 350.0, accuracy: 1e-9)
    }

    func testHeadingDegResultAlwaysInZeroTo360() {
        for base in stride(from: -720.0, through: 720.0, by: 45.0) {
            for delta in stride(from: -720.0, through: 720.0, by: 45.0) {
                let heading = RoomPhotoCaptureCoordinator.headingDeg(
                    compassHeadingDeg: base,
                    cameraYawAtStartDeg: 0.0,
                    cameraYawAtShutterDeg: delta
                )
                XCTAssertGreaterThanOrEqual(heading, 0.0)
                XCTAssertLessThan(heading, 360.0)
            }
        }
    }

    private func cameraTransform(yawDeg: Float, x: Float = 0, z: Float = 0) -> simd_float4x4 {
        let r = yawDeg * .pi / 180
        return simd_float4x4(
            SIMD4<Float>(cos(r), 0, -sin(r), 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(sin(r), 0, cos(r), 0),
            SIMD4<Float>(x, 0, z, 1)
        )
    }

    private func forwardXZ(_ transform: simd_float4x4) -> SIMD2<Double> {
        SIMD2<Double>(Double(-transform.columns.2.x), Double(-transform.columns.2.z))
    }

    private func coveredDirection(compass: Double?, startYaw: Float, shutterYaw: Float) -> (direction: SIMD2<Double>, expected: SIMD2<Double>) {
        let start = cameraTransform(yawDeg: startYaw)
        let shutter = cameraTransform(yawDeg: shutterYaw)
        let yawStart = RoomPhotoCaptureCoordinator.yawDeg(start)
        let heading = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: compass,
            cameraYawAtStartDeg: yawStart,
            cameraYawAtShutterDeg: RoomPhotoCaptureCoordinator.yawDeg(shutter)
        )
        let coverage = RoomPhotoCoverage(
            outline: [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 3), CGPoint(x: 0, y: 3)],
            roomHeadingDeg: RoomPhotoCaptureCoordinator.coverageReferenceDeg(
                compassHeadingDeg: compass,
                cameraYawAtStartDeg: yawStart
            )
        )
        return (coverage.directionVector(cameraHeadingDeg: heading), forwardXZ(shutter))
    }

    func testCoverageDirectionMatchesTheCameraForwardForAnyStartAndCompass() {
        for compass in [nil, 0.0, 37.0, 200.0, 359.0] as [Double?] {
            for startYaw in stride(from: Float(0), to: 360, by: 23) {
                for shutterYaw in stride(from: Float(0), to: 360, by: 29) {
                    let result = coveredDirection(compass: compass, startYaw: startYaw, shutterYaw: shutterYaw)
                    XCTAssertEqual(result.direction.x, result.expected.x, accuracy: 1e-4, "compass \(String(describing: compass)) start \(startYaw) shutter \(shutterYaw)")
                    XCTAssertEqual(result.direction.y, result.expected.y, accuracy: 1e-4, "compass \(String(describing: compass)) start \(startYaw) shutter \(shutterYaw)")
                }
            }
        }
    }

    func testPhotoFacingTheFarWallCoversThatWall() {
        let start = cameraTransform(yawDeg: 0)
        let shutter = cameraTransform(yawDeg: 180, x: 2, z: 1.5)
        let yawStart = RoomPhotoCaptureCoordinator.yawDeg(start)
        var tracker = RoomPhotoCoverageTracker(
            outline: [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 3), CGPoint(x: 0, y: 3)],
            roomHeadingDeg: RoomPhotoCaptureCoordinator.coverageReferenceDeg(compassHeadingDeg: 37, cameraYawAtStartDeg: yawStart)
        )
        let heading = RoomPhotoCaptureCoordinator.headingDeg(
            compassHeadingDeg: 37,
            cameraYawAtStartDeg: yawStart,
            cameraYawAtShutterDeg: RoomPhotoCaptureCoordinator.yawDeg(shutter)
        )
        tracker.record(positionM: CGPoint(x: 2, y: 1.5), cameraHeadingDeg: heading)
        XCTAssertEqual(tracker.coverage.coveredWalls, [2], "the camera faces +Z, so the wall at z = 3 must be the one covered")
    }

    func testCameraYawDegReturnsNilWithoutAFrame() {
        let session = ARSession()
        XCTAssertNil(RoomPhotoCaptureCoordinator.cameraYawDeg(from: session))
    }

    func testOnlyNormalTrackingMovesTheMinimapDot() {
        XCTAssertTrue(RoomPhotoCaptureCoordinator.isTrackingNormal(.normal))
        XCTAssertFalse(RoomPhotoCaptureCoordinator.isTrackingNormal(.limited(.relocalizing)))
        XCTAssertFalse(RoomPhotoCaptureCoordinator.isTrackingNormal(.limited(.excessiveMotion)))
        XCTAssertFalse(RoomPhotoCaptureCoordinator.isTrackingNormal(.notAvailable))
    }

    func testLandscapeHintHidesOnlyWhenThePhoneIsSideways() {
        XCTAssertFalse(RoomPhotoCaptureCoordinator.isHeldSideways(.right))
        XCTAssertFalse(RoomPhotoCaptureCoordinator.isHeldSideways(.left))
        XCTAssertTrue(RoomPhotoCaptureCoordinator.isHeldSideways(.up))
        XCTAssertTrue(RoomPhotoCaptureCoordinator.isHeldSideways(.down))
    }

    func testImageOrientationFollowsHowThePhoneIsHeld() {
        func transform(imageX: SIMD3<Float>, imageY: SIMD3<Float>) -> simd_float4x4 {
            simd_float4x4(
                SIMD4<Float>(imageX, 0),
                SIMD4<Float>(imageY, 0),
                SIMD4<Float>(simd_cross(imageX, imageY), 0),
                SIMD4<Float>(0, 0, 0, 1)
            )
        }
        let portrait = transform(imageX: SIMD3<Float>(0, -1, 0), imageY: SIMD3<Float>(1, 0, 0))
        let landscapeRight = transform(imageX: SIMD3<Float>(1, 0, 0), imageY: SIMD3<Float>(0, 1, 0))
        let landscapeLeft = transform(imageX: SIMD3<Float>(-1, 0, 0), imageY: SIMD3<Float>(0, -1, 0))
        XCTAssertEqual(RoomPhotoCaptureCoordinator.imageOrientation(portrait), .right)
        XCTAssertEqual(RoomPhotoCaptureCoordinator.imageOrientation(landscapeRight), .up)
        XCTAssertEqual(RoomPhotoCaptureCoordinator.imageOrientation(landscapeLeft), .down)
    }

    func testAFloorWithoutCornersUsesTheSameOriginAsTheExport() {
        var transform = matrix_identity_float4x4
        transform.columns.3 = simd_float4(5, -1.2, 7, 1)
        let dimensions = simd_float3(4, 3, 0)
        let frame = RoomPhotoCaptureCoordinator.outlineFrame(transform: transform, dimensions: dimensions, polygonCorners: [])
        let exported = CapturedRoomExporter.worldCorners(transform: transform, dimensions: dimensions, polygonCorners: [])
        XCTAssertEqual(frame.minXZ.x, exported.map { $0[0] }.min() ?? .nan, accuracy: 1e-6)
        XCTAssertEqual(frame.minXZ.y, exported.map { $0[2] }.min() ?? .nan, accuracy: 1e-6)
        XCTAssertNotEqual(frame.minXZ, .zero)
        XCTAssertEqual(frame.local.count, 4)
        XCTAssertEqual(frame.local.map(\.x).min() ?? .nan, 0, accuracy: 1e-6)
        XCTAssertEqual(frame.local.map(\.y).min() ?? .nan, 0, accuracy: 1e-6)
    }

    func testAPhotoTakenWhileTurningIsFlaggedAndAStillOneIsNot() {
        let still = matrix_identity_float4x4
        let turned = simd_float4x4(simd_quatf(angle: .pi / 6, axis: SIMD3<Float>(0, 1, 0)))
        let moving = RoomPhotoCaptureCoordinator.shotBlurPx(from: (still, 1.0), to: (turned, 1.1), exposureS: 1.0 / 60, focalPx: 1400)
        XCTAssertGreaterThan(moving ?? 0, RoomPhotoCaptureCoordinator.shakyShotBlurPx)
        let held = RoomPhotoCaptureCoordinator.shotBlurPx(from: (still, 1.0), to: (still, 1.1), exposureS: 1.0 / 60, focalPx: 1400)
        XCTAssertEqual(held ?? -1, 0, accuracy: 1e-4)
        XCTAssertNil(RoomPhotoCaptureCoordinator.shotBlurPx(from: (still, 1.0), to: (turned, 1.0), exposureS: 1.0 / 60, focalPx: 1400))
    }
}
