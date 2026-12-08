import XCTest
@testable import VuuroScan

@MainActor
final class CaptureStorageTests: XCTestCase {
    private func capture(_ name: String, property: String?, unit: String?, minutes: Double?, bytes: Int64, session: String? = "s") -> StoredCapture {
        StoredCapture(
            url: URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true),
            createdAt: minutes.map { Date(timeIntervalSince1970: 1_800_000_000 + $0 * 60) },
            sessionId: session,
            propertyId: property,
            unitId: unit,
            bytes: bytes,
            frames: 10
        )
    }

    func testCapturesAreGroupedByPropertyAndUnitNewestFirst() {
        let groups = CaptureStorage.grouped([
            capture("a", property: "prop-1", unit: "unit-1", minutes: 1, bytes: 100),
            capture("b", property: "prop-1", unit: "unit-1", minutes: 5, bytes: 100),
            capture("c", property: "prop-1", unit: "unit-2", minutes: 3, bytes: 500),
            capture("d", property: "prop-2", unit: "unit-1", minutes: 2, bytes: 50)
        ])
        XCTAssertEqual(groups.map(\.property), ["prop-1", "prop-2"])
        XCTAssertEqual(groups[0].bytes, 700)
        XCTAssertEqual(groups[0].count, 3)
        XCTAssertEqual(groups[0].units.map(\.unit), ["unit-2", "unit-1"])
        XCTAssertEqual(groups[0].units[1].captures.map(\.id), ["b", "a"])
    }

    func testCapturesWithoutAScanGoLastEvenWhenTheyAreTheLargest() {
        let groups = CaptureStorage.grouped([
            capture("x", property: nil, unit: nil, minutes: nil, bytes: 9_000, session: nil),
            capture("y", property: "prop-1", unit: "unit-1", minutes: 1, bytes: 10)
        ])
        XCTAssertEqual(groups.map(\.property), ["prop-1", CaptureStorage.unlinkedProperty])
        XCTAssertEqual(groups[1].units.map(\.unit), [CaptureStorage.unlinkedUnit])
    }

    func testCapturesWithoutADateSortAfterTheDatedOnes() {
        let groups = CaptureStorage.grouped([
            capture("old", property: "p", unit: "u", minutes: nil, bytes: 1),
            capture("new", property: "p", unit: "u", minutes: 4, bytes: 1)
        ])
        XCTAssertEqual(groups[0].units[0].captures.map(\.id), ["new", "old"])
    }

    func testFolderBytesCountsEveryFileInsideTheFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("storage-size-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("frames", isDirectory: true), withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: folder) } catch {} }
        try Data(repeating: 1, count: 50_000).write(to: folder.appendingPathComponent("capture.json"))
        try Data(repeating: 2, count: 70_000).write(to: folder.appendingPathComponent("frames/frame-0.jpg"))
        XCTAssertGreaterThanOrEqual(CaptureStorage.folderBytes(folder), 120_000)
        XCTAssertEqual(CaptureStorage.folderBytes(folder.appendingPathComponent("missing")), 0)
    }

    func testDeleteRemovesAFolderInsideTheCaptureRoot() throws {
        let folder = LidarCaptureLibrary.rootDirectory.appendingPathComponent("storage-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 1_000).write(to: folder.appendingPathComponent("capture.json"))
        let stored = StoredCapture(url: folder, createdAt: nil, sessionId: nil, propertyId: nil, unitId: nil, bytes: 1_000, frames: 0)
        try CaptureStorage.delete(stored)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDeleteRefusesAFolderOutsideTheCaptureRoot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("storage-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: folder) } catch {} }
        let stored = StoredCapture(url: folder, createdAt: nil, sessionId: nil, propertyId: nil, unitId: nil, bytes: 0, frames: 0)
        XCTAssertThrowsError(try CaptureStorage.delete(stored))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testTheConfirmTextWarnsWhenTheServerMayNotHaveTheCapture() {
        let onServer = CaptureStorage.confirmMessage(bytes: 5_000_000, copy: .onServer)
        let missing = CaptureStorage.confirmMessage(bytes: 5_000_000, copy: .notOnServer)
        let unknown = CaptureStorage.confirmMessage(bytes: 5_000_000, copy: .unknown)
        XCTAssertTrue(onServer.contains("stays on the server"))
        XCTAssertTrue(missing.contains("only copy"))
        XCTAssertTrue(unknown.contains("could not check"))
        for text in [onServer, missing, unknown] {
            XCTAssertTrue(text.contains("cannot be undone"))
            XCTAssertFalse(text.contains("\u{2014}"))
        }
        XCTAssertEqual(CaptureStorage.confirmTitle(.onServer), "Delete this capture from the phone?")
        XCTAssertEqual(CaptureStorage.confirmTitle(.notOnServer), "Delete the only copy?")
        XCTAssertEqual(CaptureStorage.confirmButton(.unknown), "Delete only copy")
    }

    func testOnlyTheCaptureTheServerHoldsCountsAsASafeCopy() {
        let stored = capture("2026-12-07T10-00-00", property: "p", unit: "u", minutes: 1, bytes: 1)
        func info(_ name: String?) -> LidarCaptureInfo {
            LidarCaptureInfo(url: "u", bytes: 1, uploadedAt: "t", frames: 1, hasMesh: true, capture: name, sha256: nil)
        }
        XCTAssertEqual(CaptureStorage.serverCopy(matching: info(stored.id), capture: stored), .onServer)
        XCTAssertEqual(CaptureStorage.serverCopy(matching: info("another-capture"), capture: stored), .notOnServer)
        XCTAssertEqual(CaptureStorage.serverCopy(matching: nil, capture: stored), .notOnServer)
        XCTAssertEqual(CaptureStorage.serverCopy(matching: info(nil), capture: stored), .unknown)
    }

    func testTheConfirmTextSaysWhenTheWebTourKeepsItsModelFromThisCapture() {
        let plain = CaptureStorage.confirmMessage(bytes: 5_000_000, copy: .onServer)
        let owner = CaptureStorage.confirmMessage(bytes: 5_000_000, copy: .onServer, ownsWebTourModel: true)
        XCTAssertFalse(plain.contains("web tour"))
        XCTAssertTrue(owner.hasPrefix(plain))
        XCTAssertTrue(owner.hasSuffix(CaptureStorage.webTourModelNote))
        XCTAssertFalse(owner.contains("\u{2014}"))
    }

    func testDeleteWaitsWhileAnotherBuildHoldsTheLock() {
        let stored = capture("busy", property: "p", unit: "u", minutes: 1, bytes: 1)
        XCTAssertNil(CaptureStorage.blocker(for: stored))
        let lock = HeavyBuildLock.shared.tryAcquire("the test build")
        XCTAssertNotNil(lock)
        XCTAssertEqual(CaptureStorage.blocker(for: stored), "Wait until the test build is done, then delete.")
        if let lock { HeavyBuildLock.shared.release(lock) }
        XCTAssertNil(CaptureStorage.blocker(for: stored))
    }
}
