import XCTest
@testable import VuuroScan

final class EnglishOnlyTests: XCTestCase {
    func testDutchIsOffInThisBuild() {
        XCTAssertFalse(AppLanguageSettings.dutchEnabled)
    }

    func testEveryStoredChoiceGivesEnglish() {
        for raw in [nil, "", "system", "en", "nl", "de"] {
            XCTAssertEqual(AppLanguageSettings.language(for: raw), .english)
            XCTAssertEqual(AppLanguageSettings.locale(for: raw).identifier, "en")
        }
    }

    func testTheStoredChoiceIsKeptForWhenDutchIsSwitchedOn() {
        XCTAssertEqual(AppLanguageSettings.language(for: "nl", dutchEnabled: true), .dutch)
        XCTAssertEqual(AppLanguageSettings.language(for: nil, dutchEnabled: true), .system)
    }

    func testExportsAndTheWebTourAskForEnglish() {
        XCTAssertEqual(AppLanguageSettings.exportLanguageCode, "en")
    }

    func testTheAppHasNoDutchStrings() {
        XCTAssertFalse(Bundle.main.localizations.contains("nl"))
        XCTAssertNil(Bundle.main.path(forResource: "nl", ofType: "lproj"))
        XCTAssertEqual(vuuroLocalized("Floor not set"), "Floor not set")
        XCTAssertEqual(vuuroLocalized("Moment not saved. Try again."), "Moment not saved. Try again.")
    }

    func testDatesAreEnglish() throws {
        let date = Date(timeIntervalSince1970: 1_796_342_400)
        let text = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguageSettings.effectiveLocale, timeZone: try XCTUnwrap(TimeZone(identifier: "UTC"))))
        XCTAssertTrue(text.contains("Dec"), text)
    }
}
