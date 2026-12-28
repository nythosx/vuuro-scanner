import XCTest
@testable import VuuroScan

final class ChunkUploadRetryTests: XCTestCase {
    private struct Dropped: Error {}

    func testADroppedConnectionRetriesTheSamePieceAfterAWait() async throws {
        var resumes = 0
        var retries = 0
        var waited: [UInt64] = []
        let next = try await ScanServiceClient.offsetAfterChunkError(.transport(Dropped()), offset: 4096, total: 10_000, resumes: &resumes, retries: &retries) { waited.append($0) }
        XCTAssertEqual(next, 4096)
        XCTAssertEqual(retries, 1)
        XCTAssertEqual(waited, [2_000_000_000])
    }

    func testABusyServerIsRetriedButAClientErrorIsNot() async throws {
        var resumes = 0
        var retries = 0
        let next = try await ScanServiceClient.offsetAfterChunkError(.unexpectedStatus(503, body: ""), offset: 0, total: 10, resumes: &resumes, retries: &retries) { _ in }
        XCTAssertEqual(next, 0)
        do {
            _ = try await ScanServiceClient.offsetAfterChunkError(.unexpectedStatus(400, body: ""), offset: 0, total: 10, resumes: &resumes, retries: &retries) { _ in }
            XCTFail("a 400 must not be retried")
        } catch {}
    }

    func testRetriesStopAfterTheLastWait() async throws {
        var resumes = 0
        var retries = ScanServiceClient.chunkRetryDelaysSeconds.count
        do {
            _ = try await ScanServiceClient.offsetAfterChunkError(.transport(Dropped()), offset: 0, total: 10, resumes: &resumes, retries: &retries) { _ in }
            XCTFail("the upload must stop after the last retry")
        } catch {}
    }

    func testAPieceTheServerAlreadyHasResumesFromItsCount() async throws {
        var resumes = 0
        var retries = 0
        let next = try await ScanServiceClient.offsetAfterChunkError(.unexpectedStatus(409, body: #"{"received_bytes": 8192}"#), offset: 4096, total: 10_000, resumes: &resumes, retries: &retries) { _ in }
        XCTAssertEqual(next, 8192)
        XCTAssertEqual(resumes, 1)
        XCTAssertEqual(retries, 0)
    }
}
