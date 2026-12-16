import XCTest
import simd
@testable import VuuroScan

final class LookUpDownCheckTests: XCTestCase {
    private func looking(pitchDegrees: Float) -> simd_float4x4 {
        let angle = pitchDegrees * .pi / 180
        let forward = SIMD3<Float>(0, sin(angle), -cos(angle))
        let back = -forward
        let up = SIMD3<Float>(0, cos(angle), sin(angle))
        let right = simd_cross(up, back)
        return simd_float4x4(columns: (
            SIMD4<Float>(right, 0),
            SIMD4<Float>(up, 0),
            SIMD4<Float>(back, 0),
            SIMD4<Float>(0, 1.4, 0, 1)
        ))
    }

    func testPitchReadsUpAndDownFromTheCameraPose() {
        XCTAssertEqual(LookUpDownCheck.pitchDegrees(looking(pitchDegrees: 60)), 60, accuracy: 0.01)
        XCTAssertEqual(LookUpDownCheck.pitchDegrees(looking(pitchDegrees: -50)), -50, accuracy: 0.01)
        XCTAssertEqual(LookUpDownCheck.pitchDegrees(looking(pitchDegrees: 0)), 0, accuracy: 0.01)
    }

    func testMacksScanNeverReachesTheCeiling() {
        var check = LookUpDownCheck()
        for _ in 0..<200 {
            check.add(pitchDegrees: 27, seconds: 0.5)
        }
        XCTAssertFalse(check.ceilingDone)
        XCTAssertEqual(check.prompt(wallsDone: true), .ceiling)
    }

    func testMacksSixteenDecemberTiltOf38DegreesCountsForTheCeiling() {
        var check = LookUpDownCheck()
        XCTAssertNil(check.add(pitchDegrees: 38, seconds: 1))
        XCTAssertEqual(check.add(pitchDegrees: 38, seconds: 0.5), .ceiling)
        XCTAssertEqual(check.prompt(wallsDone: true), .floor)
    }

    func testTheFloorStillNeedsMoreThanTheUsualDownwardTilt() {
        var check = LookUpDownCheck()
        for _ in 0..<20 {
            check.add(pitchDegrees: -38, seconds: 0.5)
        }
        XCTAssertFalse(check.floorDone)
    }

    func testHoldingUpThenDownTicksBothInOrder() {
        var check = LookUpDownCheck()
        XCTAssertNil(check.add(pitchDegrees: 60, seconds: 0.5))
        XCTAssertNil(check.add(pitchDegrees: 60, seconds: 0.5))
        XCTAssertEqual(check.add(pitchDegrees: 60, seconds: 0.5), .ceiling)
        XCTAssertNil(check.add(pitchDegrees: 60, seconds: 0.5))
        XCTAssertEqual(check.prompt(wallsDone: true), .floor)
        check.add(pitchDegrees: -50, seconds: 1)
        XCTAssertEqual(check.add(pitchDegrees: -50, seconds: 0.5), .floor)
        XCTAssertTrue(check.ceilingDone)
        XCTAssertTrue(check.floorDone)
        XCTAssertNil(check.prompt(wallsDone: true))
    }

    func testNoPromptWhileTheWallsAreStillScanning() {
        XCTAssertNil(LookUpDownCheck().prompt(wallsDone: false))
    }

    func testBadSamplesAreIgnored() {
        var check = LookUpDownCheck()
        XCTAssertNil(check.add(pitchDegrees: .nan, seconds: 5))
        XCTAssertNil(check.add(pitchDegrees: 80, seconds: 0))
        XCTAssertNil(check.add(pitchDegrees: 80, seconds: -3))
        XCTAssertEqual(check, LookUpDownCheck())
    }

    private func cells(_ xs: ClosedRange<Int32>, _ zs: ClosedRange<Int32>) -> Set<CoverageCell> {
        var result = Set<CoverageCell>()
        for x in xs {
            for z in zs {
                result.insert(CoverageCell(x: x, z: z))
            }
        }
        return result
    }

    private func looked(up: Bool, down: Bool) -> LookUpDownCheck {
        var check = LookUpDownCheck()
        if up { check.add(pitchDegrees: 60, seconds: 2) }
        if down { check.add(pitchDegrees: -60, seconds: 2) }
        return check
    }

    func testTheFinishListAsksForCeilingAndFloorWhenNeverLookedAt() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.floor = cells(0...3, 0...3)
        let report = ScanGapReport(snapshot, roomIsDark: false).adding(look: looked(up: false, down: false))
        XCTAssertEqual(report.gaps.map(\.kind), [.lookUp, .lookDown])
        XCTAssertFalse(report.hasHoles)
        let text = report.message { $0 }
        XCTAssertTrue(text.contains("Ceiling: point the phone straight up"))
        XCTAssertTrue(text.contains("Floor: point the phone straight down"))
    }

    func testTheFinishListStaysEmptyOnceBothAreLookedAt() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.floor = cells(0...3, 0...3)
        snapshot.ceilingSeen = true
        XCTAssertTrue(ScanGapReport(snapshot, roomIsDark: false).adding(look: looked(up: true, down: true)).isEmpty)
        XCTAssertEqual(ScanGapReport(snapshot, roomIsDark: false).adding(look: looked(up: true, down: false)).gaps.map(\.kind), [.lookDown])
    }

    func testFurnitureSeenFromOneSideIsNamed() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.floor = cells(0...3, 0...3)
        snapshot.ceilingSeen = true
        snapshot.wall = cells(0...19, 0...4)
        snapshot.furniture = cells(30...31, 0...1)
        snapshot.oneSided = cells(30...31, 0...1)
        let report = ScanGapReport(snapshot, roomIsDark: false)
        XCTAssertEqual(report.gaps.map(\.kind), [.furnitureOneSide])
        XCTAssertTrue(report.message { $0 }.contains("Walk around cabinets"))
        snapshot.oneSided = cells(30...30, 0...1)
        XCTAssertTrue(ScanGapReport(snapshot, roomIsDark: false).isEmpty)
    }
}
