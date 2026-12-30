import XCTest
import UIKit
import simd
@testable import VuuroScan

final class MeshPhotoTexturerTests: XCTestCase {
    private func camera(at position: SIMD3<Float> = .zero, depth: [UInt16]? = nil, confidence: [UInt8]? = nil) -> MeshPhotoTexturer.Camera {
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(position, 1)
        return MeshPhotoTexturer.Camera(
            view: transform.inverse,
            position: position,
            width: 1920,
            height: 1440,
            fx: 1337,
            fy: 1337,
            cx: 960,
            cy: 720,
            depth: depth,
            depthWidth: depth == nil ? 0 : 2,
            depthHeight: depth == nil ? 0 : 2,
            confidence: confidence
        )
    }

    func testPointInFrontProjectsToTheImageCentre() throws {
        let pixel = try XCTUnwrap(MeshPhotoTexturer.project(SIMD3(0, 0, -2), camera()))
        XCTAssertEqual(pixel.x, 960, accuracy: 0.01)
        XCTAssertEqual(pixel.y, 720, accuracy: 0.01)
    }

    func testPointBehindOrTooFarIsNotProjected() {
        XCTAssertNil(MeshPhotoTexturer.project(SIMD3(0, 0, 2), camera()))
        XCTAssertNil(MeshPhotoTexturer.project(SIMD3(0, 0, -7), camera()))
    }

