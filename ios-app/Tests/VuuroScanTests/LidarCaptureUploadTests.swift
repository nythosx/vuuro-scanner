import XCTest
@testable import VuuroScan

@MainActor
final class LidarCaptureUploadTests: XCTestCase {
    func testTheComputerSettingSendsTheCapture() {
        XCTAssertEqual(WebTourAutoPublisher.job(for: nil), .sendCapture)
        XCTAssertEqual(WebTourAutoPublisher.job(for: ModelQualitySettings.Mode.computer.rawValue), .sendCapture)
        XCTAssertEqual(WebTourAutoPublisher.job(for: "unknown"), .sendCapture)
    }

    func testThePhoneSettingStillBuildsOnThePhone() {
        XCTAssertEqual(WebTourAutoPublisher.job(for: ModelQualitySettings.Mode.phone.rawValue), .buildOnPhone)
    }

    func testTheJobTextsNameWhatIsSent() {
        XCTAssertEqual(WebTourAutoPublisher.Job.sendCapture.name, "The capture for the 3D build")
        XCTAssertEqual(WebTourAutoPublisher.Job.buildOnPhone.name, "The web tour 3D model")
        for job in [WebTourAutoPublisher.Job.sendCapture, .buildOnPhone] {
            XCTAssertFalse(job.firstStep.localizedCaseInsensitiveContains("memory"))
            XCTAssertFalse(job.firstStep.contains("\u{2014}"))
        }
    }

    func testACaptureOverTheServerLimitIsNotSent() {
        XCTAssertEqual(WebTourAutoPublisher.maxCaptureZipBytes, 600 * 1024 * 1024)
        XCTAssertNil(WebTourAutoPublisher.captureTooLargeText(bytes: WebTourAutoPublisher.maxCaptureZipBytes))
        let text = WebTourAutoPublisher.captureTooLargeText(bytes: WebTourAutoPublisher.maxCaptureZipBytes + 1)
        XCTAssertNotNil(text)
        XCTAssertTrue(text?.contains("Export capture files") == true)
        XCTAssertFalse(text?.contains("\u{2014}") == true)
    }

    func testTheSentNoteGivesTheSizeAndThePhotos() {
        let note = WebTourAutoPublisher.captureSentNote(bytes: 88_000_000, frames: 174)
        XCTAssertTrue(note.hasPrefix("The capture is on the server for the 3D build"))
        XCTAssertTrue(note.contains("174 photos"))
        XCTAssertTrue(note.contains("MB"))
        XCTAssertFalse(note.contains("\u{2014}"))
    }

    func testTextureAndTheBuildLockUseTheSameMemoryMinimum() {
        XCTAssertEqual(MeshViewer.modeMinimumMemoryBytes, HeavyBuildGuard.minimumMemoryBytes)
        XCTAssertTrue(MeshViewer.lowMemoryForMode(available: HeavyBuildGuard.minimumMemoryBytes - 1))
        XCTAssertFalse(MeshViewer.lowMemoryForMode(available: HeavyBuildGuard.minimumMemoryBytes))
    }

    func testSendFreesThePhotoViewFirstAndSaysItWithoutNumbers() {
        let note = MeshViewer.freedForSendNote
        XCTAssertTrue(note.contains("free memory"))
        XCTAssertFalse(note.contains("MB"))
        XCTAssertFalse(note.contains("try again"))
        XCTAssertFalse(note.contains("\u{2014}"))
        XCTAssertGreaterThan(MeshViewer.freeMemoryPollNanoseconds, 0)
        XCTAssertGreaterThan(MeshViewer.freeMemoryPolls, 1)
    }

    func testSendWithLowMemorySendsTheCaptureWithoutNumbers() {
        let note = MeshViewer.sentForComputerNote
        XCTAssertTrue(note.hasPrefix(HeavyBuildGuard.later))
        XCTAssertTrue(note.contains("being sent"))
        XCTAssertTrue(MeshViewer.alreadySendingNote.hasPrefix(HeavyBuildGuard.later))
        XCTAssertFalse(note.contains("MB"))
        XCTAssertFalse(note.contains("try again"))
        XCTAssertFalse(note.contains("\u{2014}"))
    }

    func testTheFileChecksumMatchesTheChecksumOfTheBytes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-sha-\(UUID().uuidString).zip")
        defer {
            do { try FileManager.default.removeItem(at: url) } catch {}
        }
        var bytes = Data(count: 10_000)
        for index in bytes.indices {
            bytes[index] = UInt8(index % 251)
        }
        try bytes.write(to: url)
        XCTAssertEqual(try ScanServiceClient.sha256Hex(file: url, chunkBytes: 4096), ScanServiceClient.sha256Hex(bytes))
        XCTAssertEqual(try ScanServiceClient.sha256Hex(file: url), ScanServiceClient.sha256Hex(bytes))
    }

    func testTheCaptureInfoReadsTheServerAnswer() throws {
        let json = Data(#"{"url":"https://scan.example/scan-sessions/a/export/lidar-capture.zip","bytes":4804519,"uploaded_at":"2026-12-04T14:27:37+00:00","frames":12,"has_mesh":true}"#.utf8)
        let info = try JSONDecoder().decode(LidarCaptureInfo.self, from: json)
        XCTAssertEqual(info.bytes, 4_804_519)
        XCTAssertEqual(info.frames, 12)
        XCTAssertTrue(info.hasMesh)
    }
}
