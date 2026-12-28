import XCTest
@testable import VuuroScan

final class MeshFloorLevelTests: XCTestCase {
    func testAThinGhostLayerUnderTheFloorDoesNotPullTheFloorDown() {
        var heights: [Float] = []
        var areas: [Float] = []
        for index in 0..<940 {
            heights.append(Float(index % 7) * 0.003 - 0.009)
            areas.append(0.01)
        }
        for index in 0..<60 {
            heights.append(-0.25 + Float(index % 5) * 0.004)
            areas.append(0.01)
        }
        let floor = MeshFloorLevel.dominant(heights: heights, areas: areas)
        XCTAssertNotNil(floor)
        XCTAssertEqual(floor ?? 99, 0, accuracy: 0.02)
    }

    func testALowerFloorWithMostOfTheAreaIsTheFloor() {
        var heights: [Float] = []
        var areas: [Float] = []
        for index in 0..<400 {
            heights.append(-0.4 + Float(index % 3) * 0.002)
            areas.append(0.02)
        }
        for index in 0..<400 {
            heights.append(0.75 + Float(index % 3) * 0.002)
            areas.append(0.01)
        }
        XCTAssertEqual(MeshFloorLevel.dominant(heights: heights, areas: areas) ?? 99, -0.398, accuracy: 0.01)
    }

    func testTooFewOrBrokenFacesGiveNoFloor() {
        XCTAssertNil(MeshFloorLevel.dominant(heights: [0, 0, 0], areas: [1, 1, 1]))
        XCTAssertNil(MeshFloorLevel.dominant(heights: [0, 1], areas: [1]))
        let many = [Float](repeating: .nan, count: 50)
        XCTAssertNil(MeshFloorLevel.dominant(heights: many, areas: [Float](repeating: 1, count: 50)))
    }
}
