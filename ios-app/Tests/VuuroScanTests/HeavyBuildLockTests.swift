import XCTest
@testable import VuuroScan

@MainActor
final class HeavyBuildLockTests: XCTestCase {
    private final class Names {
        var list: [String] = []
    }

    func testSecondBuildCannotTakeTheLockUntilTheFirstReleasesIt() throws {
        let lock = HeavyBuildLock()
        let first = try XCTUnwrap(lock.tryAcquire("the web tour 3D build"))
        XCTAssertNil(lock.tryAcquire("Send to web tour"))
        XCTAssertEqual(lock.holder?.name, "the web tour 3D build")
        lock.release(UUID())
        XCTAssertNotNil(lock.holder)
        lock.release(first)
        XCTAssertNil(lock.holder)
        XCTAssertNotNil(lock.tryAcquire("Send to web tour"))
    }

    func testWaitingBuildGetsTheLockAfterRelease() async throws {
        let lock = HeavyBuildLock()
        let first = try XCTUnwrap(lock.tryAcquire("View 3D mesh (Photo)"))
        let waitedFor = Names()
        let waiter = Task { @MainActor in
            try await lock.acquire("the web tour 3D build") { waitedFor.list.append($0) }
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        lock.release(first)
        let second = try await waiter.value
        XCTAssertEqual(waitedFor.list, ["View 3D mesh (Photo)"])
        XCTAssertEqual(lock.holder?.id, second)
    }

    func testWaitingStopsWhenCancelled() async throws {
        let lock = HeavyBuildLock()
        _ = try XCTUnwrap(lock.tryAcquire("Send to web tour"))
        let waiter = Task { @MainActor in
            try await lock.acquire("the web tour 3D build") { _ in }
        }
        waiter.cancel()
        do {
            _ = try await waiter.value
            XCTFail("The wait should stop when cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(lock.holder?.name, "Send to web tour")
    }

    func testPhoneCheckBlocksWhenHotOrLowOnMemory() {
        XCTAssertEqual(HeavyBuildGuard.block(available: 2_000 * 1_048_576, thermal: .serious), .hot)
        XCTAssertEqual(HeavyBuildGuard.block(available: 2_000 * 1_048_576, thermal: .critical), .hot)
        XCTAssertEqual(HeavyBuildGuard.block(available: 300 * 1_048_576, thermal: .nominal), .lowMemory(megabytes: 300))
        XCTAssertNil(HeavyBuildGuard.block(available: 2_000 * 1_048_576, thermal: .fair))
        XCTAssertNil(HeavyBuildGuard.block(available: 0, thermal: .nominal))
    }

    func testRefusalTextSaysWhatToDo() {
        XCTAssertEqual(HeavyBuildGuard.refusal(.hot, step: "Send to web tour"), "3D builds later. Send to web tour did not start now. Let the phone cool down, then try again.")
        XCTAssertEqual(HeavyBuildGuard.refusal(.lowMemory(megabytes: 300), step: "The Photo model"), "3D builds later. The Photo model did not start now. Close the 3D view and open it again, then try again.")
        XCTAssertFalse(HeavyBuildGuard.refusal(.lowMemory(megabytes: 300), step: "Send to web tour").localizedCaseInsensitiveContains("memory"))
        XCTAssertFalse(HeavyBuildGuard.refusal(.lowMemory(megabytes: 300), step: "Send to web tour").contains("MB"))
    }

    private func defaults() throws -> UserDefaults {
        let name = "HeavyBuildLockTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testModelOfAnotherCaptureIsKept() throws {
        let store = try defaults()
        XCTAssertNil(WebTourModelOwners.keepReason(sessionId: "s1", capture: "capture-a", captureRooms: 2, planRooms: 2, defaults: store))
        WebTourModelOwners.set("capture-a", for: "s1", defaults: store)
        XCTAssertNil(WebTourModelOwners.keepReason(sessionId: "s1", capture: "capture-a", captureRooms: 2, planRooms: 2, defaults: store))
        XCTAssertNotNil(WebTourModelOwners.keepReason(sessionId: "s1", capture: "capture-b", captureRooms: 3, planRooms: 3, defaults: store))
        XCTAssertNil(WebTourModelOwners.keepReason(sessionId: "s2", capture: "capture-b", captureRooms: 1, planRooms: 1, defaults: store))
    }

    func testCaptureWithOnlyTheNewRoomsDoesNotReplaceTheModel() throws {
        let store = try defaults()
        let reason = WebTourModelOwners.keepReason(sessionId: "s1", capture: "capture-b", captureRooms: 1, planRooms: 3, defaults: store)
        XCTAssertEqual(reason, "This capture has 1 of the 3 rooms of the scan, so the web tour keeps its 3D model. Open View 3D mesh, Photo, and tap Send to replace it.")
        XCTAssertNil(WebTourModelOwners.keepReason(sessionId: "s1", capture: "capture-b", captureRooms: 0, planRooms: 1, defaults: store))
    }

    func testManualBuildWaitsWhileACaptureRuns() {
        let recorder = NSObject()
        XCTAssertFalse(CaptureActivity.isRunning)
        CaptureActivity.started(recorder)
        XCTAssertTrue(CaptureActivity.isRunning)
        XCTAssertEqual(HeavyBuildGuard.captureRunning(step: "Send to web tour"), "3D builds later. Send to web tour starts when the capture is finished.")
        CaptureActivity.stopped(recorder)
        XCTAssertFalse(CaptureActivity.isRunning)
    }

    func testAGoneRecorderDoesNotBlockTheBuild() {
        var recorder: NSObject? = NSObject()
        CaptureActivity.started(recorder!)
        XCTAssertTrue(CaptureActivity.isRunning)
        recorder = nil
        XCTAssertFalse(CaptureActivity.isRunning)
    }
}
