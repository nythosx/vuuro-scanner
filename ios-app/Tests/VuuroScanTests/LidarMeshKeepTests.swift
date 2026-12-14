import XCTest
@testable import VuuroScan

final class LidarMeshKeepTests: XCTestCase {
    private func piece(_ id: String, faces: Int, at x: Float = 0) -> LidarMeshAnchorCopy {
        let points: [Float] = [x, 0, 0, x + 1, 0, 0, x, 1, 1]
        let vertices = points.withUnsafeBufferPointer { Data(buffer: $0) }
        let transform: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        return LidarMeshAnchorCopy(identifier: id, transform: transform, vertexCount: 3, faceCount: faces, vertices: vertices, normals: nil, faces: Data(count: faces * 12), classification: nil)
    }

    func testPiecesThatRoomPlanDropsStayInTheCapture() {
        var keep = LidarMeshKeep()
        _ = keep.update([piece("a", faces: 100, at: 0), piece("b", faces: 200, at: 3), piece("c", faces: 300, at: 6)])
        let faces = keep.update([piece("c", faces: 50, at: 6)])
        XCTAssertEqual(keep.all.map(\.identifier), ["a", "b", "c"])
        XCTAssertEqual(faces.kept, 350)
        XCTAssertEqual(faces.current, 50)
        XCTAssertTrue(LidarMeshKeep.shrank(kept: faces.kept, current: faces.current))
    }

    func testAPieceKeepsItsNewestCopyAndNewPiecesAreAdded() {
        var keep = LidarMeshKeep()
        _ = keep.update([piece("a", faces: 100)])
        _ = keep.update([piece("a", faces: 400), piece("b", faces: 10, at: 3)])
        XCTAssertEqual(keep.all.map(\.faceCount), [400, 10])
        XCTAssertFalse(LidarMeshKeep.shrank(kept: keep.faceCount, current: 410))
    }

    func testADroppedPieceIsLeftOutWhenANewPieceCoversTheSamePlace() {
        var keep = LidarMeshKeep()
        _ = keep.update([piece("old", faces: 100, at: 0), piece("far", faces: 20, at: 5)])
        _ = keep.update([piece("new", faces: 120, at: 0.05)])
        XCTAssertEqual(keep.all.map(\.identifier), ["far", "new"])
    }

    func testTwoNewPiecesInTheSamePlaceDoNotCountTwiceTowardsCoveringAnOldOne() {
        var keep = LidarMeshKeep()
        _ = keep.update([piece("old", faces: 100, at: 0)])
        _ = keep.update([strip("n1"), strip("n2")])
        XCTAssertEqual(keep.all.map(\.identifier), ["old", "n1", "n2"])
    }

    func testTwoNewPiecesSideBySideCoverAnOldOneTogether() {
        var keep = LidarMeshKeep()
        _ = keep.update([piece("old", faces: 100, at: 0)])
        _ = keep.update([strip("left", from: 0, to: 0.5), strip("right", from: 0.5, to: 1)])
        XCTAssertEqual(keep.all.map(\.identifier), ["left", "right"])
    }

    private func strip(_ id: String, from: Float = 0, to: Float = 0.35) -> LidarMeshAnchorCopy {
        let points: [Float] = [from, 0, 0, to, 1, 1, from, 1, 0]
        let vertices = points.withUnsafeBufferPointer { Data(buffer: $0) }
        let transform: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        return LidarMeshAnchorCopy(identifier: id, transform: transform, vertexCount: 3, faceCount: 10, vertices: vertices, normals: nil, faces: Data(count: 120), classification: nil)
    }

    func testTheBoxFollowsThePieceTransform() {
        var copy = piece("a", faces: 1)
        copy = LidarMeshAnchorCopy(identifier: "a", transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 10, 0, 0, 1], vertexCount: copy.vertexCount, faceCount: 1, vertices: copy.vertices, normals: nil, faces: copy.faces, classification: nil)
        let box = LidarMeshBox.of(copy)
        XCTAssertEqual(box?.low.x ?? 0, 10 - LidarMeshBox.padM, accuracy: 0.001)
        XCTAssertEqual(box?.high.x ?? 0, 11 + LidarMeshBox.padM, accuracy: 0.001)
    }

    func testAPositionResetStartsTheKeptMeshAgain() {
        var keep = LidarMeshKeep()
        _ = keep.update([piece("a", faces: 100)])
        keep.clear()
        _ = keep.update([piece("b", faces: 20)])
        XCTAssertEqual(keep.all.map(\.identifier), ["b"])
    }
}
