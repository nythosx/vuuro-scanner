import XCTest
@testable import VuuroScan

final class LidarZipSweepTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testOldLidarZipsAreRemovedAndOtherFilesStay() throws {
        let directory = try folder()
        let old = directory.appendingPathComponent("lidar-old.zip")
        let fresh = directory.appendingPathComponent("lidar-fresh.zip")
        let other = directory.appendingPathComponent("photo-old.zip")
        for url in [old, fresh, other] {
            try Data([1]).write(to: url)
        }
        let longAgo = Date(timeIntervalSinceNow: -7200)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: other.path)
        let removed = LidarCaptureLibrary.sweepStaleZips(in: directory, olderThan: 3600)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testMissingDirectoryRemovesNothing() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-missing-\(UUID().uuidString)")
        XCTAssertEqual(LidarCaptureLibrary.sweepStaleZips(in: missing), 0)
    }
}
