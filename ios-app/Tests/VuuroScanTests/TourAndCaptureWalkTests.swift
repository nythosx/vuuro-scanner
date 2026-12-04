import XCTest
@testable import VuuroScan

final class TourAndCaptureWalkTests: XCTestCase {
    private func photo(_ id: String) -> FloorPlan.Photo360 {
        FloorPlan.Photo360(photoId: id, roomId: "r1", url: "/p/\(id).jpg", positionM: [0, 0, 0], headingDeg: 0, capturedAt: "2026-12-04T12:00:00Z")
    }

    func testTargetKeepsTheTappedPhotoInTheList() {
        let all = ["a", "b", "c"].map(photo)
        let target = HotspotPhotoTarget(photo: all[1], photos: all)
        XCTAssertEqual(target.photos.count, 3)
        XCTAssertEqual(HotspotPhotoPaging.startIndex(for: target.photo, in: target.photos), 1)
    }

    func testTargetFallsBackToTheSinglePhotoWhenTheListMissesIt() {
        let target = HotspotPhotoTarget(photo: photo("x"), photos: ["a", "b"].map(photo))
        XCTAssertEqual(target.photos.map(\.photoId), ["x"])
    }

    func testCounterReadsThreeOfSeventeen() {
        XCTAssertEqual(HotspotPhotoPaging.counter(index: 2, count: 17), "3 of 17")
    }

    func testSharpFramesAreAllKept() {
        let blur: [Float?] = Array(repeating: 1, count: 20)
        XCTAssertEqual(CaptureWalkFrames.indices(blurPx: blur), Array(0..<20))
    }

    func testBlurryFramesAreSkippedWhenEnoughSharpOnesRemain() {
        var blur: [Float?] = Array(repeating: 1, count: 15)
        blur[3] = 20
        blur[9] = 14
        let order = CaptureWalkFrames.indices(blurPx: blur)
        XCTAssertFalse(order.contains(3))
        XCTAssertFalse(order.contains(9))
        XCTAssertEqual(order.count, 13)
    }

    func testUnknownBlurCountsAsSharp() {
        let blur: [Float?] = Array(repeating: nil, count: 14)
        XCTAssertEqual(CaptureWalkFrames.indices(blurPx: blur).count, 14)
    }

    func testMostlyBlurryCaptureKeepsTheSharpestFramesInOrder() {
        var blur: [Float?] = Array(repeating: 13, count: 174)
        blur[10] = 2
        blur[50] = 4
        blur[120] = 5
        let order = CaptureWalkFrames.indices(blurPx: blur)
        XCTAssertEqual(order.count, 43)
        XCTAssertEqual(order, order.sorted())
        XCTAssertTrue(order.contains(10))
        XCTAssertTrue(order.contains(50))
        XCTAssertTrue(order.contains(120))
    }

    func testTinyCaptureIsNeverEmptied() {
        let blur: [Float?] = [30, 40, 50]
        XCTAssertEqual(CaptureWalkFrames.indices(blurPx: blur), [0, 1, 2])
        XCTAssertTrue(CaptureWalkFrames.indices(blurPx: []).isEmpty)
    }

    func testPositionFallsBackToTheStart() {
        XCTAssertEqual(CaptureWalkFrames.position(of: 9, in: [2, 9, 14]), 1)
        XCTAssertEqual(CaptureWalkFrames.position(of: 5, in: [2, 9, 14]), 0)
    }
}
