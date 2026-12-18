import XCTest
@testable import VuuroScan

final class StartScanPrefillTests: XCTestCase {
    private func entry(_ id: String, organisation: String, at seconds: TimeInterval) -> ScanHistoryEntry {
        ScanHistoryEntry(sessionId: id, accessToken: "", propertyId: "p", unitId: "u", organisationId: organisation, purpose: .listing, createdAt: Date(timeIntervalSince1970: seconds), expiresAt: nil)
    }

    func testOrganisationPrefillTakesTheNewestScanInEitherOrder() {
        let old = entry("a", organisation: "Old org", at: 1_000)
        let new = entry("b", organisation: "New org", at: 2_000)
        let blank = entry("c", organisation: " ", at: 3_000)
        XCTAssertEqual(StartScanSheet.lastUsed(\.organisationId, in: [blank, new, old]), "New org")
        XCTAssertEqual(StartScanSheet.lastUsed(\.organisationId, in: [old, new, blank]), "New org")
        XCTAssertNil(StartScanSheet.lastUsed(\.organisationId, in: [blank]))
    }

    func testPlaceNameLeavesOutAnEmptyUnit() {
        XCTAssertEqual(ScanIdentity.placeName(property: "Keizersgracht 12", unit: "3B"), "Keizersgracht 12 · 3B")
        XCTAssertEqual(ScanIdentity.placeName(property: "Keizersgracht 12", unit: ""), "Keizersgracht 12")
        XCTAssertEqual(ScanIdentity.placeName(property: "Keizersgracht 12", unit: "  "), "Keizersgracht 12")
    }
}
