import XCTest
import CoreGraphics
@testable import VuuroScan

final class MeshPhotoAtlasTests: XCTestCase {
    private let strip: [UInt32] = [0, 1, 2, 1, 3, 2, 2, 3, 4, 3, 5, 4]

    func testNeighboursOnTheSamePhotoMakeOneChart() {
        let charts = MeshPhotoAtlas.charts(faceCount: 4, corner: { self.strip[$0 * 3 + $1] }, slots: [0, 0, 1, 1])
        XCTAssertEqual(charts.map { $0.sorted() }.sorted { $0[0] < $1[0] }, [[0, 1], [2, 3]])
    }

    func testFacesWithoutAPhotoAreNotInAChart() {
        let charts = MeshPhotoAtlas.charts(faceCount: 4, corner: { self.strip[$0 * 3 + $1] }, slots: [0, -1, 0, 0])
        XCTAssertEqual(charts.flatMap { $0 }.sorted(), [0, 2, 3])
        XCTAssertEqual(charts.count, 2)
    }

    func testChartRectCoversItsCornersWithPadding() {
        let uvs: [Float] = [0.25, 0.5, 0.5, 0.5, 0.25, 0.75]
        let rect = MeshPhotoAtlas.rect(slot: 3, faces: [0], uvs: uvs, width: 1000, height: 800)
        XCTAssertEqual(rect, MeshPhotoAtlas.Rect(slot: 3, x: 246, y: 396, width: 258, height: 208))
        let edge = MeshPhotoAtlas.rect(slot: 0, faces: [0], uvs: [0, 0, 1, 0, 0, 1], width: 100, height: 50)
        XCTAssertEqual(edge, MeshPhotoAtlas.Rect(slot: 0, x: 0, y: 0, width: 100, height: 50))
    }

    func testPackingKeepsPartsApartAndInsideThePage() {
        let rects = (0..<40).map { MeshPhotoAtlas.Rect(slot: $0 % 5, x: 0, y: 0, width: 300 + $0 * 7, height: 200 + $0 * 5) }
        guard let plan = MeshPhotoAtlas.plan(rects, pages: 4) else { return XCTFail("the parts should fit") }
        XCTAssertEqual(plan.placements.count, rects.count)
        let page = MeshPhotoAtlas.pageSize
        for (index, a) in plan.placements.enumerated() {
            XCTAssertLessThanOrEqual(a.x + a.width, page)
            XCTAssertLessThanOrEqual(a.y + a.height, plan.heights[a.page])
            for b in plan.placements[(index + 1)...] where a.page == b.page {
                let apart = a.x + a.width <= b.x || b.x + b.width <= a.x || a.y + a.height <= b.y || b.y + b.height <= a.y
                XCTAssertTrue(apart)
            }
        }
    }

    func testTooManyPartsShrinkInsteadOfFailing() {
        let rects = (0..<30).map { MeshPhotoAtlas.Rect(slot: $0, x: 0, y: 0, width: 1920, height: 1440) }
        guard let plan = MeshPhotoAtlas.plan(rects, pages: 2) else { return XCTFail("the parts should shrink to fit") }
        XCTAssertLessThan(plan.scale, 1)
        XCTAssertLessThanOrEqual(plan.pageCount, 2)
    }

    func testFarPhotoPartsKeepMoreDetailThanCloseOnesWhenThePagesAreFull() {
        let far = (0..<10).map { MeshPhotoAtlas.Rect(slot: $0, x: 0, y: 0, width: 600, height: 600, density: 500) }
        let close = (10..<20).map { MeshPhotoAtlas.Rect(slot: $0, x: 0, y: 0, width: 600, height: 600, density: 2500) }
        let rects = far + close
        guard let uniform = MeshPhotoAtlas.uniformPlan(rects, pages: 1) else { return XCTFail("the parts should shrink to fit") }
        guard let plan = MeshPhotoAtlas.plan(rects, pages: 1) else { return XCTFail("the parts should fit") }
        XCTAssertLessThan(uniform.scale, 1)
        XCTAssertEqual(plan.pageCount, 1)
        let farUniform = uniform.placements[0].width
        for index in far.indices {
            XCTAssertGreaterThan(plan.placements[index].width, farUniform)
        }
        for index in close.indices {
            XCTAssertLessThan(plan.placements[far.count + index].width, plan.placements[0].width)
            XCTAssertGreaterThan(Float(plan.placements[far.count + index].width) * 2500, Float(plan.placements[0].width) * 500 * 0.9)
        }
        for place in plan.placements {
            XCTAssertLessThanOrEqual(place.x + place.width, MeshPhotoAtlas.pageSize)
            XCTAssertLessThanOrEqual(place.y + place.height, MeshPhotoAtlas.pageSize)
        }
    }

