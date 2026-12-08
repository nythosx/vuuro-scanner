import XCTest
@testable import VuuroScan

final class ExportStyleSettingsTests: XCTestCase {
    private func settings(
        planType: ExportPlanType = .fullReport,
        showFurniture: Bool = true,
        categories: Set<String> = Set(ExportStyleSettings.allFurnitureCategories)
    ) -> ExportStyleSettings {
        ExportStyleSettings(
            planType: planType,
            showWalkPath: true,
            showFurniture: showFurniture,
            furnitureCategories: categories,
            orientation: "as_captured",
            roomFill: "default"
        )
    }

    private func query(_ style: ExportStyleSettings) -> [String: String] {
        Dictionary(uniqueKeysWithValues: style.queryItems.map { ($0.name, $0.value ?? "") })
    }

    func testListingPlanOnlySendsTheFundaStyle() {
        XCTAssertEqual(query(settings(planType: .listingPlan)), ["style": "funda"])
    }

    func testFullReportNeverSendsTheFundaStyle() {
        let items = query(settings())
        XCTAssertNil(items["style"])
        XCTAssertEqual(items["walk_path"], "1")
        XCTAssertEqual(items["orientation"], "as_captured")
        XCTAssertEqual(items["room_fill"], "default")
    }

    func testFurnitureQueryValue() {
        XCTAssertEqual(settings().furnitureQueryValue, "all")
        XCTAssertEqual(settings(showFurniture: false).furnitureQueryValue, "none")
        XCTAssertEqual(settings(categories: []).furnitureQueryValue, "none")
        XCTAssertEqual(settings(categories: ["sofa", "bed"]).furnitureQueryValue, "bed,sofa")
    }

