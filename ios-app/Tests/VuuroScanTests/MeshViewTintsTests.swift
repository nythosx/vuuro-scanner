import XCTest
import simd
@testable import VuuroScan

final class MeshViewTintsTests: XCTestCase {
    private func strip(columns: Int) -> (faces: [[Int]], slots: [Int]) {
        var faces: [[Int]] = []
        var slots: [Int] = []
        for column in 0..<columns {
            let a = column * 2, b = column * 2 + 1, c = column * 2 + 2, d = column * 2 + 3
            faces.append([a, c, b])
            faces.append([b, c, d])
            slots.append(column < columns / 2 ? 0 : 1)
            slots.append(column < columns / 2 ? 0 : 1)
        }
        return (faces, slots)
    }

    func testTheTargetIsTheMiddleColourOfThePhotosThatSeeTheSpot() throws {
        let grey = SIMD3<Float>(repeating: 0.4)
        let ratio = try XCTUnwrap(MeshViewTints.faceRatio(chosen: grey, candidates: [SIMD3(repeating: 0.2), SIMD3(repeating: 0.5), SIMD3(repeating: 0.8), nil], limit: log(1.6)))
        XCTAssertEqual(ratio.x, log(0.5) - log(0.4), accuracy: 1e-5)
        XCTAssertNil(MeshViewTints.faceRatio(chosen: SIMD3(repeating: 0.99), candidates: [grey], limit: log(1.6)))
        XCTAssertNil(MeshViewTints.faceRatio(chosen: grey, candidates: [SIMD3(repeating: 0.01), nil], limit: log(1.6)))
        let capped = try XCTUnwrap(MeshViewTints.faceRatio(chosen: SIMD3(repeating: 0.1), candidates: [SIMD3(repeating: 0.9)], limit: log(1.6)))
        XCTAssertEqual(capped.y, log(1.6), accuracy: 1e-5)
    }

    func testADarkerPhotoIsBroughtUpToTheOtherPhotosAndTheSeamMeets() {
        let (faces, slots) = strip(columns: 10)
        let graph = MeshViewTints.graph(faceCount: faces.count, slotSpan: 3, vertex: { faces[$0][$1] }, slot: { slots[$0] })
        let bright = SIMD3<Float>(repeating: 0.6)
        let dark = SIMD3<Float>(repeating: 0.45)
        let ratios = faces.indices.map { face -> SIMD3<Float>? in
            MeshViewTints.faceRatio(chosen: slots[face] == 0 ? bright : dark, candidates: [bright, bright, dark], limit: log(1.6))
        }
        let own = graph.nodeSlot.map { $0 == 0 ? Optional(bright) : Optional(dark) }
        let offsets = MeshViewTints.offsets(graph, faceRatio: ratios, own: own, level: own, limit: log(1.6))
        XCTAssertEqual(offsets.count, graph.nodeVertex.count)
        let darkMean = graph.nodeVertex.indices.filter { graph.nodeSlot[$0] == 1 }.map { offsets[$0].x }.reduce(0, +) / Float(graph.nodeSlot.filter { $0 == 1 }.count)
        XCTAssertGreaterThan(darkMean, 0.2)
        XCTAssertLessThanOrEqual(darkMean, log(1.6) + 1e-4)
        var groups: [Int: [Int]] = [:]
        for node in graph.nodeVertex.indices {
            groups[graph.nodeVertex[node], default: []].append(node)
        }
        for (_, nodes) in groups where nodes.count == 2 {
            let first = log(own[nodes[0]]!.x) + offsets[nodes[0]].x
            let second = log(own[nodes[1]]!.x) + offsets[nodes[1]].x
            XCTAssertEqual(first, second, accuracy: 0.02)
        }
    }

    func testFacesWithoutAPhotoGiveNoNodes() {
        let (faces, _) = strip(columns: 4)
        let graph = MeshViewTints.graph(faceCount: faces.count, slotSpan: 3, vertex: { faces[$0][$1] }, slot: { _ in nil })
        XCTAssertTrue(graph.nodeVertex.isEmpty)
        XCTAssertTrue(MeshViewTints.offsets(graph, faceRatio: [], own: [], level: [], limit: log(1.6)).isEmpty)
    }

    func testOnlyTheFullBuildLevelsColoursByAllPhotos() {
        XCTAssertTrue(MeshPhotoLoad.full.levelsByViews)
        XCTAssertFalse(MeshPhotoLoad.light.levelsByViews)
    }
}