    func testPartsWithoutDetailInfoShrinkTheSameAsBefore() {
        let rects = (0..<30).map { MeshPhotoAtlas.Rect(slot: $0, x: 0, y: 0, width: 1920, height: 1440) }
        XCTAssertEqual(MeshPhotoAtlas.plan(rects, pages: 2)?.scale, MeshPhotoAtlas.uniformPlan(rects, pages: 2)?.scale)
    }

    func testDetailIsPhotoPixelsPerMetre() {
        let rect = MeshPhotoAtlas.rect(slot: 0, faces: [0], uvs: [0, 0, 0.1, 0, 0, 0.1], width: 1000, height: 1000, worldArea: 0.005)
        XCTAssertEqual(rect.density, 1000, accuracy: 1)
    }

    func testShrunkPartsGrowBackUntilThePagesAreFull() {
        let rects = (0..<30).map { MeshPhotoAtlas.Rect(slot: $0, x: 0, y: 0, width: 1920, height: 1440) }
        guard let plan = MeshPhotoAtlas.plan(rects, pages: 2) else { return XCTFail("the parts should shrink to fit") }
        XCTAssertNil(MeshPhotoAtlas.pack(rects, scale: min(1, plan.scale * MeshPhotoAtlas.growStep), pages: 2))
        let quarters = (0..<8).map { MeshPhotoAtlas.Rect(slot: $0, x: 0, y: 0, width: 1024, height: 1024) }
        guard let full = MeshPhotoAtlas.plan(quarters, pages: 2) else { return XCTFail("eight quarter pages fit two pages") }
        XCTAssertEqual(full.scale, 1)
        XCTAssertEqual(full.pageCount, 2)
    }

    func testRemapPutsAPhotoPointOnItsPagePlace() {
        let rect = MeshPhotoAtlas.Rect(slot: 0, x: 100, y: 200, width: 400, height: 300)
        let place = MeshPhotoAtlas.Placement(page: 0, x: 1024, y: 512, width: 200, height: 150)
        let corner = MeshPhotoAtlas.remap(u: 0.1, v: 0.2, rect: rect, placement: place, width: 1000, height: 1000, pageHeight: 2048)
        XCTAssertEqual(corner.u, 1024.0 / 2048, accuracy: 1e-5)
        XCTAssertEqual(corner.v, 512.0 / 2048, accuracy: 1e-5)
        let far = MeshPhotoAtlas.remap(u: 0.5, v: 0.5, rect: rect, placement: place, width: 1000, height: 1000, pageHeight: 2048)
        XCTAssertEqual(far.u, 1224.0 / 2048, accuracy: 1e-5)
        XCTAssertEqual(far.v, 662.0 / 2048, accuracy: 1e-5)
    }

    func testDrawnPageShowsThePhotoWhereThePartWasPlaced() throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let photo = try XCTUnwrap(context.makeImage())
        let rect = MeshPhotoAtlas.Rect(slot: 0, x: 0, y: 0, width: 64, height: 64)
        let plan = MeshPhotoAtlas.Plan(rects: [rect], placements: [MeshPhotoAtlas.Placement(page: 0, x: 0, y: 0, width: 64, height: 64)], heights: [128], scale: 1)
        let result = MeshPhotoAtlas.draw(plan: plan, sizes: [(64, 64)], load: { _ in photo }, isCancelled: { false }, lowMemory: { false })
        let drawn = try result.get()
        XCTAssertEqual(drawn.pages.count, 1)
        XCTAssertEqual(drawn.photosDrawn, 1)
        let page = drawn.pages[0]
        XCTAssertEqual(page.width, MeshPhotoAtlas.pageSize)
        XCTAssertEqual(page.height, 128)
        let data = try XCTUnwrap(page.dataProvider?.data as Data?)
        let row = page.bytesPerRow
        XCTAssertGreaterThan(data[10 * row + 10 * 4], 200)
        XCTAssertLessThan(data[10 * row + 10 * 4 + 1], 40)
        XCTAssertLessThan(data[100 * row + 10 * 4], 200)
    }
}
