import XCTest
import simd
@testable import VuuroScan

final class ScanGapReportTests: XCTestCase {
    private func cells(_ xs: ClosedRange<Int32>, _ zs: ClosedRange<Int32>) -> Set<CoverageCell> {
        var result = Set<CoverageCell>()
        for x in xs {
            for z in zs {
                result.insert(CoverageCell(x: x, z: z))
            }
        }
        return result
    }

    private let walls = [ScanCoverageWall(start: SIMD2<Float>(0, 0), end: SIMD2<Float>(4, 0))]

    func testCeilingAlongTheWholeWallMarksEveryStripSeen() {
        let edges = ScanCoverageGrid.ceilingEdges(for: walls, ceiling: cells(-2...18, -2...4))
        XCTAssertEqual(edges.count, 8)
        XCTAssertTrue(edges.allSatisfy(\.seen))
    }

    func testCeilingOnlyOverHalfTheWallLeavesTheRestUnseen() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.ceilingEdges = ScanCoverageGrid.ceilingEdges(for: walls, ceiling: cells(-2...8, -2...4))
        XCTAssertEqual(snapshot.ceilingEdges.filter(\.seen).count, 5)
        XCTAssertEqual(snapshot.ceilingEdgePercent, 62.5)
    }

    func testNoCeilingGivesNoVerdict() {
        XCTAssertTrue(ScanCoverageGrid.ceilingEdges(for: walls, ceiling: []).isEmpty)
    }

    func testAHintPointsAtTheNearestUnseenCeilingEdge() {
        let edges = ScanCoverageGrid.ceilingEdges(for: walls, ceiling: cells(-2...8, -2...4))
        let hint = ScanCoverageGrid.wallHint(edges, camera: SIMD2<Float>(0, 3), forward: SIMD2<Float>(1, 0), target: .ceilingEdge)
        XCTAssertEqual(hint?.target, .ceilingEdge)
    }

    func testACompleteScanHasNoGaps() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.floor = cells(0...3, 0...3)
        snapshot.ceilingSeen = true
        snapshot.ceilingEdges = ScanCoverageGrid.ceilingEdges(for: walls, ceiling: cells(-2...18, -2...4))
        snapshot.wallStrips = [ScanCoverageWallStrip(start: SIMD2<Float>(0, 0), end: SIMD2<Float>(2, 0), seen: true)]
        XCTAssertTrue(ScanGapReport(snapshot, roomIsDark: false).isEmpty)
    }

    func testEveryKindOfGapIsListedInOrder() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.floor = cells(0...3, 0...3)
        snapshot.missing = cells(10...13, 0...1)
        snapshot.wallStrips = [ScanCoverageWallStrip(start: SIMD2<Float>(0, 0), end: SIMD2<Float>(2, 0), seen: false)]
        snapshot.corners = [ScanCoverageCorner(point: SIMD2<Float>(4, 0), seen: false)]
        snapshot.oneSided = cells(0...2, 0...3)
        let report = ScanGapReport(snapshot, roomIsDark: true)
        XCTAssertEqual(report.gaps.map(\.kind), [.dark, .floor, .wall, .corner, .ceiling, .oneAngle])
        let text = report.message { $0 }
        XCTAssertTrue(text.contains("Floor: 0.5 m"))
        XCTAssertTrue(text.contains("Walls: 2.0 m not seen"))
    }

    func testSmallGapsAreNotReported() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.floor = cells(0...3, 0...3)
        snapshot.ceilingSeen = true
        snapshot.missing = cells(0...0, 0...1)
        snapshot.oneSided = cells(0...2, 0...1)
        XCTAssertTrue(ScanGapReport(snapshot, roomIsDark: false).isEmpty)
    }

    private func room(wallTopY: Float, ceilingY: Float = 2.5) -> ScanCoverageSnapshot {
        var faces: [ScanCoverageFace] = []
        var x: Float = -1
        while x <= 5 {
            var z: Float = -1
            while z <= 2 {
                faces.append(ScanCoverageFace(center: SIMD3<Float>(x, ceilingY, z), normalY: -1, classification: ScanCoverageGrid.ceilingClass))
                z += 0.2
            }
            x += 0.2
        }
        x = 0
        while x <= 4 {
            var y: Float = 0.1
            while y <= wallTopY {
                for _ in 0..<2 {
                    faces.append(ScanCoverageFace(center: SIMD3<Float>(x, y, 0.1), normalY: 0, classification: ScanCoverageGrid.wallClass))
                }
                y += 0.2
            }
            x += 0.1
        }
        var grid = ScanCoverageGrid()
        grid.set(UUID(), cells: ScanCoverageGrid.cells(from: faces))
        return grid.snapshot(cameraTransform: nil, path: [], walls: walls)
    }

    func testAWallThatReachesTheCeilingHasNoTopGap() {
        let snapshot = room(wallTopY: 2.45)
        XCTAssertEqual(snapshot.wallTops.count, 8)
        XCTAssertTrue(snapshot.wallTops.allSatisfy(\.seen))
        XCTAssertEqual(snapshot.wallTopMissingM, 0)
    }

    func testAWallScannedOnlyToThe1_5MetreMarkIsFlaggedAndReported() {
        let snapshot = room(wallTopY: 1.5)
        XCTAssertTrue(snapshot.wallTops.allSatisfy { !$0.seen })
        XCTAssertEqual(snapshot.wallTopMissingM, 4, accuracy: 0.01)
        let report = ScanGapReport(snapshot, roomIsDark: false)
        XCTAssertTrue(report.gaps.contains { $0.kind == .wallTop })
        XCTAssertTrue(report.message { $0 }.contains("Tops of walls: 4.0 m do not reach the ceiling"))
    }

    func testAWallJustUnderTheCeilingIsTolerated() {
        XCTAssertTrue(room(wallTopY: 2.35).wallTops.allSatisfy(\.seen))
    }

    func testAnOpenDoorwayWithNoWallFacesIsNotCalledAMissingWallTop() {
        var faces: [ScanCoverageFace] = []
        var x: Float = -1
        while x <= 5 {
            var z: Float = -1
            while z <= 2 {
                faces.append(ScanCoverageFace(center: SIMD3<Float>(x, 2.5, z), normalY: -1, classification: ScanCoverageGrid.ceilingClass))
                z += 0.2
            }
            x += 0.2
        }
        x = 0
        while x <= 1.5 {
            var y: Float = 0.1
            while y <= 2.45 {
                for _ in 0..<2 {
                    faces.append(ScanCoverageFace(center: SIMD3<Float>(x, y, 0.1), normalY: 0, classification: ScanCoverageGrid.wallClass))
                }
                y += 0.2
            }
            x += 0.1
        }
        var grid = ScanCoverageGrid()
        grid.set(UUID(), cells: ScanCoverageGrid.cells(from: faces))
        let snapshot = grid.snapshot(cameraTransform: nil, path: [], walls: walls)
        XCTAssertEqual(snapshot.wallTopMissingM, 0)
    }

    func testASlopedCeilingIsComparedPointByPoint() {
        func ceilingAt(_ x: Float) -> Float { 2.0 + max(0, min(x, 4)) * 0.25 }
        func build(followCeiling: Bool) -> ScanCoverageSnapshot {
            var faces: [ScanCoverageFace] = []
            var x: Float = -1
            while x <= 5 {
                var z: Float = -1
                while z <= 2 {
                    faces.append(ScanCoverageFace(center: SIMD3<Float>(x, ceilingAt(x), z), normalY: -1, classification: ScanCoverageGrid.ceilingClass))
                    z += 0.2
                }
                x += 0.2
            }
            x = 0
            while x <= 4 {
                let top = (followCeiling ? ceilingAt(x) : 2.0) - 0.05
                var y: Float = 0.1
                while y <= top {
                    for _ in 0..<2 {
                        faces.append(ScanCoverageFace(center: SIMD3<Float>(x, y, 0.1), normalY: 0, classification: ScanCoverageGrid.wallClass))
                    }
                    y += 0.2
                }
                x += 0.1
            }
            var grid = ScanCoverageGrid()
            grid.set(UUID(), cells: ScanCoverageGrid.cells(from: faces))
            return grid.snapshot(cameraTransform: nil, path: [], walls: walls)
        }
        XCTAssertTrue(build(followCeiling: true).wallTops.allSatisfy(\.seen))
        let flat = build(followCeiling: false).wallTops.map(\.seen)
        XCTAssertEqual(flat.first, true)
        XCTAssertEqual(flat.last, false)
    }

    func testOneAngleOnlyIsIgnoredWhenItIsASmallShareOfTheSurfaces() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.floor = cells(0...3, 0...3)
        snapshot.ceilingSeen = true
        snapshot.wall = cells(0...19, 0...4)
        snapshot.oneSided = cells(0...2, 0...3)
        XCTAssertTrue(ScanGapReport(snapshot, roomIsDark: false).isEmpty)
        snapshot.oneSided = cells(0...9, 0...4)
        XCTAssertEqual(ScanGapReport(snapshot, roomIsDark: false).gaps.map(\.kind), [.oneAngle])
    }

    func testTheHintPointsAtAWallTopThatIsNotScanned() {
        let snapshot = room(wallTopY: 1.5)
        var probe = ScanCoverageSnapshot()
        probe.wallTops = snapshot.wallTops
        probe.camera = SIMD2<Float>(2, 3)
        probe.cameraForward = SIMD2<Float>(0, -1)
        XCTAssertEqual(ScanCoverageGrid.bestHint(probe, skipFloorNear: [])?.target, .wallTop)
    }

    func testTheTwoHighestAndLowestValuesIgnoreOneStrayFace() {
        var high = CoverageExtreme(1, higher: true)
        high.add(3)
        high.add(2)
        XCTAssertEqual(high.first, 3)
        XCTAssertEqual(high.robust, 2)
        var low = CoverageExtreme(5, higher: false)
        low.add(1)
        low.add(4)
        XCTAssertEqual(low.robust, 4)
    }

    private func tallRoom(meshTop: Float, planTop: Float = 5.0) -> ScanCoverageSnapshot {
        var faces: [ScanCoverageFace] = []
        var x: Float = -1
        while x <= 5 {
            var z: Float = -1
            while z <= 2 {
                faces.append(ScanCoverageFace(center: SIMD3<Float>(x, 0, z), normalY: 1, classification: ScanCoverageGrid.floorClass))
                z += 0.2
            }
            x += 0.2
        }
        x = 0
        while x <= 4 {
            var y: Float = 0.1
            while y <= meshTop {
                for _ in 0..<2 {
                    faces.append(ScanCoverageFace(center: SIMD3<Float>(x, y, 0.1), normalY: 0, classification: ScanCoverageGrid.wallClass))
                }
                y += 0.1
            }
            x += 0.1
        }
        var grid = ScanCoverageGrid()
        grid.set(UUID(), cells: ScanCoverageGrid.cells(from: faces))
        return grid.snapshot(cameraTransform: nil, path: [], walls: [ScanCoverageWall(start: SIMD2<Float>(0, 0), end: SIMD2<Float>(4, 0), topY: planTop)])
    }

    func testATallRoomUsesTheRoomPlanWallHeightWhenTheCeilingIsOutOfRange() {
        let cut = tallRoom(meshTop: 3.0)
        XCTAssertTrue(cut.tallWalls)
        XCTAssertTrue(cut.wallTops.allSatisfy { !$0.seen })
        XCTAssertTrue(tallRoom(meshTop: 4.9).wallTops.allSatisfy(\.seen))
    }

    func testTheToleranceGrowsWithHeightButStaysSmallEnoughToCatchRealGaps() {
        XCTAssertTrue(tallRoom(meshTop: 4.85).wallTops.allSatisfy(\.seen))
        XCTAssertFalse(tallRoom(meshTop: 4.55).wallTops.allSatisfy(\.seen))
    }

    func testATallRoomNeverAsksForACeilingThatIsOutOfRangeAndAdvisesStandingCloser() {
        let report = ScanGapReport(tallRoom(meshTop: 3.0), roomIsDark: false)
        XCTAssertFalse(report.gaps.contains { $0.kind == .ceiling })
        XCTAssertTrue(report.message { $0 }.contains("The room is tall: stand 1 to 2 m"))
    }

    func testTheWallTopComesFromTheRoomPlanCentreAndHalfHeight() {
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(2, 2.5, 0, 1)
        XCTAssertEqual(ScanCoverageWall(transform: transform, widthM: 4, heightM: 5)?.topY, 5.0)
        XCTAssertNil(ScanCoverageWall(transform: transform, widthM: 4)?.topY)
    }
}
