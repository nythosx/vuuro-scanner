import ARKit
import XCTest
@testable import VuuroScan

@MainActor
final class LidarAppEventSaveTests: XCTestCase {
    private func savedEvents(_ recorder: LidarCaptureRecorder) throws -> [String] {
        let folder = try XCTUnwrap(recorder.directory)
        let data = try Data(contentsOf: folder.appendingPathComponent(LidarCaptureLibrary.manifestName))
        let manifest = try JSONDecoder().decode(LidarCaptureManifest.self, from: data)
        return manifest.appEvents ?? []
    }

    func testMomentIsNotMarkedWithoutARecording() {
        XCTAssertFalse(LidarCaptureRecorder().markMoment())
    }

    func testMomentAndRoomEndErrorAreInCaptureJsonAtOnce() throws {
        let recorder = LidarCaptureRecorder()
        recorder.start(session: ARSession())
        defer {
            if let folder = recorder.directory {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        XCTAssertTrue(recorder.markMoment())
        XCTAssertTrue(try savedEvents(recorder).contains { $0.contains("marked by tester") })
        recorder.stop()
        XCTAssertFalse(recorder.markMoment())
        recorder.recordSessionEnd(error: NSError(domain: "RoomCaptureSession.CaptureError", code: 2))
        let events = try savedEvents(recorder)
        XCTAssertTrue(events.contains { $0.contains("room session ended by error RoomCaptureSession.CaptureError 2") })
        XCTAssertEqual(events.filter { $0.contains("marked by tester") }.count, 1)
    }
}
