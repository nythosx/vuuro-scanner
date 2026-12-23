import CoreGraphics
import SceneKit
import XCTest
import simd
@testable import VuuroScan

final class MeshPhotoBoostTests: XCTestCase {
    private func greyPage(_ level: UInt8, size: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let value = CGFloat(level) / 255
        context.setFillColor(red: value, green: value, blue: value, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return context.makeImage()!
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        return bytes[y * context.bytesPerRow + x * 4]
    }

    private func square(_ boost: Float, from low: Float = 0, to high: Float = 1) -> [MeshPhotoBoost.Triangle] {
        let value = SIMD3<Float>(repeating: boost)
        return [
            MeshPhotoBoost.Triangle(a: SIMD2(low, low), b: SIMD2(high, low), c: SIMD2(high, high), boostA: value, boostB: value, boostC: value),
            MeshPhotoBoost.Triangle(a: SIMD2(low, low), b: SIMD2(high, high), c: SIMD2(low, high), boostA: value, boostB: value, boostC: value)
        ]
    }

    func testOnlyTheHeldBackPartOfTheWantedTintBecomesABoost() {
        let wanted: [[SIMD3<Float>]] = [[
            SIMD3(1.5, 1.5, 1.5), SIMD3(1.2, 1.2, 1.2), SIMD3(0.8, 0.8, 0.8),
            SIMD3(3, 3, 3), SIMD3(1, 1, 1), SIMD3(1, 1, 1)
        ]]
        let boosts = MeshPhotoBoost.localBoost(wanted: wanted, slots: [[0, -1]], lift: [1.2], cap: 1.8)
        XCTAssertEqual(boosts[0][0].x, 1.25, accuracy: 0.001)
        XCTAssertEqual(boosts[0][1].x, 1, accuracy: 0.001)
        XCTAssertEqual(boosts[0][2].x, 1, accuracy: 0.001)
        XCTAssertEqual(boosts[0][3].x, 1, accuracy: 0.001)
        XCTAssertTrue(MeshPhotoBoost.needsBoost(boosts[0]))
        let capped = MeshPhotoBoost.localBoost(wanted: [[SIMD3(4, 4, 4), SIMD3(1, 1, 1), SIMD3(1, 1, 1)]], slots: [[0]], lift: [1], cap: 1.8)
        XCTAssertEqual(capped[0][0].x, 1.8, accuracy: 0.001)
    }

    func testSoftClipKeepsMidtonesAndNeverPassesWhite() {
        XCTAssertEqual(MeshPhotoBoost.softClip(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(MeshPhotoBoost.softClip(MeshPhotoBoost.knee), MeshPhotoBoost.knee, accuracy: 0.0001)
        XCTAssertLessThan(MeshPhotoBoost.softClip(1.6), 1)
        XCTAssertGreaterThan(MeshPhotoBoost.softClip(1.6), MeshPhotoBoost.softClip(1.0))
    }

    func testShadeNeverDarkensAndLeavesUnboostedPixelsAlone() {
        XCTAssertEqual(MeshPhotoBoost.shade(250, gain: 1.02), 250)
        XCTAssertEqual(MeshPhotoBoost.shade(100, gain: 1), 100)
        XCTAssertEqual(MeshPhotoBoost.shade(100, gain: 1.5), 150)
        XCTAssertGreaterThanOrEqual(MeshPhotoBoost.shade(240, gain: 1.8), 240)
        XCTAssertLessThanOrEqual(MeshPhotoBoost.shade(255, gain: 9), 255)
    }

    func testSharedEdgeIsBrightenedOnceAndTheEdgeGrowsOnlyAFewPixels() {
        let page = greyPage(100, size: 64)
        let changed = MeshPhotoBoost.apply(to: page, triangles: square(1.5, from: 0.25, to: 0.75))!
        XCTAssertLessThanOrEqual(abs(Int(pixel(changed, x: 32, y: 32)) - 150), 2)
        XCTAssertLessThanOrEqual(abs(Int(pixel(changed, x: 20, y: 20)) - 150), 2)
        XCTAssertLessThanOrEqual(abs(Int(pixel(changed, x: 15, y: 32)) - 150), 2)
        XCTAssertEqual(Int(pixel(changed, x: 10, y: 32)), 100)
    }

    func testNearestPointOutsideATriangleUsesItsEdge() {
        let hit = MeshPhotoBoost.nearest(SIMD2(5, -1), SIMD2(0, 0), SIMD2(10, 0), SIMD2(0, 10))
        XCTAssertEqual(hit.distance, 1, accuracy: 0.001)
        XCTAssertEqual(hit.weights.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(hit.weights.y, 0.5, accuracy: 0.001)
        XCTAssertNotNil(MeshPhotoBoost.inside(SIMD2(1, 1), SIMD2(0, 0), SIMD2(10, 0), SIMD2(0, 10)))
        XCTAssertNil(MeshPhotoBoost.inside(SIMD2(9, 9), SIMD2(0, 0), SIMD2(10, 0), SIMD2(0, 10)))
    }

    func testPacingRestsLongerWhenThePhoneIsHotter() {
        XCTAssertEqual(MeshPhotoPacing.pause(for: .nominal), 0)
        XCTAssertLessThan(MeshPhotoPacing.pause(for: .fair), MeshPhotoPacing.pause(for: .serious))
        XCTAssertLessThan(MeshPhotoPacing.pause(for: .serious), MeshPhotoPacing.pause(for: .critical))
        XCTAssertEqual(MeshPhotoPacing.rest(isCancelled: { false }, thermal: { .nominal }), 0)
        XCTAssertEqual(MeshPhotoPacing.rest(isCancelled: { true }, thermal: { .critical }), 0)
    }

    func testAHotPhoneWaitsUntilItCoolsAndThenGoesOn() {
        var states: [ProcessInfo.ThermalState] = [.critical, .critical, .critical, .fair, .fair]
        var slept: [TimeInterval] = []
        let monitor = MeshPhotoTexturer.Monitor()
        let rested = MeshPhotoPacing.rest(isCancelled: { false }, thermal: { states.count > 1 ? states.removeFirst() : states[0] }, monitor: monitor, sleep: { slept.append($0) })
        XCTAssertEqual(slept, [MeshPhotoPacing.coolCheckSeconds, MeshPhotoPacing.coolCheckSeconds, MeshPhotoPacing.pause(for: .fair)])
        XCTAssertEqual(rested, MeshPhotoPacing.pause(for: .fair))
        XCTAssertEqual(monitor.coolWaits, 1)
        XCTAssertNil(monitor.coolingFor)
    }

    func testBackStopsTheCoolDownWait() {
        var checks = 0
        let monitor = MeshPhotoTexturer.Monitor()
        let rested = MeshPhotoPacing.rest(isCancelled: { checks += 1; return checks > 2 }, thermal: { .critical }, monitor: monitor, sleep: { _ in })
        XCTAssertEqual(rested, 0)
        XCTAssertEqual(monitor.coolWaits, 1)
        XCTAssertNil(monitor.coolingFor)
    }

    func testABigRenderIsPacedFromTheStart() {
        XCTAssertTrue(MeshPhotoPacing.isBig(faces: MeshPhotoPacing.bigFaces + 1, photos: 10))
        XCTAssertTrue(MeshPhotoPacing.isBig(faces: 10, photos: MeshPhotoPacing.bigPhotos + 1))
        XCTAssertFalse(MeshPhotoPacing.isBig(faces: 10, photos: 10))
        XCTAssertGreaterThan(MeshPhotoPacing.pause(for: .nominal, big: true), 0)
        XCTAssertEqual(MeshPhotoPacing.pause(for: .nominal, big: false), 0)
        XCTAssertEqual(MeshPhotoPacing.pause(for: .serious, big: true), MeshPhotoPacing.pause(for: .serious) * MeshPhotoPacing.bigScale)
        XCTAssertTrue(MeshViewer.coolingText(75).contains("1:15"))
    }

    func testPageIsBrightenedOnlyWhereAsked() {
        let page = greyPage(100, size: 64)
        let changed = MeshPhotoBoost.apply(to: page, triangles: square(1.5, from: 0, to: 0.5))!
        XCTAssertLessThanOrEqual(abs(Int(pixel(changed, x: 8, y: 8)) - 150), 2)
        XCTAssertLessThanOrEqual(abs(Int(pixel(changed, x: 60, y: 60)) - 100), 1)
    }

    func testContextBrightenedInPlaceAndOtherFormatsRefused() {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 100.0 / 255, green: 100.0 / 255, blue: 100.0 / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        XCTAssertTrue(MeshPhotoBoost.apply(context: context, triangles: square(1.2)))
        let bytes = context.data!.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * 16)
        XCTAssertLessThanOrEqual(abs(Int(bytes[8 * context.bytesPerRow + 8 * 4]) - 120), 1)
        let wide = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 16, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        XCTAssertFalse(MeshPhotoBoost.apply(context: wide, triangles: square(1.2)))
    }

    func testAtlasDrawHandsEachPageToFinishBeforeItBecomesAnImage() {
        let plan = MeshPhotoAtlas.Plan(rects: [MeshPhotoAtlas.Rect(slot: 0, x: 0, y: 0, width: 8, height: 8)], placements: [MeshPhotoAtlas.Placement(page: 0, x: 0, y: 0, width: 8, height: 8)], heights: [16], scale: 1)
        let photo = greyPage(100, size: 8)
        var finished: [Int] = []
        let result = MeshPhotoAtlas.draw(plan: plan, sizes: [(8, 8)], load: { _ in photo }, isCancelled: { false }, lowMemory: { false }, finish: { page, context in
            finished.append(page)
            XCTAssertTrue(MeshPhotoBoost.apply(context: context, triangles: self.square(1.5, from: 0, to: 0.25)))
        })
        guard case .success(let value) = result else { return XCTFail("draw failed") }
        XCTAssertEqual(finished, [0])
        XCTAssertGreaterThan(Int(pixel(value.pages[0], x: 2, y: 2)), 130)
    }

    func testPhotoMaterialShowsOnlyTheInsideOfAWall() {
        let material = MeshSceneBuilder.photoMaterial(classId: 1, image: nil)
        XCTAssertFalse(material.isDoubleSided)
        XCTAssertEqual(material.cullMode, .back)
    }

    func testPhotoHeatHintSaysWhenThePhoneIsAlreadyWarm() {
        XCTAssertTrue(MeshViewer.photoHeatHint(.fair).contains("already warm"))
        XCTAssertFalse(MeshViewer.photoHeatHint(.nominal).contains("already warm"))
        XCTAssertTrue(MeshViewer.photoHeatHint(.nominal).contains("warms it up"))
    }

    func testAHotPhoneBuildsALightPhotoModelInsteadOfRefusing() {
        XCTAssertEqual(MeshPhotoLoad.forHeat(.nominal), .full)
        XCTAssertEqual(MeshPhotoLoad.forHeat(.fair), .full)
        XCTAssertEqual(MeshPhotoLoad.forHeat(.serious), .light)
        XCTAssertEqual(MeshPhotoLoad.forHeat(.critical), .full)
        XCTAssertNil(MeshPhotoLoad.blocks(.hot, thermal: .serious))
        XCTAssertEqual(MeshPhotoLoad.blocks(.hot, thermal: .critical), .hot)
        XCTAssertEqual(MeshPhotoLoad.blocks(.lowMemory(megabytes: 300), thermal: .serious), .lowMemory(megabytes: 300))
        XCTAssertNil(MeshPhotoLoad.blocks(nil, thermal: .nominal))
        XCTAssertLessThan(MeshPhotoLoad.light.photos, MeshPhotoLoad.full.photos)
        XCTAssertLessThan(MeshPhotoLoad.light.candidates, MeshPhotoLoad.full.candidates)
        XCTAssertEqual(MeshPhotoLoad.full.photos, MeshPhotoTexturer.maxTextures)
        XCTAssertTrue(MeshViewer.photoHeatHint(.serious, load: .light).contains("fewer photos"))
    }

    func testTheThreeDViewDrawsLessOnAHotPhone() {
        XCTAssertEqual(MeshViewHeat.fps(.nominal), 60)
        XCTAssertEqual(MeshViewHeat.fps(.serious), 30)
        XCTAssertEqual(MeshViewHeat.antialiasing(.fair), .multisampling4X)
        XCTAssertEqual(MeshViewHeat.antialiasing(.critical), .multisampling2X)
    }
}
