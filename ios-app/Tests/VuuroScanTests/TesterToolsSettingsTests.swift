import XCTest
@testable import VuuroScan

final class TesterToolsSettingsTests: XCTestCase {
    func testTheTestRunIsNotAStoreBuild() {
        XCTAssertFalse(BuildChannel.isStore)
        XCTAssertTrue(TesterToolsSettings.isAvailable)
        XCTAssertTrue(WalkthroughSettings.isAvailable)
    }

    func testWalkthroughFollowsTheStoredSettingOutsideTheStore() {
        XCTAssertTrue(WalkthroughSettings.isOn(true))
        XCTAssertFalse(WalkthroughSettings.isOn(false))
    }
}