    func testCloserCameraScoresBetter() throws {
        let a = SIMD3<Float>(-0.05, -0.05, -2)
        let b = SIMD3<Float>(0.05, -0.05, -2)
        let c = SIMD3<Float>(0, 0.05, -2)
        let far = try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, camera()))
        let near = try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, camera(at: SIMD3(0, 0, -1))))
        XCTAssertLessThan(near, far)
    }

    func testABlownOutOrBlackSpotInAPhotoScoresWorse() throws {
        let a = SIMD3<Float>(-0.05, -0.05, -2)
        let b = SIMD3<Float>(0.05, -0.05, -2)
        let c = SIMD3<Float>(0, 0.05, -2)
        let plain = try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, camera()))
        var normal = camera()
        normal.brightness = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [120, 120, 120, 120])
        var blownOut = camera()
        blownOut.brightness = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [255, 255, 255, 255])
        var black = camera()
        black.brightness = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [0, 0, 0, 0])
        XCTAssertEqual(try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, normal)), plain, accuracy: plain * 0.001)
        XCTAssertEqual(try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, blownOut)) / plain, MeshPhotoTexturer.badExposurePenalty, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, black)) / plain, MeshPhotoTexturer.badExposurePenalty, accuracy: 0.01)
    }

    func testATiltedViewScoresWorseThanTheSameAreaSeenStraight() throws {
        let a = SIMD3<Float>(-0.05, -0.05, -2)
        let b = SIMD3<Float>(0.05, -0.05, -2)
        let c = SIMD3<Float>(0, 0.05, -2)
        let straight = try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, camera()))
        let angle: Float = .pi / 3
        let position = SIMD3<Float>(2 * sin(angle), 0, -2 + 2 * cos(angle))
        let look = simd_normalize(SIMD3<Float>(0, 0, -2) - position)
        let right = simd_normalize(simd_cross(look, SIMD3<Float>(0, 1, 0)))
        let up = simd_cross(right, look)
        var transform = matrix_identity_float4x4
        transform.columns.0 = SIMD4<Float>(right, 0)
        transform.columns.1 = SIMD4<Float>(up, 0)
        transform.columns.2 = SIMD4<Float>(-look, 0)
        transform.columns.3 = SIMD4<Float>(position, 1)
        let tilted = MeshPhotoTexturer.Camera(view: transform.inverse, position: position, width: 1920, height: 1440, fx: 1337, fy: 1337, cx: 960, cy: 720, depth: nil, depthWidth: 0, depthHeight: 0)
        let side = try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, tilted))
        XCTAssertEqual(side / straight, 4, accuracy: 0.1)
    }

    func testTriangleSeenEdgeOnIsSkipped() {
        let a = SIMD3<Float>(0, -0.05, -2)
        let b = SIMD3<Float>(0, 0.05, -2)
        let c = SIMD3<Float>(0, 0, -2.1)
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera()))
    }

    func testTriangleHiddenBehindSomethingCloserIsSkipped() {
        let a = SIMD3<Float>(-0.05, -0.05, -2)
        let b = SIMD3<Float>(0.05, -0.05, -2)
        let c = SIMD3<Float>(0, 0.05, -2)
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [800, 800, 800, 800])))
        XCTAssertNotNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [2000, 2000, 2000, 2000])))
    }

    func testMainPhotosStopOnceMostOfTheRoomIsCovered() {
        XCTAssertEqual(MeshPhotoTexturer.coverOrder(visible: [0b0011, 0b1110, 0b1000], cameras: 3, words: 1, limit: 3), [1, 0])
        let big: UInt64 = (1 << 60) - 1
        let visible: [UInt64] = [big, 1 << 60, 1 << 61, 1 << 62]
        XCTAssertEqual(MeshPhotoTexturer.mainPhotos(visible: visible, cameras: 4, words: 1, share: 0.9), [0])
        XCTAssertEqual(MeshPhotoTexturer.mainPhotos(visible: visible, cameras: 4, words: 1, share: 1), [0, 1, 2, 3])
        XCTAssertEqual(MeshPhotoTexturer.mainPhotos(visible: visible, cameras: 4, words: 1, limit: 2, share: 1), [0, 1])
        XCTAssertEqual(MeshPhotoTexturer.mainPhotos(visible: [0, 0], cameras: 2, words: 1), [])
    }

    func testKeepsThePhotosThatCoverTheMostNewTriangles() {
        let visible: [UInt64] = [0b0000_1111, 0b0000_0111, 0b1111_0000, 0b0000_0000]
        XCTAssertEqual(MeshPhotoTexturer.coverCameras(visible: visible, cameras: 4, words: 1, limit: 3), [0, 2])
        XCTAssertEqual(MeshPhotoTexturer.coverCameras(visible: visible, cameras: 4, words: 1, limit: 1), [0])
        XCTAssertEqual(MeshPhotoTexturer.coverCameras(visible: [0, 0], cameras: 2, words: 1, limit: 3), [])
        XCTAssertEqual(MeshPhotoTexturer.coverCameras(visible: [0b1111, 0b1111], cameras: 2, words: 1, limit: 1, steadiness: [0.4, 1]), [1])
        XCTAssertEqual(MeshPhotoTexturer.coverCameras(visible: [0b1111, 0b1111], cameras: 2, words: 1, limit: 1), [0])
        XCTAssertEqual(MeshPhotoTexturer.steadiness(motionDegPerS: 0), 1, accuracy: 0.001)
        XCTAssertTrue(MeshPhotoTexturer.lowMemory(available: 100 * 1_048_576))
        XCTAssertFalse(MeshPhotoTexturer.lowMemory(available: 400 * 1_048_576))
        XCTAssertFalse(MeshPhotoTexturer.lowMemory(available: 0))
        XCTAssertEqual(MeshPhotoTexturer.steadiness(motionDegPerS: 40), 0.5, accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.steadiness(motionDegPerS: 40, blurPx: 0), 1, accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.steadiness(motionDegPerS: 0, blurPx: 6), 0.5, accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.blurPenalty(nil), 1, accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.blurPenalty(0), 1, accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.blurPenalty(6), 16, accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.blurPenalty(12), 625, accuracy: 0.001)
        XCTAssertGreaterThan(MeshPhotoTexturer.blurPenalty(13.4), 625)
    }

    func testGainsEvenOutABrighterPhoto() {
        let gains = MeshPhotoTexturer.levelGains(pairs: [(0, 1, Float(log(1.5)))], count: 2)
        XCTAssertEqual(gains[1] / gains[0], 1 / 1.5, accuracy: 0.01)
        XCTAssertEqual(gains[0] * gains[1], 1, accuracy: 0.01)
        XCTAssertEqual(MeshPhotoTexturer.levelGains(pairs: [], count: 2), [1, 1])
        let withIsolated = MeshPhotoTexturer.levelGains(pairs: [(0, 1, Float(log(1.5)))], count: 3)
        XCTAssertEqual(withIsolated[2], 1, accuracy: 0.0001)
        XCTAssertEqual(withIsolated[0] * withIsolated[1], 1, accuracy: 0.01)
        let capped = MeshPhotoTexturer.levelGains(pairs: [(0, 1, Float(log(10.0)))], count: 2)
        XCTAssertEqual(capped[0], MeshPhotoTexturer.maxGain, accuracy: 0.01)
    }

    func testSlopeTooSteepForAPhotoIsStillFilledFromIt() {
        let a = SIMD3<Float>(0, -0.05, -2)
        let b = SIMD3<Float>(0, 0.05, -2)
        let c = SIMD3<Float>(0.01, 0, -2.1)
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera()))
        XCTAssertNotNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [2000, 2000, 2000, 2000]), relaxed: true))
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [800, 800, 800, 800]), relaxed: true))
    }

    func testFillNeedsTheDepthOfThePhotoToSeeTheSpot() {
        let a = SIMD3<Float>(0, -0.05, -2)
        let b = SIMD3<Float>(0, 0.05, -2)
        let c = SIMD3<Float>(0.01, 0, -2.1)
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera(), relaxed: true))
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [0, 0, 0, 0]), relaxed: true))
        XCTAssertTrue(MeshPhotoTexturer.seesSpot(a, b, c, camera(depth: [2000, 2000, 2000, 2000])))
        XCTAssertFalse(MeshPhotoTexturer.seesSpot(a, b, c, camera()))
        XCTAssertFalse(MeshPhotoTexturer.seesSpot(a, b, c, camera(depth: [800, 800, 800, 800])))
        XCTAssertFalse(MeshPhotoTexturer.seesSpot(a, b, c, camera(depth: [2000])))
        XCTAssertFalse(MeshPhotoTexturer.seesSpot(SIMD3(5, 0, -2), SIMD3(5.1, 0, -2), SIMD3(5, 0.1, -2), camera(depth: [2000, 2000, 2000, 2000])))
    }

    func testSomethingInFrontOfACornerHidesTheTriangle() {
        let a = SIMD3<Float>(-0.5, -0.3, -2)
        let b = SIMD3<Float>(0.5, -0.3, -2)
        let c = SIMD3<Float>(0, 0.4, -2)
        XCTAssertNotNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [2000, 2000, 2000, 2000])))
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [2000, 800, 2000, 2000])))
        XCTAssertNotNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [2000, 5000, 2000, 2000])))
        XCTAssertFalse(MeshPhotoTexturer.seesSpot(a, b, c, camera(depth: [2000, 800, 2000, 2000])))
        XCTAssertTrue(MeshPhotoTexturer.seesSpot(a, b, c, camera(depth: [2000, 2000, 2000, 2000])))
    }

    func testLowConfidenceDepthDoesNotCountForAFill() {
        let a = SIMD3<Float>(-0.05, -0.05, -2)
        let b = SIMD3<Float>(0.05, -0.05, -2)
        let c = SIMD3<Float>(0, 0.05, -2)
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [2000, 2000, 2000, 2000], confidence: [0, 0, 0, 0]), relaxed: true))
        XCTAssertNotNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [2000, 2000, 2000, 2000], confidence: [2, 2, 2, 2]), relaxed: true))
        XCTAssertFalse(MeshPhotoTexturer.seesSpot(a, b, c, camera(depth: [2000, 2000, 2000, 2000], confidence: [0, 0, 0, 0])))
        XCTAssertNil(MeshPhotoTexturer.score(a, b, c, camera(depth: [800, 800, 800, 800], confidence: [0, 0, 0, 0])))
        XCTAssertNil(MeshPhotoTexturer.confidenceValues(nil, count: 4))
        XCTAssertNil(MeshPhotoTexturer.confidenceValues(Data([1, 2]), count: 4))
        XCTAssertEqual(MeshPhotoTexturer.confidenceValues(Data([0, 1, 2, 2, 9]), count: 4), [0, 1, 2, 2])
    }

    func testScoreFollowsThePhotoPixelsOnTheTriangle() throws {
        let a = SIMD3<Float>(-0.05, -0.05, -2)
        let b = SIMD3<Float>(0.05, -0.05, -2)
        let c = SIMD3<Float>(0, 0.05, -2)
        let far = try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, camera()))
        let near = try XCTUnwrap(MeshPhotoTexturer.score(a, b, c, camera(at: SIMD3(0, 0, -1))))
        XCTAssertEqual(far / near, 4, accuracy: 0.1)
    }

    func testAPhotoWhoseColourDoesNotMatchTheOthersIsAnOutlier() {
        let wall = SIMD3<Float>(0.8, 0.8, 0.75)
        let flags = MeshPhotoTexturer.outlierFlags([wall, wall * 1.05, SIMD3<Float>(0.2, 0.15, 0.1), wall * 0.97, nil])
        XCTAssertEqual(flags, [false, false, true, false, false])
    }

    func testOutlierCheckNeedsThreePhotos() {
        XCTAssertEqual(MeshPhotoTexturer.outlierFlags([SIMD3<Float>(0.8, 0.8, 0.8), SIMD3<Float>(0.1, 0.1, 0.1)]), [false, false])
        XCTAssertEqual(MeshPhotoTexturer.outlierFlags([SIMD3<Float>(0.8, 0.8, 0.8), nil, nil]), [false, false, false])
    }

    func testPageLimitFollowsTheMemory() {
        let reserve = 2 * MeshPhotoTexturer.minAvailableMemoryBytes
        XCTAssertEqual(MeshPhotoAtlas.pageLimit(available: 0, reserve: reserve), MeshPhotoAtlas.maxPages)
        XCTAssertEqual(MeshPhotoAtlas.pageLimit(available: 2_777 * 1_048_576, reserve: reserve), MeshPhotoAtlas.maxPages)
        XCTAssertEqual(MeshPhotoAtlas.pageLimit(available: 300 * 1_048_576, reserve: reserve), 1)
        XCTAssertEqual(MeshPhotoAtlas.pageLimit(available: 400 * 1_048_576 + 10 * MeshPhotoAtlas.bytesPerPage, reserve: reserve), 10)
    }

    func testPhotoPixelsFollowTheTextureSize() {
        XCTAssertEqual(MeshPhotoTexturer.pixelsAfterLimit(width: 1000, height: 500), 500_000)
        XCTAssertEqual(MeshPhotoTexturer.pixelsAfterLimit(width: 4096, height: 3072), 2048 * 1536)
        XCTAssertEqual(MeshPhotoTexturer.pixelsAfterLimit(width: 3072, height: 4096), 1536 * 2048)
    }

    func testPhotosBestForManyTrianglesJoinAfterCoverage() {
        let visible: [UInt64] = [0b1111, 0b1111, 0b1111]
        let best: [Int32] = [1, 1, 1, 2]
        XCTAssertEqual(MeshPhotoTexturer.choosePhotos(visible: visible, cameras: 3, words: 1, limit: 3, bestCamera: best, minBest: 2), [0, 1])
        XCTAssertEqual(MeshPhotoTexturer.choosePhotos(visible: visible, cameras: 3, words: 1, limit: 3, bestCamera: best, minBest: 1), [0, 1, 2])
        XCTAssertEqual(MeshPhotoTexturer.choosePhotos(visible: visible, cameras: 3, words: 1, limit: 2, bestCamera: best, minBest: 1), [0, 1])
        XCTAssertEqual(MeshPhotoTexturer.choosePhotos(visible: visible, cameras: 3, words: 1, limit: 1, bestCamera: best, minBest: 1), [0])
        XCTAssertEqual(MeshPhotoTexturer.choosePhotos(visible: [0, 0], cameras: 2, words: 1, limit: 3, bestCamera: [], minBest: 1), [])
    }

    func testCornerOutsideThePhotoTakesTheEdgeOfIt() throws {
        let coords = try XCTUnwrap(MeshPhotoTexturer.clampedUVs(SIMD3(0, 0, -2), SIMD3(5, 0, -2), SIMD3(0, 5, -2), camera()))
        XCTAssertEqual(coords[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(coords[2], 1, accuracy: 0.001)
        XCTAssertEqual(coords[5], 0, accuracy: 0.001)
        XCTAssertNil(MeshPhotoTexturer.clampedUVs(SIMD3(0, 0, -2), SIMD3(0, 0, 2), SIMD3(0, 1, -2), camera()))
    }

    func testTrianglesWithNoPhotoTakeTheirNeighboursPhoto() {
        var vertices: [Float] = [0, 0, -2, 0.1, 0, -2, 0, 0.1, -2, 0.1, 0.1, -2, 0.2, 0.1, -2]
        var faces: [UInt32] = [0, 1, 2, 1, 3, 2, 1, 4, 3]
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 5,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 3,
            classes: nil,
            transform: matrix_identity_float4x4
        )
        let world = stride(from: 0, to: vertices.count, by: 3).map { SIMD3<Float>(vertices[$0], vertices[$0 + 1], vertices[$0 + 2]) }
        var slots = [0, -1, -1]
        var uvs = [Float](repeating: 0, count: 18)
        let filled = MeshPhotoTexturer.fillFromNeighbours(part, world: world, valid: [true, true, true], slots: &slots, uvs: &uvs, cameras: [camera(depth: [2000, 2000, 2000, 2000])])
        XCTAssertEqual(filled, 2)
        XCTAssertEqual(slots, [0, 0, 0])
        XCTAssertEqual(uvs[6], 0.5 + 0.1 * 1337 / 2 / 1920, accuracy: 0.001)
        var blindSlots = [0, -1, -1]
        var blindUVs = [Float](repeating: 0, count: 18)
        XCTAssertEqual(MeshPhotoTexturer.fillFromNeighbours(part, world: world, valid: [true, true, true], slots: &blindSlots, uvs: &blindUVs, cameras: [camera()]), 0)
        XCTAssertEqual(blindSlots, [0, -1, -1])
        var blockedSlots = [0, -1, -1]
        XCTAssertEqual(MeshPhotoTexturer.fillFromNeighbours(part, world: world, valid: [true, true, true], slots: &blockedSlots, uvs: &blindUVs, cameras: [camera(depth: [800, 800, 800, 800])]), 0)
        XCTAssertEqual(blockedSlots, [0, -1, -1])
    }

    func testALooseFillTakesTheNeighboursPhotoEvenWhenTheDepthDoesNotAgree() {
        var vertices: [Float] = [0, 0, -2, 0.1, 0, -2, 0, 0.1, -2, 0.1, 0.1, -2, 0.2, 0.1, -2]
        var faces: [UInt32] = [0, 1, 2, 1, 3, 2, 1, 4, 3]
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 5,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 3,
            classes: nil,
            transform: matrix_identity_float4x4
        )
        let world = stride(from: 0, to: vertices.count, by: 3).map { SIMD3<Float>(vertices[$0], vertices[$0 + 1], vertices[$0 + 2]) }
        var strict = [0, -1, -1]
        var uvs = [Float](repeating: 0, count: 18)
        XCTAssertEqual(MeshPhotoTexturer.fillFromNeighbours(part, world: world, valid: [true, true, true], slots: &strict, uvs: &uvs, cameras: [camera(depth: [800, 800, 800, 800])]), 0)
        var loose = [0, -1, -1]
        XCTAssertEqual(MeshPhotoTexturer.fillFromNeighbours(part, world: world, valid: [true, true, true], slots: &loose, uvs: &uvs, cameras: [camera(depth: [800, 800, 800, 800])], requireSight: false), 2)
        XCTAssertEqual(loose, [0, 0, 0])
    }

    private func solidRed() -> MeshPhotoTexturer.Luminance {
        MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [76, 76, 76, 76], rgb: [255, 0, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0])
    }

    func testColourFillGivesAnUnreachedTriangleTheColourOfItsNeighbour() {
        var vertices: [Float] = [0, 0, -2, 0.1, 0, -2, 0, 0.1, -2, 0.1, 0.1, -2, 0.2, 0.1, -2]
        var faces: [UInt32] = [0, 1, 2, 1, 3, 2, 1, 4, 3]
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 5,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 3,
            classes: nil,
            transform: matrix_identity_float4x4
        )
        let world = stride(from: 0, to: vertices.count, by: 3).map { SIMD3<Float>(vertices[$0], vertices[$0 + 1], vertices[$0 + 2]) }
        var tints = [SIMD3<Float>](repeating: SIMD3<Float>(repeating: 1), count: 9)
        let filled = MeshPhotoTexturer.fillColours(part, world: world, valid: [true, true, true], slots: [0, -1, -1], cameras: [camera()], samples: [solidRed()], tints: &tints)
        XCTAssertEqual(filled, 2)
        XCTAssertEqual(tints[0], SIMD3<Float>(repeating: 1))
        for corner in 3..<9 {
            XCTAssertEqual(tints[corner].x, 1, accuracy: 0.001)
            XCTAssertEqual(tints[corner].y, 0, accuracy: 0.001)
        }
    }

    func testColourFillLeavesATriangleWithNoNeighbourGrey() {
        var vertices: [Float] = [0, 0, -2, 0.1, 0, -2, 0, 0.1, -2, 1, 1, -2, 1.1, 1, -2, 1, 1.1, -2]
        var faces: [UInt32] = [0, 1, 2, 3, 4, 5]
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 6,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 2,
            classes: nil,
            transform: matrix_identity_float4x4
        )
        let world = stride(from: 0, to: vertices.count, by: 3).map { SIMD3<Float>(vertices[$0], vertices[$0 + 1], vertices[$0 + 2]) }
        var tints = [SIMD3<Float>](repeating: SIMD3<Float>(repeating: 1), count: 6)
        let filled = MeshPhotoTexturer.fillColours(part, world: world, valid: [true, true], slots: [-1, -1], cameras: [camera()], samples: [solidRed()], tints: &tints)
        XCTAssertEqual(filled, 0)
        for tint in tints {
            XCTAssertEqual(tint, SIMD3<Float>(repeating: MeshPhotoTexturer.unfilledGrey))
        }
    }

    func testEachHoleFixOptionTurnsOnTheStepsItNames() {
        XCTAssertFalse(PhotoHoleFix.off.fillsFromNeighbours)
        XCTAssertTrue(PhotoHoleFix.neighbour.fillsFromNeighbours)
        XCTAssertFalse(PhotoHoleFix.neighbour.removesSlivers)
        XCTAssertTrue(PhotoHoleFix.neighbourThin.removesSlivers)
        XCTAssertFalse(PhotoHoleFix.neighbourThin.fillsColour)
        XCTAssertTrue(PhotoHoleFix.neighbourThinColour.fillsColour)
        XCTAssertFalse(PhotoHoleFix.computerLike.fillsFromNeighbours)
        XCTAssertTrue(PhotoHoleFix.computerLike.removesSlivers)
        XCTAssertTrue(PhotoHoleFix.computerLike.fillsColour)
        XCTAssertEqual(PhotoHoleFixSettings.defaultMode, .computerLike)
        XCTAssertTrue(PhotoHoleFix.allCases.allSatisfy { !$0.sentence.isEmpty && !$0.title.isEmpty })
        XCTAssertEqual(PhotoHoleFixSettings.mode("nonsense"), PhotoHoleFixSettings.defaultMode)
        XCTAssertEqual(PhotoHoleFixSettings.mode("off"), .off)
    }

    func testOnlyLongThinTrianglesAreSlivers() {
        XCTAssertTrue(MeshPhotoTexturer.isSliver(SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0.5, 0.01, 0)))
        XCTAssertFalse(MeshPhotoTexturer.isSliver(SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0.5, 0.5, 0)))
        XCTAssertFalse(MeshPhotoTexturer.isSliver(SIMD3(0, 0, 0), SIMD3(0.1, 0, 0), SIMD3(0.05, 0.001, 0)))
        XCTAssertFalse(MeshPhotoTexturer.isSliver(SIMD3(0, 0, 0), SIMD3(0.1, 0.1, 0), SIMD3(0, 0.1, 0)))
    }

    func testTriangleWithNoNeighbourInAPhotoStaysGrey() {
        var vertices: [Float] = [0, 0, -2, 0.1, 0, -2, 0, 0.1, -2, 1, 1, -2, 1.1, 1, -2, 1, 1.1, -2]
        var faces: [UInt32] = [0, 1, 2, 3, 4, 5]
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 6,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 2,
            classes: nil,
            transform: matrix_identity_float4x4
        )
        let world = stride(from: 0, to: vertices.count, by: 3).map { SIMD3<Float>(vertices[$0], vertices[$0 + 1], vertices[$0 + 2]) }
        var slots = [0, -1]
        var uvs = [Float](repeating: 0, count: 12)
        XCTAssertEqual(MeshPhotoTexturer.fillFromNeighbours(part, world: world, valid: [true, true], slots: &slots, uvs: &uvs, cameras: [camera()]), 0)
        XCTAssertEqual(slots, [0, -1])
    }

    @MainActor
    func testPhotoNotesSayOnePhotoAndTheFilledShare() {
        XCTAssertEqual(MeshViewer.photos(1), "1 photo")
        XCTAssertEqual(MeshViewer.photos(3), "3 photos")
        XCTAssertEqual(MeshViewer.photos(1, kind: "keyframe"), "1 keyframe photo")
        let output = MeshPhotoTexturer.Output(parts: [], images: [], photosUnreadable: 1, facesInPhoto: 80, facesFilled: 15, totalFaces: 100, photosUsed: 2, gains: [], photosLinedUp: 236, photosChecked: 236, photoLimit: 80, photosInTexture: 1)
        let note = MeshViewer.photoTextureNote(output, seconds: 4, dropped: 1, total: 10, realigned: 3)
        XCTAssertTrue(note.hasPrefix("Photo texture from 1 keyframe photo at"))
        XCTAssertTrue(note.contains("80% of the mesh, 15% more filled in from a nearby photo whose depth sees the spot"))
        XCTAssertTrue(note.contains("built in 4 s. 1 of 236 lined up photos really in the texture (236 checked, 2 chosen, limit 80)."))
        XCTAssertTrue(note.contains("3 photos from before a position reset lined up with the mesh again and are among the lined up photos."))
        XCTAssertEqual(MeshViewer.photoCountsText(output), MeshPhotoBuildLog.countsText(linedUp: 236, checked: 236, chosen: 2, limit: 80, inTexture: 1))
        XCTAssertTrue(note.contains("Grey parts are not in any photo."))
        XCTAssertTrue(note.contains("1 photo was left out because the phone lost its position."))
        XCTAssertTrue(note.contains("1 photo could not be opened, so its parts are grey too."))
        let full = MeshPhotoTexturer.Output(parts: [], images: [], photosUnreadable: 0, facesInPhoto: 90, facesFilled: 10, totalFaces: 100, photosUsed: 2, gains: [])
        XCTAssertFalse(MeshViewer.photoTextureNote(full, seconds: 4, dropped: 0, total: 10).contains("Grey"))
    }

    private func fan() -> (MeshPhotoTexturer.PartInput, [SIMD3<Float>]) {
        var vertices: [Float] = [0, 0, -2, 0.1, 0, -2, 0, 0.1, -2, -0.1, 0, -2, 0, -0.1, -2]
        var faces: [UInt32] = [0, 1, 2, 0, 2, 3, 0, 3, 4, 0, 4, 1]
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 5,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 4,
            classes: nil,
            transform: matrix_identity_float4x4
        )
        let world = stride(from: 0, to: vertices.count, by: 3).map { SIMD3<Float>(vertices[$0], vertices[$0 + 1], vertices[$0 + 2]) }
        return (part, world)
    }

    func testNeighboursAreTheTrianglesThatShareAnEdge() {
        let (part, world) = fan()
        let facesOf = MeshPhotoTexturer.facesByVertex(part, vertexCount: world.count, valid: [true, true, true, true])
        XCTAssertEqual(MeshPhotoTexturer.edgeNeighbours(part, facesOf: facesOf, face: 0), [1, 3])
        XCTAssertEqual(MeshPhotoTexturer.edgeNeighbours(part, facesOf: facesOf, face: 2), [1, 3])
    }

    func testPhotoChoiceCostWeighsSharpnessAgainstSeams() throws {
        let alone = try XCTUnwrap(MeshPhotoTexturer.choiceCost(100, best: 100, slot: 1, around: [0, 0]))
        XCTAssertEqual(alone, 2 * MeshPhotoTexturer.photoSwitchCost, accuracy: 0.0001)
        let joined = try XCTUnwrap(MeshPhotoTexturer.choiceCost(200, best: 100, slot: 0, around: [0, 0]))
        XCTAssertEqual(joined, log(2), accuracy: 0.0001)
        XCTAssertLessThan(joined, alone)
        XCTAssertNil(MeshPhotoTexturer.choiceCost(nil, best: 100, slot: 0, around: [0]))
    }

    func testOddTriangleTakesTheNeighboursPhotoWhenItIsNearlyAsGood() {
        let (part, world) = fan()
        let valid = [true, true, true, true]
        var slots = [1, 0, 0, 0]
        var uvs = [Float](repeating: 0, count: 24)
        let cameras = [camera(), camera()]
        let best = [Float](repeating: MeshPhotoTexturer.score(world[0], world[1], world[2], camera()) ?? 0, count: 4)
        let facesOf = MeshPhotoTexturer.facesByVertex(part, vertexCount: world.count, valid: valid)
        let changed = MeshPhotoTexturer.smoothChoices(part, world: world, facesOf: facesOf, valid: valid, best: best, slots: &slots, uvs: &uvs, cameras: cameras, isVisible: { _, _ in true })
        XCTAssertEqual(changed, 1)
        XCTAssertEqual(slots, [0, 0, 0, 0])
        XCTAssertEqual(uvs[0], 0.5, accuracy: 0.001)
    }

    func testOddTriangleKeepsItsPhotoWhenTheNeighboursPhotoIsMuchWorse() {
        let (part, world) = fan()
        let valid = [true, true, true, true]
        var slots = [1, 0, 0, 0]
        var uvs = [Float](repeating: 0, count: 24)
        let near = camera(at: SIMD3(0, 0, -1))
        let cameras = [camera(), near]
        let best = [Float](repeating: MeshPhotoTexturer.score(world[0], world[1], world[2], near) ?? 0, count: 4)
        let facesOf = MeshPhotoTexturer.facesByVertex(part, vertexCount: world.count, valid: valid)
        XCTAssertEqual(MeshPhotoTexturer.smoothChoices(part, world: world, facesOf: facesOf, valid: valid, best: best, slots: &slots, uvs: &uvs, cameras: cameras, isVisible: { slot, face in slot == 0 || face == 0 }), 0)
        XCTAssertEqual(slots, [1, 0, 0, 0])
        let blocked = MeshPhotoTexturer.smoothChoices(part, world: world, facesOf: facesOf, valid: valid, best: best.map { $0 * 10 }, slots: &slots, uvs: &uvs, cameras: cameras, isVisible: { _, _ in false })
        XCTAssertEqual(blocked, 0)
    }

    func testWholePatchMovesToTheSharperPhotoWhenEveryTriangleSeesIt() {
        let (part, world) = fan()
        let valid = [true, true, true, true]
        var slots = [1, 0, 0, 0]
        var uvs = [Float](repeating: 0, count: 24)
        let near = camera(at: SIMD3(0, 0, -1))
        let best = [Float](repeating: MeshPhotoTexturer.score(world[0], world[1], world[2], near) ?? 0, count: 4)
        let facesOf = MeshPhotoTexturer.facesByVertex(part, vertexCount: world.count, valid: valid)
        let changed = MeshPhotoTexturer.smoothChoices(part, world: world, facesOf: facesOf, valid: valid, best: best, slots: &slots, uvs: &uvs, cameras: [camera(), near], isVisible: { _, _ in true })
        XCTAssertEqual(changed, 3)
        XCTAssertEqual(slots, [1, 1, 1, 1])
    }

    func testPatchFollowsThePhotoThatMostTrianglesAroundItUseEvenInAnotherPart() {
        let (part, world) = fan()
        let valid = [true, true, true, true]
        let hints = MeshPhotoTexturer.dominantSlots(parts: [part, part], world: [world, world], valid: [valid, valid], slots: [[0, 0, 0, 0], [1, 1, 1, 0]])
        XCTAssertEqual(hints, [[0, 0, 0, 0], [0, 0, 0, 0]])
        var slots = [1, 1, 1, 1]
        var uvs = [Float](repeating: 0, count: 24)
        let best = [Float](repeating: MeshPhotoTexturer.score(world[0], world[1], world[2], camera()) ?? 0, count: 4)
        let facesOf = MeshPhotoTexturer.facesByVertex(part, vertexCount: world.count, valid: valid)
        XCTAssertEqual(MeshPhotoTexturer.smoothChoices(part, world: world, facesOf: facesOf, valid: valid, best: best, slots: &slots, uvs: &uvs, cameras: [camera(), camera()], isVisible: { _, _ in true }), 0)
        let changed = MeshPhotoTexturer.smoothChoices(part, world: world, facesOf: facesOf, valid: valid, best: best, slots: &slots, uvs: &uvs, cameras: [camera(), camera()], isVisible: { _, _ in true }, hint: { _ in 0 })
        XCTAssertEqual(changed, 4)
        XCTAssertEqual(slots, [0, 0, 0, 0])
    }

    func testPhotoIsAvoidedWhereTheSpotSitsOnADepthEdgeInThatPhoto() {
        let flat = camera(depth: [1000, 1000, 1000, 1000])
        let edge = camera(depth: [1000, 3000, 1000, 1000])
        let pixel = SIMD2<Float>(480, 360)
        XCTAssertEqual(MeshPhotoTexturer.depthEdgePenalty(pixel, along: 1, flat), 1)
        XCTAssertEqual(MeshPhotoTexturer.depthEdgePenalty(pixel, along: 1, edge), MeshPhotoTexturer.edgePenalty)
        XCTAssertEqual(MeshPhotoTexturer.depthEdgePenalty(pixel, along: 1, camera()), 1)
    }

    func testPhotoWhoseDepthDoesNotFitTheSurfaceCostsMore() {
        let flat = camera(depth: [1000, 1000, 1000, 1000])
        let onSurface = MeshPhotoTexturer.depthFitPenalty(SIMD3<Float>(-0.05, -0.05, -1), SIMD3<Float>(0.05, -0.05, -1), SIMD3<Float>(0, 0.05, -1), flat)
        let behind = MeshPhotoTexturer.depthFitPenalty(SIMD3<Float>(-0.05, -0.05, -1.1), SIMD3<Float>(0.05, -0.05, -1.1), SIMD3<Float>(0, 0.05, -1.1), flat)
        XCTAssertEqual(onSurface, 1, accuracy: 0.01)
        XCTAssertGreaterThan(behind, 8)
        XCTAssertLessThanOrEqual(behind, MeshPhotoTexturer.depthFitMax)
        XCTAssertEqual(MeshPhotoTexturer.depthFitPenalty(SIMD3<Float>(-0.05, -0.05, -1.1), SIMD3<Float>(0.05, -0.05, -1.1), SIMD3<Float>(0, 0.05, -1.1), camera()), 1)
    }

    func testTriangleTurnedAwayFromItsPhotoIsFlippedToFaceTheCamera() {
        let a = SIMD3<Float>(0, 2.5, 0), b = SIMD3<Float>(1, 2.5, 0), c = SIMD3<Float>(0, 2.5, 1)
        let below = SIMD3<Float>(0.3, 1.2, 0.3)
        XCTAssertTrue(MeshPhotoTexturer.facesAway((a, c, b), from: below))
        XCTAssertFalse(MeshPhotoTexturer.facesAway((a, b, c), from: below))
    }

    func testFacesWithoutAGoodPointGetNoPhotoHint() {
        let (part, world) = fan()
        let hints = MeshPhotoTexturer.dominantSlots(parts: [part], world: [world], valid: [[true, false, true, true]], slots: [[-1, 0, -1, -1]])
        XCTAssertEqual(hints, [[-1, -1, -1, -1]])
        XCTAssertEqual(MeshPhotoTexturer.hintCell(SIMD3(0.05, -0.05, 0.25)), SIMD3<Int32>(0, -1, 2))
    }

    func testSeamShadeSpreadsAcrossTheWholePatchNotJustTheEdge() {
        let count = 22
        var neighbours: [[Int32]] = []
        var fixed: [Bool] = []
        for node in 0..<count {
            var around: [Int32] = []
            if node > 0 {
                around.append(Int32(node - 1))
            }
            if node < count - 1 {
                around.append(Int32(node + 1))
            }
            neighbours.append(around)
            fixed.append(node == 0 || node == count - 1)
        }
        var value: [SIMD3<Float>] = fixed.map { isFixed -> SIMD3<Float> in
            isFixed ? SIMD3<Float>(repeating: 0.3) : SIMD3<Float>(repeating: 0)
        }
        MeshPhotoTexturer.spreadSeams(&value, fixed: fixed, neighbours: neighbours)
        XCTAssertEqual(value[0].x, 0.3, accuracy: 0.0001)
        XCTAssertGreaterThan(value[count / 2].x, 0.25)
        XCTAssertLessThan(value[count / 2].x, 0.3)
        var lonely = [SIMD3<Float>](repeating: .zero, count: 3)
        MeshPhotoTexturer.spreadSeams(&lonely, fixed: [false, false, false], neighbours: [[1], [0, 2], [1]])
        XCTAssertEqual(lonely, [SIMD3<Float>](repeating: .zero, count: 3))
    }

    func testSeamMeetsInTheMiddleAndFadesIntoTheDarkerPhoto() {
        let (part, world) = fan()
        let valid = [true, true, true, true]
        let slots = [0, 1, 1, 1]
        let bright = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [180, 180, 180, 180])
        let dark = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [120, 120, 120, 120])
        let shades = MeshPhotoTexturer.seamShades(part, world: world, valid: valid, slots: slots, cameras: [camera(), camera()], samples: [bright, dark], gains: [1, 1])
        XCTAssertEqual(shades.count, 12)
        for corner in 0..<3 {
            XCTAssertEqual(shades[corner], (120.0 / 180.0).squareRoot(), accuracy: 0.01)
        }
        XCTAssertEqual(shades[3], (180.0 / 120.0).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(shades[4], (180.0 / 120.0).squareRoot(), accuracy: 0.01)
        XCTAssertGreaterThan(shades[5], 1)
        XCTAssertLessThan(shades[5], shades[3])
    }

    func testSeamLeavesOutBlownOutSamplesFollowsTheGainAndStaysWithinTheLimit() {
        let (part, world) = fan()
        let valid = [true, true, true, true]
        let slots = [0, 1, 1, 1]
        let blown = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [250, 250, 250, 250])
        let dark = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [50, 50, 50, 50])
        let skipped = MeshPhotoTexturer.seamShades(part, world: world, valid: valid, slots: slots, cameras: [camera(), camera()], samples: [blown, dark], gains: [1, 1])
        XCTAssertEqual(skipped, [Float](repeating: 1, count: 12))
        let light = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [200, 200, 200, 200])
        let half = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [100, 100, 100, 100])
        let evened = MeshPhotoTexturer.seamShades(part, world: world, valid: valid, slots: slots, cameras: [camera(), camera()], samples: [light, half], gains: [0.5, 1])
        XCTAssertEqual(evened[0], 1, accuracy: 0.001)
        XCTAssertEqual(evened[3], 1, accuracy: 0.001)
        let bright = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [240, 240, 240, 240])
        let deep = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [20, 20, 20, 20])
        let capped = MeshPhotoTexturer.seamShades(part, world: world, valid: valid, slots: slots, cameras: [camera(), camera()], samples: [bright, deep], gains: [1, 1])
        XCTAssertEqual(capped[0], exp(-MeshPhotoTexturer.seamBlendLimit), accuracy: 0.001)
        XCTAssertEqual(capped[3], exp(MeshPhotoTexturer.seamBlendLimit), accuracy: 0.001)
        let noSamples = MeshPhotoTexturer.seamShades(part, world: world, valid: valid, slots: slots, cameras: [camera(), camera()], samples: [nil, nil], gains: [1, 1])
        XCTAssertEqual(noSamples, [Float](repeating: 1, count: 12))
    }

    func testSeamSampleIsTheSpotItselfNotDarkThingsNextToIt() throws {
        var rgb = [UInt8](repeating: 20, count: 4 * 4 * 3)
        for channel in 0..<3 {
            rgb[(2 * 4 + 2) * 3 + channel] = 200
        }
        let sample = MeshPhotoTexturer.Luminance(width: 4, height: 4, values: [UInt8](repeating: 20, count: 16), rgb: rgb)
        let colour = try XCTUnwrap(MeshPhotoTexturer.softColour(SIMD3<Float>(0, 0, -2), camera(), sample))
        XCTAssertEqual(colour.x, 200.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(colour.z, 200.0 / 255.0, accuracy: 0.001)
    }

    func testSeamEvensOutAColourTintBetweenPhotos() {
        let (part, world) = fan()
        let valid = [true, true, true, true]
        let slots = [0, 1, 1, 1]
        let warm = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [160, 160, 160, 160], rgb: Array([UInt8]([200, 150, 100]).repeated(4)))
        let neutral = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [150, 150, 150, 150], rgb: Array([UInt8]([150, 150, 150]).repeated(4)))
        let tints = MeshPhotoTexturer.seamTints(part, world: world, valid: valid, slots: slots, cameras: [camera(), camera()], samples: [warm, neutral], gains: [1, 1])
        XCTAssertEqual(tints.count, 12)
        XCTAssertEqual(tints[0].x, (150.0 / 200.0).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(tints[0].y, 1, accuracy: 0.01)
        XCTAssertEqual(tints[0].z, (150.0 / 100.0).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(tints[3].x, (200.0 / 150.0).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(tints[3].z, (100.0 / 150.0).squareRoot(), accuracy: 0.01)
    }

    func testLiftMovesIntoThePhotoGainWithinItsHeadroom() {
        var tints: [[SIMD3<Float>]] = [[
            SIMD3(1.3, 0.6, 1), SIMD3(1, 1, 1), SIMD3(1, 1, 1),
            SIMD3(0.9, 0.9, 0.9), SIMD3(0.8, 0.8, 0.8), SIMD3(0.9, 0.9, 0.9)
        ]]
        let lift = MeshPhotoTexturer.foldLift(tints: &tints, slots: [[0, 1]], headroom: [1.2, 2])
        XCTAssertEqual(lift[0], 1.2, accuracy: 0.001)
        XCTAssertEqual(lift[1], 1, accuracy: 0.001)
        XCTAssertEqual(tints[0][0].x, 1, accuracy: 0.001)
        XCTAssertEqual(tints[0][0].y, 0.5, accuracy: 0.001)
        XCTAssertEqual(tints[0][1].x, 1 / 1.2, accuracy: 0.001)
        XCTAssertEqual(tints[0][4].x, 0.8, accuracy: 0.001)
    }

    func testLiftHeadroomKeepsTheBrightestPartOfThePhotoFromBurning() {
        let grey = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [128, 128, 128, 128], rgb: Array([UInt8]([128, 128, 128]).repeated(4)))
        XCTAssertEqual(MeshPhotoTexturer.liftHeadroom(grey, gain: 1), exp(MeshPhotoTexturer.seamBlendLimit), accuracy: 0.001)
        let white = MeshPhotoTexturer.Luminance(width: 2, height: 2, values: [245, 245, 245, 245], rgb: Array([UInt8]([245, 245, 245]).repeated(4)))
        XCTAssertEqual(MeshPhotoTexturer.liftHeadroom(white, gain: 1), 0.98 / (245.0 / 255.0), accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.liftHeadroom(white, gain: 2), 1, accuracy: 0.001)
        XCTAssertEqual(MeshPhotoTexturer.liftHeadroom(nil, gain: 1), 1)
    }

    func testFloorWithNoPhotoTakesTheMedianColourOfTheSeenFloor() {
        let count = MeshPhotoTexturer.minFloorFacesForMedian + 1
        var vertices: [Float] = []
        var faces: [UInt32] = []
        for index in 0..<count {
            let x = Float(index) * 0.02 - 0.2
            vertices.append(contentsOf: [x, 0, -2, x + 0.01, 0, -2, x, 0.01, -2])
            faces.append(contentsOf: [UInt32(index * 3), UInt32(index * 3 + 1), UInt32(index * 3 + 2)])
        }
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: count * 3,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: count,
            classes: Data(repeating: MeshPhotoTexturer.floorClass, count: count),
            transform: matrix_identity_float4x4
        )
        let world = stride(from: 0, to: vertices.count, by: 3).map { SIMD3<Float>(vertices[$0], vertices[$0 + 1], vertices[$0 + 2]) }
        var slots = [Int](repeating: 0, count: count)
        slots[count - 1] = -1
        var tints = [SIMD3<Float>](repeating: SIMD3<Float>(repeating: 1), count: count * 3)
        let filled = MeshPhotoTexturer.fillColours(part, world: world, valid: [Bool](repeating: true, count: count), slots: slots, cameras: [camera()], samples: [solidRed()], tints: &tints)
        XCTAssertEqual(filled, 1)
        XCTAssertEqual(tints[(count - 1) * 3].x, 1, accuracy: 0.001)
        XCTAssertEqual(tints[(count - 1) * 3].y, 0, accuracy: 0.001)
        XCTAssertNil(MeshPhotoTexturer.floorMedian([SIMD3<Float>](repeating: .one, count: MeshPhotoTexturer.minFloorFacesForMedian - 1)))
    }
}