    func testSaveIfChangedOnlyWritesARealChange() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let before = settings()
        before.save()
        XCTAssertFalse(before.saveIfChanged(from: before))
        var after = before
        after.orientation = "longest_horizontal"
        XCTAssertTrue(after.saveIfChanged(from: before))
        XCTAssertEqual(ExportStyleSettings.load().orientation, "longest_horizontal")
    }

    func testSettingsRoundTripThroughUserDefaults() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        var changed = settings(planType: .listingPlan, categories: ["sink"])
        changed.roomFill = "white"
        changed.save()
        XCTAssertEqual(ExportStyleSettings.load(), changed)
    }

    func testListingPlanIsTheDefaultOnceAfterUpgrade() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let defaults = UserDefaults.standard
        defaults.set(ExportPlanType.fullReport.rawValue, forKey: "exportStyle.planType")
        defaults.removeObject(forKey: "exportStyle.defaultsVersion")
        XCTAssertEqual(ExportStyleSettings.load().planType, .automatic)
        var chosen = ExportStyleSettings.load()
        chosen.planType = .fullReport
        chosen.save()
        XCTAssertEqual(ExportStyleSettings.load().planType, .fullReport)
    }

    func testWalkPathIsOffOnceAfterUpgradeButKeepsTheChosenPlan() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let defaults = UserDefaults.standard
        defaults.set(ExportPlanType.fullReport.rawValue, forKey: "exportStyle.planType")
        defaults.set(true, forKey: "exportStyle.showWalkPath")
        defaults.set(2, forKey: "exportStyle.defaultsVersion")
        let upgraded = ExportStyleSettings.load()
        XCTAssertFalse(upgraded.showWalkPath)
        XCTAssertEqual(upgraded.planType, .fullReport)
        var chosen = upgraded
        chosen.showWalkPath = true
        chosen.save()
        XCTAssertTrue(ExportStyleSettings.load().showWalkPath)
    }

    func testWalkPathIsOffWhenNeverSet() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        UserDefaults.standard.removeObject(forKey: "exportStyle.showWalkPath")
        XCTAssertFalse(ExportStyleSettings.load().showWalkPath)
    }

    func testAChosenListingPlanIsOnlyMovedOnceAndTheUserIsTold() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "exportStyle.planMovedNotice")
        defaults.set(ExportPlanType.listingPlan.rawValue, forKey: "exportStyle.planType")
        defaults.set(4, forKey: "exportStyle.defaultsVersion")
        XCTAssertEqual(ExportStyleSettings.load().planType, .listingPlan)
        XCTAssertFalse(ExportStyleSettings.takePlanMovedNotice())
        defaults.set(3, forKey: "exportStyle.defaultsVersion")
        XCTAssertEqual(ExportStyleSettings.load().planType, .automatic)
        XCTAssertTrue(ExportStyleSettings.takePlanMovedNotice())
        XCTAssertFalse(ExportStyleSettings.takePlanMovedNotice())
        defaults.set(ExportPlanType.listingPlan.rawValue, forKey: "exportStyle.planType")
        defaults.set(1, forKey: "exportStyle.defaultsVersion")
        XCTAssertEqual(ExportStyleSettings.load().planType, .automatic)
        XCTAssertFalse(ExportStyleSettings.takePlanMovedNotice())
    }

    func testThePlanIsStraightenedByDefaultAndOnceAfterUpgrade() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let defaults = UserDefaults.standard
        defaults.set("as_captured", forKey: "exportStyle.orientation")
        defaults.set(4, forKey: "exportStyle.defaultsVersion")
        XCTAssertEqual(ExportStyleSettings.load().orientation, "longest_horizontal")
        var chosen = ExportStyleSettings.load()
        chosen.orientation = "as_captured"
        chosen.save()
        XCTAssertEqual(ExportStyleSettings.load().orientation, "as_captured")
        defaults.removeObject(forKey: "exportStyle.orientation")
        XCTAssertEqual(ExportStyleSettings.load().orientation, "longest_horizontal")
    }

    func testAutomaticLetsTheServerPickByPurpose() {
        XCTAssertEqual(query(settings(planType: .automatic)), ["style": "auto"])
    }

    func testDefaultListingPlanMovesToAutomaticButAChosenFullReportStays() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let defaults = UserDefaults.standard
        defaults.set(ExportPlanType.listingPlan.rawValue, forKey: "exportStyle.planType")
        defaults.set(3, forKey: "exportStyle.defaultsVersion")
        XCTAssertEqual(ExportStyleSettings.load().planType, .automatic)
        defaults.set(ExportPlanType.fullReport.rawValue, forKey: "exportStyle.planType")
        defaults.set(3, forKey: "exportStyle.defaultsVersion")
        XCTAssertEqual(ExportStyleSettings.load().planType, .fullReport)
        var chosen = ExportStyleSettings.load()
        chosen.planType = .listingPlan
        chosen.save()
        XCTAssertEqual(ExportStyleSettings.load().planType, .listingPlan)
    }

    func testWalkPathToggleMapsToQueryValue() {
        var on = settings()
        on.showWalkPath = true
        var off = settings()
        off.showWalkPath = false
        XCTAssertEqual(query(on)["walk_path"], "1")
        XCTAssertEqual(query(off)["walk_path"], "0")
    }

    func testListingPlanIgnoresAllOtherToggles() {
        var s = settings(planType: .listingPlan, showFurniture: true)
        s.showWalkPath = true
        s.roomFill = "white"
        s.orientation = "longest_horizontal"
        XCTAssertEqual(query(s), ["style": "funda"])
    }

    func testRoundTripPreservesEmptyFurnitureCategories() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let changed = settings(categories: [])
        changed.save()
        XCTAssertEqual(ExportStyleSettings.load().furnitureCategories, [])
    }

    func testRoundTripPreservesCustomSubset() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let changed = settings(categories: ["bed", "sofa"])
        changed.save()
        XCTAssertEqual(ExportStyleSettings.load().furnitureCategories, ["bed", "sofa"])
    }

    func testListingPlanRoundTripsAcrossReloads() {
        let original = ExportStyleSettings.load()
        defer { original.save() }
        let changed = settings(planType: .listingPlan)
        changed.save()
        XCTAssertEqual(ExportStyleSettings.load().planType, .listingPlan)
    }
}
