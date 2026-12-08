import XCTest
@testable import VuuroScan

final class WebTourPreviewTests: XCTestCase {
    private let tour = URL(string: "https://scan.example.com/tour/abc?token=view-1&lang=en")!

    func testThePreviewStaysOnTheTourServer() {
        XCTAssertTrue(WebTourPreview.allowsInApp(URL(string: "https://scan.example.com/tour/tour-model.js?v=1")!, tour: tour))
        XCTAssertTrue(WebTourPreview.allowsInApp(URL(string: "https://SCAN.example.com/scan-sessions/abc/tour.json")!, tour: tour))
        XCTAssertTrue(WebTourPreview.allowsInApp(URL(string: "about:blank")!, tour: tour))
        XCTAssertTrue(WebTourPreview.allowsInApp(URL(string: "blob:https://scan.example.com/1234")!, tour: tour))
    }

    func testLinksToOtherSitesAndOtherSchemesLeaveThePreview() {
        XCTAssertFalse(WebTourPreview.allowsInApp(URL(string: "https://other.example.org/page")!, tour: tour))
        XCTAssertFalse(WebTourPreview.allowsInApp(URL(string: "https://scan.example.com:8443/tour/abc")!, tour: tour))
        XCTAssertFalse(WebTourPreview.allowsInApp(URL(string: "mailto:someone@example.com")!, tour: tour))
        XCTAssertFalse(WebTourPreview.allowsInApp(URL(string: "tel:123")!, tour: tour))
    }
}

extension WebTourPreviewTests {
    func testTheHintShowsOnlyTheFirstFewTimes() {
        XCTAssertTrue(WebTourPreview.shouldShowHint(seenCount: 0))
        XCTAssertTrue(WebTourPreview.shouldShowHint(seenCount: WebTourPreview.hintShowCount - 1))
        XCTAssertFalse(WebTourPreview.shouldShowHint(seenCount: WebTourPreview.hintShowCount))
    }

    func testThePageRequestHasATimeout() {
        let request = WebTourPreview.request(for: URL(string: "https://scan.example.com/tour/abc")!)
        XCTAssertEqual(request.timeoutInterval, WebTourPreview.requestTimeout)
    }
}

final class ScanSafetyReminderTests: XCTestCase {
    func testTheReminderShowsOnlyTheFirstFewScans() {
        XCTAssertTrue(ScanSafetyReminder.shouldShow(shown: 0))
        XCTAssertTrue(ScanSafetyReminder.shouldShow(shown: ScanSafetyReminder.showCount - 1))
        XCTAssertFalse(ScanSafetyReminder.shouldShow(shown: ScanSafetyReminder.showCount))
    }
}
