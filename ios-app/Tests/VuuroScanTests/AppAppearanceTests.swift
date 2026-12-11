import UIKit
import XCTest
@testable import VuuroScan

@MainActor
final class AppAppearanceTests: XCTestCase {
    func testTheSwitchMapsToTheWindowStyle() {
        XCTAssertEqual(AppAppearance.style(dark: true), .dark)
        XCTAssertEqual(AppAppearance.style(dark: false), .light)
    }
}
