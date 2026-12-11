import XCTest
@testable import VuuroScan

final class OfflineReplaceTests: XCTestCase {
    func testTheSavedRoomsBecomeOneReplaceBody() throws {
        let bodies = [Data(#"{"floor":"Ground","raw_capture":{"a":1}}"#.utf8), Data(#"{"floor":"","raw_capture":{"a":2}}"#.utf8)]
        let data = ScanServiceClient.replaceRoomsBody(bodies)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let captures = try XCTUnwrap(object["captures"] as? [[String: Any]])
        XCTAssertEqual(captures.count, 2)
        XCTAssertEqual(captures.first?["floor"] as? String, "Ground")
    }

    func testAnOlderPendingFileWithoutTheReplaceFlagStillLoads() throws {
        let identity = ScanIdentity(propertyId: "p", unitId: "u", organisationId: "o", purpose: .listing, occupied: false, consentObtained: true, floor: "")
        let state = PendingUploadState(session: nil, identity: identity, captures: [])
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        json.removeValue(forKey: "replacesAllRooms")
        let decoded = try JSONDecoder().decode(PendingUploadState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.replacesAllRooms)
    }
}
