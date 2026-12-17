import XCTest
@testable import VuuroScan

final class FloorChangeCheckTests: XCTestCase {
    private func run(_ check: inout FloorChangeCheck, cameraY: Float, floorLevel: Float?, seconds: Double) -> FloorChangeCheck.Direction? {
        var found: FloorChangeCheck.Direction?
        var elapsed = 0.0
        while elapsed < seconds {
            if let change = check.add(cameraY: cameraY, floorLevel: floorLevel, seconds: 0.5) {
                found = change
            }
            elapsed += 0.5
        }
        return found
    }

    func testWalkingUpOneStoreyAsksOnceAfterThreeSeconds() {
        var check = FloorChangeCheck()
        XCTAssertNil(run(&check, cameraY: 2.8, floorLevel: -1.4, seconds: 2.5))
        XCTAssertEqual(check.add(cameraY: 2.8, floorLevel: -1.4, seconds: 0.5), .up)
        XCTAssertNil(run(&check, cameraY: 2.8, floorLevel: -1.4, seconds: 10))
    }

    func testWalkingDownOneStoreyAsks() {
        var check = FloorChangeCheck()
        XCTAssertEqual(run(&check, cameraY: -3.0, floorLevel: -1.4, seconds: 3), .down)
    }

    func testRaisingThePhoneToTheCeilingOrDownToTheFloorDoesNotAsk() {
        var check = FloorChangeCheck()
        XCTAssertNil(run(&check, cameraY: 0.9, floorLevel: -1.4, seconds: 20))
        XCTAssertNil(run(&check, cameraY: -1.2, floorLevel: -1.4, seconds: 20))
    }

    func testAFewStepsUpToASplitLevelDoesNotAsk() {
        var check = FloorChangeCheck()
        XCTAssertNil(run(&check, cameraY: 0.8, floorLevel: -1.4, seconds: 20))
    }

    func testHalfwayUpTheStairsThenBackDownStartsTheHoldAgain() {
        var check = FloorChangeCheck()
        XCTAssertNil(run(&check, cameraY: 2.8, floorLevel: -1.4, seconds: 2))
        XCTAssertNil(run(&check, cameraY: 0, floorLevel: -1.4, seconds: 1))
        XCTAssertNil(run(&check, cameraY: 2.8, floorLevel: -1.4, seconds: 2.5))
        XCTAssertEqual(check.add(cameraY: 2.8, floorLevel: -1.4, seconds: 0.5), .up)
    }

    func testNoRoomOnTheCurrentFloorYetNeverAsks() {
        var check = FloorChangeCheck()
        XCTAssertNil(run(&check, cameraY: 2.8, floorLevel: nil, seconds: 20))
    }

    func testFloorLevelIsTheMiddleCornerHeight() {
        XCTAssertEqual(FloorChangeCheck.floorLevel(cornerHeights: [-1.41, -1.40, -1.39, .nan]), -1.40)
        XCTAssertNil(FloorChangeCheck.floorLevel(cornerHeights: []))
    }
}
