import XCTest
import SceneKit
@testable import VuuroScan

final class MeshTestRenderTests: XCTestCase {
    private func built() -> MeshSceneBuilder.Built {
        var value = MeshSceneBuilder.Built(scene: SCNScene(), triangles: 1200, cameraNode: SCNNode(), center: SCNVector3Zero, boundsMin: .zero, boundsMax: .zero, parts: [])
        value.planeFillFaces = 40
        value.cleanup.fragments = 7
        value.flatPoints = 9
        return value
    }

    private func output() -> MeshPhotoTexturer.Output {
        var value = MeshPhotoTexturer.Output(parts: [], images: [], photosUnreadable: 0, facesInPhoto: 900, facesFilled: 50, totalFaces: 1200, photosUsed: 120, gains: [], photosLinedUp: 156, photosChecked: 156, photoLimit: 160, photosInTexture: 118)
        value.atlasPages = 14
        value.atlasScale = 0.826
        value.outlierFaces = 33
        value.holeFix = .computerLike
        return value
    }

    func testStatsCarryTheBuildNumbers() {
        let stats = MeshTestRender.stats(built: built(), output: output())
        XCTAssertEqual(stats["triangles"], .int(1200))
        XCTAssertEqual(stats["photos_used"], .int(120))
        XCTAssertEqual(stats["atlas_pages"], .int(14))
        XCTAssertEqual(stats["atlas_scale_percent"], .int(83))
        XCTAssertEqual(stats["faces_in_photo_percent"], .number(75))
        XCTAssertEqual(stats["plane_fill_faces"], .int(40))
        XCTAssertEqual(stats["fragments_removed"], .int(7))
        XCTAssertEqual(stats["flat_points"], .int(9))
        XCTAssertEqual(stats["outlier_faces"], .int(33))
        XCTAssertEqual(stats["hole_fix"], .text(PhotoHoleFix.computerLike.title))
    }

    func testStatKeysFitWhatTheServerKeeps() throws {
        let stats = MeshTestRender.stats(built: built(), output: output())
        XCTAssertLessThanOrEqual(stats.count, 60)
        let pattern = try NSRegularExpression(pattern: "^[a-zA-Z0-9_ .%\\-]{1,64}$")
        for key in stats.keys {
            XCTAssertNotNil(pattern.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)), key)
        }
    }

    func testStatsEncodeAsPlainJSONValues() throws {
        let data = try JSONEncoder().encode(["a": TestRenderStat.int(3), "b": .number(1.5), "c": .text("E")])
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(decoded["a"] as? Int, 3)
        XCTAssertEqual(decoded["b"] as? Double, 1.5)
        XCTAssertEqual(decoded["c"] as? String, "E")
    }

    func testANumberThatIsNotFiniteIsSentAsNullInsteadOfFailingTheWholeRender() throws {
        let data = try JSONEncoder().encode(["gain": TestRenderStat.number(.nan), "far": .number(.infinity), "ok": .int(2)])
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(decoded["gain"] is NSNull)
        XCTAssertTrue(decoded["far"] is NSNull)
        XCTAssertEqual(decoded["ok"] as? Int, 2)
    }

    func testPhoneStatsNameEachStepAndTheHeat() throws {
        let stages = [MeshPhotoBuildLog.Stage(name: "photo depth", seconds: 3.456), MeshPhotoBuildLog.Stage(name: "3D scene", seconds: 1)]
        let stats = MeshTestRender.phoneStats(stages: stages, frames: 240, thermal: .fair, freeBytes: 2_000 * 1_048_576)
        XCTAssertEqual(stats["seconds_photo_depth"], .number(3.46))
        XCTAssertEqual(stats["seconds_3d_scene"], .number(1))
        XCTAssertEqual(stats["photo_seconds"], .number(4.46))
        XCTAssertEqual(stats["heat_at_send"], .text("fair"))
        XCTAssertEqual(stats["memory_free_mb_at_send"], .int(2_000))
        XCTAssertEqual(stats["frames"], .int(240))
        let all = MeshTestRender.stats(built: built(), output: output()).merging(stats) { first, _ in first }
        XCTAssertLessThanOrEqual(all.count, 60)
        let everyStep = ["photo depth", "visibility", "picking photos", "brightness", "seams", "photo pages", "3D scene"].map { MeshPhotoBuildLog.Stage(name: $0, seconds: 1) }
        let full = MeshTestRender.stats(built: built(), output: output()).merging(MeshTestRender.phoneStats(stages: everyStep, frames: 240)) { first, _ in first }
        XCTAssertLessThan(full.count, 60)
        let pattern = try NSRegularExpression(pattern: "^[a-zA-Z0-9_ .%\\-]{1,64}$")
        for key in all.keys {
            XCTAssertNotNil(pattern.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)), key)
        }
    }

    func testLogKeepsTheLinesSinceTheViewOpenedOldestFirst() {
        let start = Date(timeIntervalSince1970: 1_000)
        let entries = [
            DiagnosticsLogEntry(timestamp: start.addingTimeInterval(-5), category: .state, message: "before"),
            DiagnosticsLogEntry(timestamp: start.addingTimeInterval(1), category: .state, message: "Mesh cleanup: done"),
            DiagnosticsLogEntry(timestamp: start.addingTimeInterval(2), category: .error, message: "Photo model: stopped")
        ]
        let text = MeshTestRender.logText(entries, since: start)
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasSuffix("STATE: Mesh cleanup: done"))
        XCTAssertTrue(lines[1].hasSuffix("ERROR: Photo model: stopped"))
        XCTAssertEqual(MeshTestRender.logText(entries, since: start, maxLines: 1), lines[1])
    }

    func testLabelNamesTheBuildAndHoleFix() {
        XCTAssertEqual(MeshTestRender.label(build: "1.0 (20)", holeFix: .computerLike), "Build 1.0 (20), hole fix \(PhotoHoleFix.computerLike.title)")
        XCTAssertTrue(MeshTestRender.appBuild().hasSuffix(" · " + MeshTestRender.commit()))
        XCTAssertFalse(MeshTestRender.commit().isEmpty)
    }
}
