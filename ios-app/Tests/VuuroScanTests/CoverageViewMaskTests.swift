import XCTest
import simd
@testable import VuuroScan

final class CoverageViewMaskTests: XCTestCase {
    private let wall: Set<CoverageCell> = [CoverageCell(x: 0, z: 8)]

    func testACellNeverSeenCountsAsOneSided() {
        let mask = CoverageViewMask()
        XCTAssertEqual(mask.oneSided(in: wall), wall)
    }

    func testOneViewpointIsOneSided() {
        var mask = CoverageViewMask()
        mask.observe(wall, camera: SIMD2<Float>(0.1, 0), forward: SIMD2<Float>(0, 1))
        XCTAssertEqual(mask.oneSided(in: wall), wall)
    }

    func testViewsFromTwoDifferentSidesAreEnough() {
        var mask = CoverageViewMask()
        mask.observe(wall, camera: SIMD2<Float>(-1.5, 1.5), forward: SIMD2<Float>(1, 1))
        mask.observe(wall, camera: SIMD2<Float>(1.8, 1.5), forward: SIMD2<Float>(-1, 1))
        XCTAssertTrue(mask.oneSided(in: wall).isEmpty)
    }

    func testACellBehindTheCameraOrFarAwayIsNotCounted() {
        var mask = CoverageViewMask()
        mask.observe(wall, camera: SIMD2<Float>(0.1, 0), forward: SIMD2<Float>(0, -1))
        mask.observe(wall, camera: SIMD2<Float>(0.1, -10), forward: SIMD2<Float>(0, 1))
        XCTAssertTrue(mask.masks.isEmpty)
    }

    func testResetForgetsEveryView() {
        var mask = CoverageViewMask()
        mask.observe(wall, camera: SIMD2<Float>(0.1, 0), forward: SIMD2<Float>(0, 1))
        mask.reset()
        XCTAssertTrue(mask.masks.isEmpty)
    }
}
