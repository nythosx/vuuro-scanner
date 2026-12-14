import XCTest
@testable import VuuroScan

final class RoomNameChoiceTests: XCTestCase {
    func testOneTypeIsSavedAsThatType() {
        XCTAssertEqual(RoomNameChoice.from(selected: ["kitchen"], text: ""), .type("kitchen"))
        XCTAssertEqual(RoomNameChoice.type("kitchen").confirmedValue, "kitchen")
    }

    func testSeveralTypesBecomeOneNameForAStudio() {
        let choice = RoomNameChoice.from(selected: ["kitchen", "bedroom"], text: "")
        XCTAssertEqual(choice, .several(["kitchen", "bedroom"]))
        XCTAssertEqual(choice?.confirmedValue, "Kitchen + Bedroom")
    }

    func testATypedNameWinsOverTheChips() {
        XCTAssertEqual(RoomNameChoice.from(selected: ["kitchen"], text: "  Studio  "), .custom("Studio"))
    }

    func testNothingChosenGivesNoName() {
        XCTAssertNil(RoomNameChoice.from(selected: [], text: "   "))
    }

    func testTheNameNeverPassesTheServerLimit() {
        let longest = ["walk_in_closet", "laundry_room", "storage_room", "dining_room", "living_room"]
        let choice = RoomNameChoice.from(selected: longest, text: "")
        XCTAssertEqual(choice, .several(Array(longest.prefix(4))))
        XCTAssertLessThanOrEqual(choice?.confirmedValue.count ?? 0, RoomNameChoice.maxLength)
        XCTAssertLessThanOrEqual(RoomNameChoice.from(selected: [], text: String(repeating: "a", count: 80))?.confirmedValue.count ?? 0, 60)
    }

    func testTheSheetStartsFromWhatTheRoomAlreadyHas() {
        XCTAssertEqual(RoomNameChoice.initialSelection(confirmed: "bedroom", guess: "kitchen"), ["bedroom"])
        XCTAssertEqual(RoomNameChoice.initialSelection(confirmed: "Kitchen + Bedroom", guess: nil), ["kitchen", "bedroom"])
        XCTAssertEqual(RoomNameChoice.initialSelection(confirmed: "Studio", guess: "kitchen"), [])
        XCTAssertEqual(RoomNameChoice.initialSelection(confirmed: nil, guess: "kitchen"), ["kitchen"])
    }

    func testATypePickedWhenRoomPlanHadNoGuessIsSentAsTheConfirmedType() {
        let sent = CapturedRoomExporter.roomType(guess: nil, confirmation: RoomTypeConfirmation(value: "bedroom", answeredForGuessType: nil))
        XCTAssertNil(sent?.guess)
        XCTAssertNil(sent?.guessSource)
        XCTAssertEqual(sent?.confirmed, "bedroom")
    }

    func testATypePickedForAnEarlierGuessIsStillSent() {
        let guess = RoomTypeClassifier.Guess(type: "living_room", source: "object_heuristic")
        let sent = CapturedRoomExporter.roomType(guess: guess, confirmation: RoomTypeConfirmation(value: "office", answeredForGuessType: "bedroom"))
        XCTAssertEqual(sent?.guess, "living_room")
        XCTAssertEqual(sent?.confirmed, "office")
    }

    func testAGuessWithoutAnAnswerIsSentUnconfirmedAndNothingIsSentWithoutEither() {
        let guess = RoomTypeClassifier.Guess(type: "kitchen", source: "roomplan_section")
        let sent = CapturedRoomExporter.roomType(guess: guess, confirmation: nil)
        XCTAssertEqual(sent?.guess, "kitchen")
        XCTAssertNil(sent?.confirmed)
        XCTAssertNil(CapturedRoomExporter.roomType(guess: nil, confirmation: nil))
    }

    func testARoomWithoutAGuessIsSentWithoutGuessKeys() throws {
        let sent = try XCTUnwrap(CapturedRoomExporter.roomType(guess: nil, confirmation: RoomTypeConfirmation(value: "bedroom", answeredForGuessType: nil)))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sent)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["confirmed"])
    }

    func testNotSureStillAsksForTheRoomNameAfterTheScan() {
        XCTAssertTrue(RoomNamePrompt.isNeeded(answered: false, confirmation: nil))
        XCTAssertTrue(RoomNamePrompt.isNeeded(answered: true, confirmation: nil))
        XCTAssertFalse(RoomNamePrompt.isNeeded(answered: true, confirmation: "bedroom"))
        XCTAssertFalse(RoomNamePrompt.isNeeded(answered: true, confirmation: "other"))
    }
}
