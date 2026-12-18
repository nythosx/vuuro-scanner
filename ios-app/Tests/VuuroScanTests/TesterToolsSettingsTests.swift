import XCTest
@testable import VuuroScan

final class TesterToolsSettingsTests: XCTestCase {
    func testTesterToolsShowOnlyInTestFlightAndDebugBuilds() {
        XCTAssertFalse(BuildChannel.isStore(debug: true, receiptName: "receipt"))
        XCTAssertFalse(BuildChannel.isStore(debug: false, receiptName: "sandboxReceipt"))
        XCTAssertTrue(BuildChannel.isStore(debug: false, receiptName: "receipt"))
        XCTAssertTrue(BuildChannel.isStore(debug: false, receiptName: nil))
    }

    func testTheTestRunIsNotAStoreBuild() {
        XCTAssertFalse(BuildChannel.isStore)
        XCTAssertTrue(TesterToolsSettings.isAvailable)
    }
}