private extension Array {
    func repeated(_ times: Int) -> [Element] {
        (0..<times).flatMap { _ in self }
    }
}

final class LidarStorageBudgetTests: XCTestCase {
    func testLevels() {
        XCTAssertEqual(LidarStorageBudget.level(freeMB: 5000), .ok)
        XCTAssertEqual(LidarStorageBudget.level(freeMB: 1500), .low)
        XCTAssertEqual(LidarStorageBudget.level(freeMB: 900), .full)
    }

    func testMinutesAndAreaLeftMatchMarksRun() {
        XCTAssertEqual(LidarStorageBudget.minutesLeft(freeMB: 1024 + 570), 10)
        XCTAssertEqual(LidarStorageBudget.squareMetresLeft(freeMB: 1024 + 610), 100)
        XCTAssertEqual(LidarStorageBudget.minutesLeft(freeMB: 500), 0)
    }

    func testMinutesLeftUsesTheRateMeasuredInThisRun() {
        XCTAssertEqual(LidarStorageBudget.minutesLeft(freeMB: 1024 + 300, mbPerMinute: 30), 10)
        XCTAssertEqual(LidarStorageBudget.minutesLeft(freeMB: 1024 + 570, mbPerMinute: nil), 10)
        XCTAssertEqual(LidarStorageBudget.minutesLeft(freeMB: 1024 + 570, mbPerMinute: 0), 10)
        XCTAssertEqual(LidarStorageBudget.minutesLeft(freeMB: 1024 + 570, mbPerMinute: .infinity), 10)
        XCTAssertTrue(LidarStorageBudget.lowNote(freeMB: 1024 + 300, mbPerMinute: 30).contains("10"))
    }

