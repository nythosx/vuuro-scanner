import XCTest
@testable import VuuroScan

final class DiagnosticsLogStoreTests: XCTestCase {
    private func makeStore(maxLines: Int = 5, maxBytes: Int = 600) -> DiagnosticsLogStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dlog-\(UUID().uuidString)")
            .appendingPathComponent("activity.log")
        return DiagnosticsLogStore(url: url, maxLines: maxLines, maxBytes: maxBytes)
    }

    func testRoundTripKeepsTabsNewlinesAndBackslashes() {
        let store = makeStore()
        let message = "a\tb\nc\\n d \\ end\r"
        let time = Date(timeIntervalSince1970: 1_800_000_000.123)
        store.append(.init(timestamp: time, category: "REQUEST", message: message))
        let lines = store.load()
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first?.message, message)
        XCTAssertEqual(lines.first?.category, "REQUEST")
        XCTAssertEqual(lines.first?.timestamp.timeIntervalSince1970 ?? 0, time.timeIntervalSince1970, accuracy: 0.001)
    }

    func testFileStaysBoundedAndKeepsNewestLines() {
        let store = makeStore()
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<40 {
            store.append(.init(timestamp: time.addingTimeInterval(Double(index)), category: "INFO", message: "line \(index)"))
        }
        let lines = store.load()
        XCTAssertLessThanOrEqual(lines.count, 5)
        XCTAssertEqual(lines.last?.message, "line 39")
    }

    func testGarbageIsSkippedAndLoggingRecovers() throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage line\n".utf8).write(to: store.url)
        XCTAssertTrue(store.load().isEmpty)
        store.append(.init(timestamp: Date(), category: "INFO", message: "after"))
        XCTAssertEqual(store.load().count, 1)
    }
}
