import XCTest
@testable import VuuroScan

@MainActor
final class ScanCoverageFullHeightTests: XCTestCase {
    private let a = SIMD2<Float>(0, 0)
    private let b = SIMD2<Float>(3, 0)
    private let c = SIMD2<Float>(3, 2)

    func testAWallIsGreenOnlyWhenItsTopAndCeilingEdgeAreSeenToo() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.wallStrips = [ScanCoverageWallStrip(start: a, end: b, seen: true), ScanCoverageWallStrip(start: b, end: c, seen: true)]
        snapshot.wallTops = [ScanCoverageWallStrip(start: a, end: b, seen: false), ScanCoverageWallStrip(start: b, end: c, seen: true)]
        snapshot.ceilingEdges = [ScanCoverageWallStrip(start: b, end: c, seen: true)]
        XCTAssertEqual(snapshot.fullHeightStrips.map(\.seen), [false, true])
    }

    func testAnUnseenCeilingEdgeKeepsTheWallOrange() {
        let strip = ScanCoverageWallStrip(start: a, end: b, seen: true)
        XCTAssertFalse(ScanCoverageSnapshot.seenFloorToCeiling(strip, wallTops: [], ceilingEdges: [ScanCoverageWallStrip(start: a, end: b, seen: false)]))
        XCTAssertTrue(ScanCoverageSnapshot.seenFloorToCeiling(strip, wallTops: [], ceilingEdges: []))
    }

    func testAWallNotSeenAtAllStaysOrange() {
        let strip = ScanCoverageWallStrip(start: a, end: b, seen: false)
        XCTAssertFalse(ScanCoverageSnapshot.seenFloorToCeiling(strip, wallTops: [ScanCoverageWallStrip(start: a, end: b, seen: true)], ceilingEdges: []))
    }

    func testTheMapSaysHowMuchOfTheWallTopsIsMissing() {
        var snapshot = ScanCoverageSnapshot()
        XCTAssertNil(ScanCoverageMapView.wallTopText(snapshot))
        snapshot.wallTops = [ScanCoverageWallStrip(start: a, end: b, seen: false)]
        XCTAssertEqual(ScanCoverageMapView.wallTopText(snapshot), "Wall tops 3.0 m missing")
    }

    private func field(_ height: Float) -> [CoverageCell: Float] {
        var cells: [CoverageCell: Float] = [:]
        for x: Int32 in -1...9 {
            for z: Int32 in -1...0 {
                cells[CoverageCell(x: x, z: z)] = height
            }
        }
        return cells
    }

    func testAShelfUpToTheCeilingCountsAsTheTopOfTheWallBehindIt() {
        let wall = ScanCoverageWall(start: SIMD2<Float>(0, 0), end: SIMD2<Float>(2, 0), topY: 2.5)
        let wallOnly = ScanCoverageGrid.wallTops(for: [wall], wallTop: field(1.8), ceilingLow: [:], floorY: 0)
        XCTAssertEqual(wallOnly.map(\.seen), [false, false, false, false])
        let withShelf = ScanCoverageGrid.wallTops(for: [wall], wallTop: field(1.8), otherTop: field(2.45), ceilingLow: [:], floorY: 0)
        XCTAssertEqual(withShelf.map(\.seen), [true, true, true, true])
        let withLowClutter = ScanCoverageGrid.wallTops(for: [wall], wallTop: field(1.8), otherTop: field(0.5), ceilingLow: [:], floorY: 0)
        XCTAssertEqual(withLowClutter.map(\.seen), [false, false, false, false])
    }

    func testOnlyUnclassifiedSidesFromLowToTheCeilingStandInForTheWallTop() {
        let key = ScanCoverageGrid.cell(SIMD2<Float>(0.1, 0.1))
        let shelf = otherTops([side(0.3), side(0.4), side(2.4), side(2.45)])
        XCTAssertEqual(shelf[key], 2.4)
        let ceilingLight = otherTops([side(2.3), side(2.4), side(2.45)])
        XCTAssertNil(ceilingLight[key])
        let flatOnly = otherTops([flat(0.3), flat(0.4), flat(2.4), flat(2.45)])
        XCTAssertNil(flatOnly[key])
    }

    func testAWallTopIsNotSeenFromACeilingLightAlone() {
        let wall = ScanCoverageWall(start: SIMD2<Float>(0, 0), end: SIMD2<Float>(2, 0), topY: 2.5)
        let light = ScanCoverageGrid.tallOtherTops(top: field(2.45), low: field(2.3))
        let strips = ScanCoverageGrid.wallTops(for: [wall], wallTop: field(1.8), otherTop: light, ceilingLow: [:], floorY: 0)
        XCTAssertEqual(strips.map(\.seen), [false, false, false, false])
    }

    private func side(_ y: Float) -> ScanCoverageFace {
        ScanCoverageFace(center: SIMD3<Float>(0.1, y, 0.1), normalY: 0, classification: 0)
    }

    private func flat(_ y: Float) -> ScanCoverageFace {
        ScanCoverageFace(center: SIMD3<Float>(0.1, y, 0.1), normalY: 1, classification: 0)
    }

    private func otherTops(_ faces: [ScanCoverageFace]) -> [CoverageCell: Float] {
        let cells = ScanCoverageGrid.cells(from: faces)
        return ScanCoverageGrid.tallOtherTops(top: cells.otherTop.compactMapValues { $0.robust }, low: cells.otherLow.compactMapValues { $0.robust })
    }
}
