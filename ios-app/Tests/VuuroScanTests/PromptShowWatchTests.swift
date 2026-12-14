import XCTest
@testable import VuuroScan

@MainActor
final class PromptShowWatchTests: XCTestCase {
    func testAQuestionThatNeverAppearsIsReported() async throws {
        var reports: [String] = []
        let watch = PromptShowWatch(timeoutNanoseconds: 50_000_000) { reports.append($0) }
        watch.asked("Room name question: single room")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(reports, ["Room name question: single room was asked but did not appear within 0 s"])
        XCTAssertFalse(watch.isWaiting)
    }

    func testAQuestionThatAppearsIsNotReported() async throws {
        var reports: [String] = []
        let watch = PromptShowWatch(timeoutNanoseconds: 100_000_000) { reports.append($0) }
        watch.asked("Room name question: multi-room")
        watch.shown("Room name question: multi-room")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(reports, [])
        XCTAssertFalse(watch.isWaiting)
    }

    func testCancelStopsTheReport() async throws {
        var reports: [String] = []
        let watch = PromptShowWatch(timeoutNanoseconds: 100_000_000) { reports.append($0) }
        watch.asked("Room name question: single room")
        XCTAssertTrue(watch.isWaiting)
        watch.cancel()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(reports, [])
    }

    func testAQuestionThatNeverAppearsGoesOnWithoutIt() async throws {
        var reports: [String] = []
        var wentOn = 0
        let watch = PromptShowWatch(timeoutNanoseconds: 50_000_000) { reports.append($0) }
        watch.asked("Room name question: single room") { wentOn += 1 }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(wentOn, 1)
        XCTAssertEqual(reports, ["Room name question: single room was asked but did not appear within 0 s, went on without it"])
    }

    func testAQuestionThatAppearsDoesNotGoOnWithoutIt() async throws {
        var wentOn = 0
        let watch = PromptShowWatch(timeoutNanoseconds: 50_000_000) { _ in }
        watch.asked("Room name question: multi-room") { wentOn += 1 }
        watch.shown("Room name question: multi-room")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(wentOn, 0)
    }

    func testAskingAgainReportsOnlyOnce() async throws {
        var reports: [String] = []
        let watch = PromptShowWatch(timeoutNanoseconds: 50_000_000) { reports.append($0) }
        watch.asked("Room name question: single room")
        watch.asked("Room name question: single room")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(reports.count, 1)
    }
}
