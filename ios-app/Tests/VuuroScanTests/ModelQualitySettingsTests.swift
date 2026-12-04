import XCTest
@testable import VuuroScan

final class ModelQualitySettingsTests: XCTestCase {
    func testAFreshInstallBuildsTheModelOnAComputer() {
        XCTAssertEqual(ModelQualitySettings.defaultMode, .computer)
        XCTAssertEqual(ModelQualitySettings.mode(nil), .computer)
        XCTAssertEqual(ModelQualitySettings.mode("unknown"), .computer)
        XCTAssertFalse(ModelQualitySettings.buildsOnPhone(nil))
    }

    func testAChosenPhoneBuildIsKept() {
        XCTAssertEqual(ModelQualitySettings.mode("phone"), .phone)
        XCTAssertTrue(ModelQualitySettings.buildsOnPhone("phone"))
    }

    func testTheComputerTextNoLongerSaysNotRecommended() {
        let text = ModelQualitySettings.Mode.computer.detail
        XCTAssertFalse(text.localizedCaseInsensitiveContains("not recommended"))
        XCTAssertTrue(text.hasPrefix("Recommended."))
        for mode in ModelQualitySettings.Mode.allCases {
            XCTAssertFalse(mode.detail.localizedCaseInsensitiveContains("memory"))
            XCTAssertFalse(mode.detail.contains("\u{2014}"))
        }
    }

    func testAnOldPhoneSettingIsMovedOnceToFloorPlanFirst() throws {
        let name = "ModelQualitySettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("phone", forKey: ModelQualitySettings.key)
        defaults.set(false, forKey: PhotoTourSettings.afterRoomKey)
        XCTAssertTrue(ModelQualitySettings.applyFloorPlanFirst(defaults))
        XCTAssertEqual(ModelQualitySettings.mode(defaults.string(forKey: ModelQualitySettings.key)), .computer)
        XCTAssertTrue(PhotoTourSettings.afterRoom(defaults))
        defaults.set("phone", forKey: ModelQualitySettings.key)
        XCTAssertFalse(ModelQualitySettings.applyFloorPlanFirst(defaults))
        XCTAssertEqual(defaults.string(forKey: ModelQualitySettings.key), "phone")
    }
}
