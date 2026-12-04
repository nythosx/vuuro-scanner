import XCTest
@testable import VuuroScan

final class FloorTotalsTests: XCTestCase {
    private struct Room: RoomSummarySource {
        let label: String
        let floor: String?
        let floorAreaM2: Double
        var roomType: FloorPlan.RoomType? { nil }
    }

    private let home = [
        Room(label: "Kitchen", floor: "Ground floor", floorAreaM2: 12.5),
        Room(label: "Living room", floor: "Ground floor", floorAreaM2: 20.0),
        Room(label: "Hall", floor: " ground floor ", floorAreaM2: 4.5),
        Room(label: "Bedroom", floor: "1st floor", floorAreaM2: 15.25),
        Room(label: "Bathroom", floor: "1st floor", floorAreaM2: 10.75),
        Room(label: "Store", floor: nil, floorAreaM2: 3.0),
    ]

    func testEveryFloorGetsItsTotalHighestFirstAndUnsetLast() {
        let totals = FloorTotals.totals(for: home)
        XCTAssertEqual(totals.map(\.label), ["1st floor", "Ground floor", "Floor not set"])
        XCTAssertEqual(totals.map(\.rooms), [2, 3, 1])
        XCTAssertEqual(totals[0].areaM2, 26.0, accuracy: 0.0001)
        XCTAssertEqual(totals[1].areaM2, 37.0, accuracy: 0.0001)
        XCTAssertNil(totals[2].floor)
    }

    func testTheFloorTotalsAddUpToTheProperty() {
        let totals = FloorTotals.totals(for: home)
        XCTAssertEqual(totals.reduce(0.0) { $0 + $1.areaM2 }, home.reduce(0.0) { $0 + $1.floorAreaM2 }, accuracy: 0.0001)
        XCTAssertEqual(FloorTotals.propertyLine(totals), "Property \u{00B7} 66.0 m\u{00B2}")
    }

    func testTheLineNamesTheFloorRoomsAndArea() {
        XCTAssertEqual(FloorTotals.line(FloorTotal(floor: "1st floor", label: "1st floor", rooms: 2, areaM2: 26)), "1st floor \u{00B7} 2 rooms \u{00B7} 26.0 m\u{00B2}")
        XCTAssertEqual(FloorTotals.line(FloorTotal(floor: "Attic", label: "Attic", rooms: 1, areaM2: 13.04)), "Attic \u{00B7} 1 room \u{00B7} 13.0 m\u{00B2}")
    }

    func testNoRoomsNoTotals() {
        XCTAssertTrue(FloorTotals.totals(for: [Room]()).isEmpty)
    }
}