    func testProgressOnlyMovesForwardAndStaysInRange() {
        let monitor = MeshPhotoTexturer.Monitor()
        monitor.report(0.4)
        monitor.report(0.2)
        XCTAssertEqual(monitor.fraction, 0.4, accuracy: 1e-9)
        monitor.beginStage()
        monitor.tick(of: 2, from: 0.4, to: 0.6)
        XCTAssertEqual(monitor.fraction, 0.5, accuracy: 1e-9)
        monitor.report(3)
        XCTAssertEqual(monitor.fraction, 1, accuracy: 1e-9)
        monitor.endStage("visibility")
        XCTAssertEqual(monitor.stages.map(\.name), ["visibility"])
        XCTAssertGreaterThanOrEqual(monitor.stages[0].seconds, 0)
    }

    func testCancelledPhotoTextureStopsBeforeLoadingPhotos() throws {
        let photo = FileManager.default.temporaryDirectory.appendingPathComponent("vuuro-cancel-\(UUID().uuidString).jpg")
        try Data([0]).write(to: photo)
        defer { try? FileManager.default.removeItem(at: photo) }
        let frame = MeshFrame(index: 0, cameraTransform: matrix_identity_float4x4, verticalFieldOfView: 60, imageURL: photo, imageWidth: 1920, imageHeight: 1440, fx: 1337, fy: 1337, cx: 960, cy: 720, depthURL: nil, confidenceURL: nil, depthWidth: 0, depthHeight: 0)
        var vertices: [Float] = [-0.05, -0.05, -2, 0.05, -0.05, -2, 0, 0.05, -2]
        var faces: [UInt32] = [0, 1, 2]
        let part = MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 3,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 1,
            classes: nil,
            transform: matrix_identity_float4x4
        )
        let monitor = MeshPhotoTexturer.Monitor()
        monitor.cancel()
        switch MeshPhotoTexturer.texture(parts: [part], frames: [frame], monitor: monitor) {
        case .success:
            XCTFail("A cancelled photo texture must not finish")
        case .failure(let error):
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(monitor.fraction, 0, accuracy: 1e-9)
    }

