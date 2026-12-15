import XCTest
@testable import VuuroScan

final class CrashWatchTests: XCTestCase {
    private func marker(inBackground: Bool, step: String) -> SessionMarker {
        SessionMarker(
            startedAt: Date(timeIntervalSince1970: 1_796_330_000),
            updatedAt: Date(timeIntervalSince1970: 1_796_330_370),
            appVersion: "1.0.0 (3)",
            commit: "abc1234",
            screen: "3D mesh, Photo",
            step: step,
            sessionId: "s-1",
            freeMemoryMB: 84,
            lowestFreeMemoryMB: 67,
            inBackground: inBackground
        )
    }

    private func store() -> SessionMarkerStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("CrashWatchTests-\(UUID().uuidString)", isDirectory: true).appendingPathComponent("session.json")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        return SessionMarkerStore(url: url)
    }

    func testTheMarkerIsKeptOnDiskUntilACleanEnd() throws {
        let store = store()
        XCTAssertNil(try store.load())
        let saved = marker(inBackground: false, step: "Photo model")
        try store.save(saved)
        XCTAssertEqual(try store.load(), saved)
        try store.clear()
        XCTAssertNil(try store.load())
    }

    func testAForcedStopOnScreenIsUnexpectedWithScreenStepAndMemory() {
        let previous = marker(inBackground: false, step: "Photo model")
        XCTAssertTrue(SessionEnd.unexpected(previous))
        let text = SessionEnd.report(previous)
        XCTAssertTrue(text.hasPrefix("Last session ended unexpectedly: "), text)
        XCTAssertTrue(text.contains("screen 3D mesh, Photo"))
        XCTAssertTrue(text.contains("step Photo model"))
        XCTAssertTrue(text.contains("free memory 84 MB"))
        XCTAssertTrue(text.contains("lowest free memory 67 MB"))
        XCTAssertTrue(text.contains("session s-1"))
    }

    func testAStopInTheBackgroundDuringABuildIsUnexpected() {
        let previous = marker(inBackground: true, step: "Send to web tour")
        XCTAssertTrue(SessionEnd.unexpected(previous))
        XCTAssertTrue(SessionEnd.report(previous).hasPrefix("Last session ended unexpectedly in the background: "))
    }

    func testAnIdleAppClosedByIOSInTheBackgroundIsNotACrash() {
        let previous = marker(inBackground: true, step: SessionEnd.noStep)
        XCTAssertFalse(SessionEnd.unexpected(previous))
        XCTAssertTrue(SessionEnd.report(previous).hasPrefix("Last session ended in the background: "))
    }

    func testUnknownMemoryIsSaidSo() {
        XCTAssertEqual(SessionEnd.memoryText(nil), "not known")
        XCTAssertEqual(SessionEnd.memoryText(450), "450 MB")
    }

    func testMetricKitCrashAndHangLines() {
        let end = Date(timeIntervalSince1970: 1_796_330_400)
        let crash = MetricKitSummary.crash(exceptionType: 10, exceptionCode: 0, signal: 9, reason: "Namespace SPRINGBOARD", build: "3", end: end)
        XCTAssertTrue(crash.hasPrefix("MetricKit crash before "))
        XCTAssertTrue(crash.contains("EXC_CRASH"))
        XCTAssertTrue(crash.contains("SIGKILL"))
        XCTAssertTrue(crash.contains("reason: Namespace SPRINGBOARD"))
        XCTAssertTrue(MetricKitSummary.hang(seconds: 3.25, build: "3", end: end).hasPrefix("MetricKit hang of 3.2 s before "))
        XCTAssertEqual(MetricKitSummary.signalName(11), "SIGSEGV")
        XCTAssertEqual(MetricKitSummary.exceptionName(1), "EXC_BAD_ACCESS")
    }

    func testTheCrashedThreadIsListedTopFirstWithTheException() throws {
        let json = """
        {"crashDiagnostics":[{"diagnosticMetaData":{"signal":6,"exceptionReason":{"exceptionName":"NSInvalidArgumentException","className":"NSException","composedMessage":"bad texture"}},
        "callStackTree":{"callStackPerThread":true,"callStacks":[
        {"threadAttributed":false,"callStackRootFrames":[{"binaryName":"libsystem_kernel.dylib","binaryUUID":"AAA","offsetIntoBinaryTextSegment":3284,"subFrames":[{"binaryName":"dyld","binaryUUID":"BBB","offsetIntoBinaryTextSegment":21796}]}]},
        {"threadAttributed":true,"callStackRootFrames":[{"binaryName":"libsystem_c.dylib","binaryUUID":"CCC","offsetIntoBinaryTextSegment":120,"subFrames":[{"binaryName":"VuuroScan","binaryUUID":"DDD","offsetIntoBinaryTextSegment":5474752,"subFrames":[{"binaryName":"SwiftUI","binaryUUID":"EEE","offsetIntoBinaryTextSegment":99}]}]}]}
        ]}}]}
        """
        let lines = try MetricKitSummary.crashedThread(json: Data(json.utf8), maxFrames: 2)
        XCTAssertEqual(lines, [
            "Exception: NSInvalidArgumentException, NSException, bad texture",
            "Crashed thread, 2 frame(s), top first:",
            "0 libsystem_c.dylib +120 CCC",
            "1 VuuroScan +5474752 DDD",
        ])
    }

    func testAReportWithoutAMarkedThreadSaysSo() throws {
        let json = #"{"crashDiagnostics":[{"callStackTree":{"callStacks":[{"threadAttributed":false,"callStackRootFrames":[]}]}}]}"#
        XCTAssertEqual(try MetricKitSummary.crashedThread(json: Data(json.utf8), maxFrames: 40), ["No thread is marked as the crashed one"])
        XCTAssertEqual(try MetricKitSummary.crashedThread(json: Data(#"{"hangDiagnostics":[]}"#.utf8), maxFrames: 40), [])
    }

    func testMemoryKillsInTheExitCountsAreLogged() {
        let end = Date(timeIntervalSince1970: 1_796_330_400)
        XCTAssertNil(MetricKitSummary.exits(MetricKitSummary.Exits(foregroundNormal: 4), end: end))
        let text = MetricKitSummary.exits(MetricKitSummary.Exits(foregroundNormal: 4, foregroundMemoryLimit: 3), end: end)
        XCTAssertNotNil(text)
        XCTAssertTrue(text?.contains("on screen 3 memory limit") == true)
    }

    func testAReportWithoutAScanIsKeptForTheNextScan() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pending-\(UUID().uuidString)").appendingPathComponent("pending-report.json")
        let store = PendingReportStore(url: url)
        XCTAssertNil(try store.load())
        let report = SessionReport(text: "Last session ended unexpectedly", screen: "Home", step: "none", freeMemoryMB: 90, lowestFreeMemoryMB: 60, startedAt: "2026-12-03T19:51:00Z", lastSeenAt: "2026-12-03T19:52:00Z", app: "1.0 (5)", commit: "d6fa5a0", recentLog: ["a", "b"])
        try store.save(report)
        XCTAssertEqual(try store.load(), report)
        store.clear()
        XCTAssertNil(try store.load())
    }

    func testTheReportUsesTheServerFieldNames() throws {
        let report = SessionReport(text: "t", screen: "s", step: "p", freeMemoryMB: nil, lowestFreeMemoryMB: 5, startedAt: "a", lastSeenAt: "b", app: "c", commit: "d", recentLog: [])
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(report), encoding: .utf8))
        XCTAssertTrue(json.contains("\"lowest_free_memory_mb\":5"))
        XCTAssertTrue(json.contains("\"recent_log\":[]"))
        XCTAssertTrue(json.contains("\"last_seen_at\":\"b\""))
    }

    func testTheMarkerStepIsTheLastStepStillRunning() {
        XCTAssertEqual(SessionSteps.current([]), SessionEnd.noStep)
        XCTAssertEqual(SessionSteps.current(["auto web tour, the web file", "Texture"]), "Texture")
    }

    func testAKeptReportIsOnlyRemovedWhenItIsTheOneThatWasSent() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pending-\(UUID().uuidString)").appendingPathComponent("pending-report.json")
        let store = PendingReportStore(url: url)
        let sent = SessionReport(text: "first", screen: "Home", step: "none", freeMemoryMB: nil, lowestFreeMemoryMB: nil, startedAt: "a", lastSeenAt: "b", app: "c", commit: "d", recentLog: [])
        let newer = SessionReport(text: "second", screen: "Photo", step: "Photo model", freeMemoryMB: 80, lowestFreeMemoryMB: 60, startedAt: "e", lastSeenAt: "f", app: "c", commit: "d", recentLog: [])
        try store.save(newer)
        store.clear(ifStill: sent)
        XCTAssertTrue(store.exists)
        XCTAssertEqual(try store.load(), newer)
        store.clear(ifStill: newer)
        XCTAssertFalse(store.exists)
    }
}
