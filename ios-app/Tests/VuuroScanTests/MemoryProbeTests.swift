import XCTest
@testable import VuuroScan

final class MemoryProbeTests: XCTestCase {
    func testTheReadingNamesAppFreeAndLimit() {
        let reading = MemoryReading(appMB: 1450, freeMB: 84)
        XCTAssertEqual(reading.limitMB, 1534)
        XCTAssertEqual(reading.text, "app uses 1450 MB, free 84 MB, limit about 1534 MB")
        XCTAssertEqual(MemoryReading(appMB: nil, freeMB: 84).text, "app uses not known, free 84 MB, limit about not known")
    }

    func testTheMemoryTrailLogsBigChangesAndEverySmallDropWhenLow() {
        XCTAssertTrue(MemoryProbe.shouldLogTrail(lastLoggedFreeMB: nil, freeMB: 900))
        XCTAssertFalse(MemoryProbe.shouldLogTrail(lastLoggedFreeMB: nil, freeMB: nil))
        XCTAssertFalse(MemoryProbe.shouldLogTrail(lastLoggedFreeMB: 900, freeMB: 800))
        XCTAssertTrue(MemoryProbe.shouldLogTrail(lastLoggedFreeMB: 900, freeMB: 740))
        XCTAssertTrue(MemoryProbe.shouldLogTrail(lastLoggedFreeMB: 300, freeMB: 270))
        XCTAssertFalse(MemoryProbe.shouldLogTrail(lastLoggedFreeMB: 280, freeMB: 270))
        XCTAssertTrue(MemoryProbe.shouldLogTrail(lastLoggedFreeMB: 110, freeMB: 84))
    }

    func testHeatNames() {
        XCTAssertEqual(MemoryProbe.thermalName(.nominal), "normal")
        XCTAssertEqual(MemoryProbe.thermalName(.serious), "hot")
        XCTAssertEqual(MemoryProbe.thermalName(.critical), "critical")
    }

    func testTheProbeReadsTheAppMemory() {
        XCTAssertNotNil(MemoryProbe.appMB())
        XCTAssertGreaterThan(MemoryProbe.deviceMB, 0)
    }

    func testAMarkerFromTheLastBuildStillLoads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("marker-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"appVersion":"1.0.0 (2)","commit":"d6fa5a0","freeMemoryMB":84,"inBackground":false,"lowestFreeMemoryMB":67,"screen":"3D mesh, photo","startedAt":"2026-12-03T19:51:00Z","step":"Photo model","updatedAt":"2026-12-03T19:52:00Z"}"#
        try Data(old.utf8).write(to: url)
        let marker = try XCTUnwrap(SessionMarkerStore(url: url).load())
        XCTAssertNil(marker.appMemoryMB)
        XCTAssertNil(marker.memoryWarnings)
        let text = SessionEnd.report(marker)
        XCTAssertTrue(text.contains("step Photo model"))
        XCTAssertTrue(text.contains("memory warnings 0"))
        XCTAssertTrue(text.contains("heat not known"))
    }

    func testTheReportCarriesAppMemoryWarningsAndHeat() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let marker = SessionMarker(startedAt: now, updatedAt: now, appVersion: "1.0", commit: "abc", screen: "3D mesh, photo", step: "Photo model", sessionId: nil, freeMemoryMB: 84, lowestFreeMemoryMB: 60, inBackground: false, appMemoryMB: 1450, highestAppMemoryMB: 1600, memoryWarnings: 2, thermal: "warm")
        let text = SessionEnd.report(marker)
        XCTAssertTrue(text.contains("app memory 1450 MB, highest app memory 1600 MB, memory warnings 2, heat warm"))
    }

    func testTheSettingsLineNamesTheChoices() throws {
        let name = "MemoryProbeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(CrashWatch.settingsText(defaults), "3D model computer, tour photos on, 12 MP photos off, Dutch off, room type guess on")
        defaults.set("phone", forKey: ModelQualitySettings.key)
        defaults.set(false, forKey: PhotoTourSettings.afterRoomKey)
        defaults.set(true, forKey: HighResPhotoSettings.key)
        defaults.set(false, forKey: RoomTypeGuessSettings.key)
        XCTAssertEqual(CrashWatch.settingsText(defaults), "3D model phone, tour photos off, 12 MP photos on, Dutch off, room type guess off")
    }
}