    func testPhotoBuildTimeIsKeptPerCaptureAndReadsPlainly() throws {
        let suite = "vuuro-photo-build-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let capture = URL(fileURLWithPath: "/tmp/20261112-154844-C964E7F5")
        XCTAssertNil(try MeshPhotoBuildLog.load(capture: capture, defaults: defaults).get())
        let entry = MeshPhotoBuildLog.Entry(
            finishedAt: Date(timeIntervalSince1970: 0),
            seconds: 192,
            outcome: .done,
            percentDone: 100,
            debugBuild: true,
            triangles: 830283,
            photosUsed: 40,
            stages: [MeshPhotoBuildLog.Stage(name: "visibility", seconds: 150.4), MeshPhotoBuildLog.Stage(name: "3D scene", seconds: 4)]
        )
        try MeshPhotoBuildLog.save(entry, capture: capture, defaults: defaults).get()
        XCTAssertEqual(try MeshPhotoBuildLog.load(capture: capture, defaults: defaults).get(), entry)
        XCTAssertNil(try MeshPhotoBuildLog.load(capture: URL(fileURLWithPath: "/tmp/other"), defaults: defaults).get())
        XCTAssertEqual(MeshPhotoBuildLog.text(entry), "3 min 12 s, Debug build, 40 photos, 830,283 triangles")
        XCTAssertEqual(MeshPhotoBuildLog.stagesText(entry), "visibility 2 min 30 s, 3D scene 4 s")
        let cancelled = MeshPhotoBuildLog.Entry(finishedAt: Date(), seconds: 20, outcome: .cancelled, percentDone: 37, debugBuild: false, triangles: 1, photosUsed: 0, stages: [])
        XCTAssertEqual(MeshPhotoBuildLog.text(cancelled), "20 s, Release build, cancelled at 37%")
    }

