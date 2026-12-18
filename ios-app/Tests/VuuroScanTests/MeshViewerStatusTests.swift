import XCTest
@testable import VuuroScan

final class MeshViewerStatusTests: XCTestCase {
    func testABuildLaterMessageGetsAShortTitle() {
        let parts = MeshViewerStatus.split(HeavyBuildGuard.captureRunning(step: "Send to web tour"))
        XCTAssertEqual(parts.title, "3D builds later")
        XCTAssertTrue(parts.later)
        XCTAssertFalse(parts.body.hasPrefix("3D builds later"))
        XCTAssertFalse(parts.body.isEmpty)
    }

    func testKeptComputerWalkthroughIsACalmNoteWithATitle() {
        let parts = MeshViewerStatus.split(MeshViewerStatus.computerModelKeptNote)
        XCTAssertEqual(parts.title, "Web tour keeps the computer's 3D")
        XCTAssertFalse(parts.later)
        XCTAssertFalse(parts.body.hasPrefix("Web tour keeps"))
        XCTAssertFalse(parts.body.contains("Could not"))
    }

    func testAnotherMessageStaysAsItIs() {
        let parts = MeshViewerStatus.split("This capture has no frame photos to color the mesh with.")
        XCTAssertNil(parts.title)
        XCTAssertFalse(parts.later)
        XCTAssertEqual(parts.body, "This capture has no frame photos to color the mesh with.")
    }

    func testTheFirstHintIsShortAndTheFullHintStaysInTheDetails() {
        XCTAssertLessThan(MeshViewer.firstHintText.count, MeshViewer.orbitHint.count)
        XCTAssertTrue(MeshViewer.orbitHint.hasPrefix(MeshViewer.firstHintText.dropLast()))
    }
}
