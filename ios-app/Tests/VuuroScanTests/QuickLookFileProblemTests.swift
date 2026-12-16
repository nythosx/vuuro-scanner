import XCTest
@testable import VuuroScan

final class QuickLookFileProblemTests: XCTestCase {
    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("quicklook-\(UUID().uuidString)-\(name)")
    }

    func testAMissingFileIsNamed() {
        XCTAssertEqual(QuickLookPreview.fileProblem(at: temporaryURL("plan.pdf")), "the file is missing")
    }

    func testAnEmptyFileIsNamed() throws {
        let url = temporaryURL("empty.pdf")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(QuickLookPreview.fileProblem(at: url), "the file is empty")
    }

    func testAFileWithContentOpens() throws {
        let url = temporaryURL("plan.pdf")
        try Data("%PDF-1.4".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(QuickLookPreview.fileProblem(at: url))
    }
}