    func testPhotoBuildSaysLinedUpAndReallyUsedPhotos() throws {
        let suite = "vuuro-photo-build-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let capture = URL(fileURLWithPath: "/tmp/20261125-101010-AAAA")
        let entry = MeshPhotoBuildLog.Entry(finishedAt: Date(timeIntervalSince1970: 0), seconds: 30, outcome: .done, percentDone: 100, debugBuild: false, triangles: 400000, photosUsed: 74, stages: [], photosLinedUp: 374, photosChecked: 240, photoLimit: 80, photosInTexture: 71)
        try MeshPhotoBuildLog.save(entry, capture: capture, defaults: defaults).get()
        XCTAssertEqual(try MeshPhotoBuildLog.load(capture: capture, defaults: defaults).get(), entry)
        XCTAssertEqual(MeshPhotoBuildLog.text(entry), "30 s, Release build, 71 of 374 lined up photos really in the texture (240 checked, 74 chosen, limit 80), 400,000 triangles")
        let older = Data(#"{"finishedAt":0,"seconds":5,"outcome":"done","percentDone":100,"debugBuild":true,"triangles":10,"photosUsed":3,"stages":[]}"#.utf8)
        defaults.set(older, forKey: MeshPhotoBuildLog.key(capture))
        let loaded = try XCTUnwrap(try MeshPhotoBuildLog.load(capture: capture, defaults: defaults).get())
        XCTAssertNil(loaded.photosLinedUp)
        XCTAssertEqual(MeshPhotoBuildLog.text(loaded), "5 s, Debug build, 3 photos, 10 triangles")
    }

    func testCorruptPhotoBuildTimeIsAnErrorNotNothing() throws {
        let suite = "vuuro-photo-build-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let capture = URL(fileURLWithPath: "/tmp/broken")
        defaults.set(Data("nope".utf8), forKey: MeshPhotoBuildLog.key(capture))
        XCTAssertThrowsError(try MeshPhotoBuildLog.load(capture: capture, defaults: defaults).get())
        MeshPhotoBuildLog.forget(capture: capture, defaults: defaults)
        XCTAssertNil(try MeshPhotoBuildLog.load(capture: capture, defaults: defaults).get())
    }

    func testMeasuredStorageRateWaitsForAMinuteOfRecording() throws {
        XCTAssertNil(LidarStorageBudget.measuredRate(bytes: 4 * 1_048_576, durationS: 12))
        XCTAssertNil(LidarStorageBudget.measuredRate(bytes: 50 * 1_048_576, durationS: 59))
        let rate = try XCTUnwrap(LidarStorageBudget.measuredRate(bytes: 57 * 1_048_576, durationS: 60))
        XCTAssertEqual(rate, 57, accuracy: 0.01)
    }

    func testMBPerMinute() throws {
        let rate = try XCTUnwrap(LidarStorageBudget.mbPerMinute(bytes: 42 * 1_048_576, durationS: 60))
        XCTAssertEqual(rate, 42, accuracy: 0.01)
        XCTAssertNil(LidarStorageBudget.mbPerMinute(bytes: 1_048_576, durationS: 5))
        XCTAssertNil(LidarStorageBudget.mbPerMinute(bytes: 0, durationS: 60))
    }

    func testOlderStatsWithoutDiskStillDecode() throws {
        let json = """
        {"frames":0,"depth_frames":0,"mesh_anchors":0,"mesh_vertices":0,"mesh_faces":0,"frame_bytes":0,"mesh_bytes":0,"scene_depth_seen":false,"mesh_seen":false,"classification_seen":false,"worst_thermal_state":0,"lowest_free_memory_mb":0,"write_failures":0,"skipped_busy_frames":0}
        """
        let stats = try JSONDecoder().decode(LidarCaptureStats.self, from: Data(json.utf8))
        XCTAssertNil(stats.lowestFreeDiskMB)
    }
}

final class PhotoHoleFixPipelineTests: XCTestCase {
    private func redPhoto() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vuuro-holefix-\(UUID().uuidString).jpg")
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 48))
        let data = renderer.jpegData(withCompressionQuality: 0.9) { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        }
        try data.write(to: url)
        return url
    }

    private func part() -> MeshPhotoTexturer.PartInput {
        var vertices: [Float] = [
            -0.05, -0.05, -2, 0.05, -0.05, -2, 0, 0.05, -2,
            0.1, 0.1, 2,
            0.05, 0, -3,
            -0.6, -0.3, -2, 0.6, -0.3, -2, 0, -0.29, -2
        ]
        var faces: [UInt32] = [0, 1, 2, 1, 3, 2, 1, 4, 2, 5, 6, 7]
        return MeshPhotoTexturer.PartInput(
            vertices: vertices.withUnsafeMutableBytes { Data($0) },
            vertexCount: 8,
            faces: faces.withUnsafeMutableBytes { Data($0) },
            faceCount: 4,
            classes: nil,
            transform: matrix_identity_float4x4
        )
    }

    private func run(_ fix: PhotoHoleFix, photo: URL) throws -> MeshPhotoTexturer.Output {
        let frame = MeshFrame(index: 0, cameraTransform: matrix_identity_float4x4, verticalFieldOfView: 60, imageURL: photo, imageWidth: 1920, imageHeight: 1440, fx: 1337, fy: 1337, cx: 960, cy: 720, depthURL: nil, confidenceURL: nil, depthWidth: 0, depthHeight: 0)
        switch MeshPhotoTexturer.texture(parts: [part()], frames: [frame], holeFix: fix) {
        case .success(let output):
            return output
        case .failure(let error):
            throw error
        }
    }

    func testEachHoleFixOptionChangesWhatTheBuildDoes() throws {
        let photo = try redPhoto()
        defer { try? FileManager.default.removeItem(at: photo) }

        let off = try run(.off, photo: photo)
        XCTAssertEqual(off.facesLoose, 0)
        XCTAssertEqual(off.facesThin, 0)
        XCTAssertEqual(off.facesColoured, 0)

        let neighbour = try run(.neighbour, photo: photo)
        XCTAssertGreaterThan(neighbour.facesLoose, 0)
        XCTAssertEqual(neighbour.facesThin, 0)
        XCTAssertEqual(neighbour.facesColoured, 0)

        let thin = try run(.neighbourThin, photo: photo)
        XCTAssertGreaterThan(thin.facesLoose, 0)
        XCTAssertGreaterThan(thin.facesThin, 0)
        XCTAssertEqual(thin.facesColoured, 0)
        XCTAssertFalse(thin.parts.flatMap(\.groups).contains { $0.colourFill })

        let colour = try run(.neighbourThinColour, photo: photo)
        XCTAssertEqual(colour.holeFix, .neighbourThinColour)
        XCTAssertEqual(colour.facesThin, thin.facesThin)
        XCTAssertTrue(colour.parts.flatMap(\.groups).allSatisfy { $0.colourFill == ($0.slot < 0) })

        let computer = try run(.computerLike, photo: photo)
        XCTAssertEqual(computer.facesLoose, 0)
        XCTAssertEqual(computer.facesThin, thin.facesThin)
        XCTAssertTrue(computer.parts.flatMap(\.groups).allSatisfy { $0.colourFill == ($0.slot < 0) })
    }
}
