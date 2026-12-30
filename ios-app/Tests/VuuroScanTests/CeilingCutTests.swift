import XCTest
import simd
@testable import VuuroScan

final class CeilingCutTests: XCTestCase {
    private let slope: (Float) -> Float = { 2.0 + 0.3 * $0 }

    private struct Mesh {
        var world: [Float] = []
        var triangles: [UInt32] = []
        private var lookup: [SIMD3<Float>: UInt32] = [:]

        mutating func point(_ x: Float, _ y: Float, _ z: Float) -> UInt32 {
            let key = SIMD3<Float>(x, y, z)
            if let found = lookup[key] { return found }
            world += [x, y, z]
            let index = UInt32(world.count / 3 - 1)
            lookup[key] = index
            return index
        }

        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            let ia = point(a.x, a.y, a.z)
            let ib = point(b.x, b.y, b.z)
            let ic = point(c.x, c.y, c.z)
            let id = point(d.x, d.y, d.z)
            triangles += [ia, ib, id, ib, ic, id]
        }

        mutating func wall(columns: ClosedRange<Int>, z: Float, bottom: Float, top: (Int) -> Float) {
            for column in columns.lowerBound..<columns.upperBound {
                let x0 = Float(column) * 0.2
                let x1 = Float(column + 1) * 0.2
                for row in 0..<4 {
                    let y00 = bottom + (top(column) - bottom) * Float(row) / 4
                    let y10 = bottom + (top(column + 1) - bottom) * Float(row) / 4
                    let y01 = bottom + (top(column) - bottom) * Float(row + 1) / 4
                    let y11 = bottom + (top(column + 1) - bottom) * Float(row + 1) / 4
                    quad(SIMD3(x0, y00, z), SIMD3(x1, y10, z), SIMD3(x1, y11, z), SIMD3(x0, y01, z))
                }
            }
        }
    }

    private func slopedLevels(floor: Bool = false) throws -> CeilingLine.Levels {
        let points = stride(from: Float(0), through: 4, by: 0.05).flatMap { x in
            stride(from: Float(0), through: 4, by: 0.05).map { z in SIMD3<Float>(x, slope(x), z) }
        }
        return try XCTUnwrap(CeilingLine.levels(ceilingPoints: points, floorHeights: floor ? [Float](repeating: 0, count: 500) : []))
    }

    func testJunkWhereNoCeilingWasReadIsCutOnlyWellAboveTheHighestCeiling() throws {
        let levels = try slopedLevels()
        let roof = try XCTUnwrap(CeilingCut.roofTop(levels))
        XCTAssertEqual(roof, slope(4), accuracy: 0.1)
        var mesh = Mesh()
        mesh.quad(SIMD3(6, roof + 0.8, 1), SIMD3(6.4, roof + 0.8, 1), SIMD3(6.4, roof + 1.2, 1), SIMD3(6, roof + 1.2, 1))
        mesh.quad(SIMD3(7, roof - 0.2, 1), SIMD3(7.4, roof - 0.2, 1), SIMD3(7.4, roof + 0.3, 1), SIMD3(7, roof + 0.3, 1))
        XCTAssertNil(levels.height(x: 6.2, y: roof + 1, z: 1))
        let cut = CeilingCut.beyondCeiling(world: mesh.world, triangles: mesh.triangles, alive: [Bool](repeating: true, count: 4), levels: levels)
        XCTAssertEqual(cut, [true, true, false, false])
    }

    func testNoCeilingReadingAnywhereCutsNothing() {
        let levels = CeilingLine.Levels(floors: [], fields: [nil])
        var mesh = Mesh()
        mesh.quad(SIMD3(0, 9, 0), SIMD3(1, 9, 0), SIMD3(1, 10, 0), SIMD3(0, 10, 0))
        XCTAssertNil(CeilingCut.roofTop(levels))
        XCTAssertEqual(CeilingCut.beyondCeiling(world: mesh.world, triangles: mesh.triangles, alive: [true, true], levels: levels), [false, false])
    }

    func testStripAboveASlopedCeilingIsCutAndTheWallStays() throws {
        let levels = try slopedLevels()
        var mesh = Mesh()
        mesh.wall(columns: 5...15, z: 2, bottom: 0) { self.slope(Float($0) * 0.2) - 0.1 }
        let wallFaces = mesh.triangles.count / 3
        var strip = Mesh()
        for column in 7..<10 {
            let x0 = Float(column) * 0.2
            let x1 = Float(column + 1) * 0.2
            strip.quad(SIMD3(x0, slope(x0) + 0.1, 2.1), SIMD3(x1, slope(x1) + 0.1, 2.1), SIMD3(x1, slope(x1) + 0.4, 2.1), SIMD3(x0, slope(x0) + 0.4, 2.1))
        }
        let offset = UInt32(mesh.world.count / 3)
        mesh.world += strip.world
        mesh.triangles += strip.triangles.map { $0 + offset }
        let count = mesh.triangles.count / 3
        let cut = CeilingCut.aboveCeiling(world: mesh.world, triangles: mesh.triangles, alive: [Bool](repeating: true, count: count), levels: levels)
        XCTAssertEqual(cut[0..<wallFaces].filter { $0 }.count, 0)
        XCTAssertEqual(cut[wallFaces...].filter { $0 }.count, count - wallFaces)
    }

    func testFlatPieceJustUnderTheCeilingIsCutButTheFloorStays() throws {
        let levels = try slopedLevels()
        var mesh = Mesh()
        let y = slope(2) - 0.08
        mesh.quad(SIMD3(1.9, y, 1.9), SIMD3(2.1, y, 1.9), SIMD3(2.1, y, 2.1), SIMD3(1.9, y, 2.1))
        mesh.quad(SIMD3(1, 0, 1), SIMD3(3, 0, 1), SIMD3(3, 0, 3), SIMD3(1, 0, 3))
        let cut = CeilingCut.aboveCeiling(world: mesh.world, triangles: mesh.triangles, alive: [true, true, true, true], levels: levels)
        XCTAssertEqual(cut, [true, true, false, false])
    }

    func testViewerHidesFlatPiecesNearTheCeilingAndWallPiecesOnlyAboveIt() throws {
        let levels = try slopedLevels()
        let top = slope(2)
        let flatNear = [SIMD3<Float>(1.9, top - 0.2, 1.9), SIMD3<Float>(2.1, top - 0.2, 1.9), SIMD3<Float>(2.1, top - 0.2, 2.1)]
        XCTAssertTrue(FacingWallHide.isCeilingZone(flatNear, levels))
        let flatLower = flatNear.map { $0 - SIMD3<Float>(0, 0.6, 0) }
        XCTAssertTrue(FacingWallHide.isCeilingZone(flatLower, levels))
        let flatFar = flatNear.map { $0 - SIMD3<Float>(0, 1.0, 0) }
        XCTAssertFalse(FacingWallHide.isCeilingZone(flatFar, levels))
        let wallNear = [SIMD3<Float>(1.9, top - 0.4, 2), SIMD3<Float>(2.1, top - 0.4, 2), SIMD3<Float>(2.1, top - 0.1, 2)]
        XCTAssertFalse(FacingWallHide.isCeilingZone(wallNear, levels))
        let wallAbove = [SIMD3<Float>(1.9, top + 0.3, 2), SIMD3<Float>(2.1, top + 0.3, 2), SIMD3<Float>(2.1, top + 0.6, 2)]
        XCTAssertTrue(FacingWallHide.isCeilingZone(wallAbove, levels))
        let wallTop = [SIMD3<Float>(1.98, top - 0.03, 2), SIMD3<Float>(2.02, top - 0.03, 2), SIMD3<Float>(2.0, top + 0.045, 2)]
        XCTAssertTrue(FacingWallHide.isCeilingZone(wallTop, levels))
        let wallBelowTop = [SIMD3<Float>(1.98, top - 0.12, 2), SIMD3<Float>(2.02, top - 0.12, 2), SIMD3<Float>(2.0, top - 0.03, 2)]
        XCTAssertTrue(FacingWallHide.isCeilingZone(wallBelowTop, levels))
    }

    func testWallFaceThatOnlyReachesPastTheCeilingIsKept() throws {
        let levels = try slopedLevels()
        var mesh = Mesh()
        mesh.quad(SIMD3(1.9, slope(1.9) - 0.3, 2), SIMD3(2.1, slope(2.1) - 0.3, 2), SIMD3(2.1, slope(2.1) + 0.3, 2), SIMD3(1.9, slope(1.9) + 0.3, 2))
        let cut = CeilingCut.aboveCeiling(world: mesh.world, triangles: mesh.triangles, alive: [true, true], levels: levels)
        XCTAssertEqual(cut, [false, false])
    }

    func testJaggedCutEdgeIsSmoothedAndTheFloorEdgeStays() throws {
        let levels = try slopedLevels(floor: true)
        var mesh = Mesh()
        mesh.wall(columns: 0...20, z: 2, bottom: 0) { $0 % 2 == 0 ? 2.3 : 2.5 }
        let before = mesh.world
        let alive = [Bool](repeating: true, count: mesh.triangles.count / 3)
        let moved = CeilingCut.smoothBorder(world: &mesh.world, triangles: mesh.triangles, alive: alive, levels: levels)
        XCTAssertGreaterThan(moved, 0)
        var top: [(x: Float, before: Float, after: Float)] = []
        for vertex in 0..<(before.count / 3) {
            let old = SIMD3<Float>(before[vertex * 3], before[vertex * 3 + 1], before[vertex * 3 + 2])
            let new = SIMD3<Float>(mesh.world[vertex * 3], mesh.world[vertex * 3 + 1], mesh.world[vertex * 3 + 2])
            XCTAssertLessThanOrEqual(simd_length(new - old), CeilingCut.maxMoveM + 1e-4)
            if old.y < 0.01 {
                XCTAssertEqual(simd_length(new - old), 0, accuracy: 1e-6)
            }
            if old.y > 2.2 {
                top.append((old.x, old.y, new.y))
            }
        }
        top.sort { $0.x < $1.x }
        func zigzag(_ values: [Float]) -> Float {
            var worst: Float = 0
            for index in 1..<(values.count - 1) where top[index].x > 0.6 && top[index].x < 3.4 {
                worst = max(worst, abs(values[index] - (values[index - 1] + values[index + 1]) / 2))
            }
            return worst
        }
        let jaggedBefore = zigzag(top.map { $0.before })
        let jaggedAfter = zigzag(top.map { $0.after })
        XCTAssertEqual(jaggedBefore, 0.2, accuracy: 1e-4)
        XCTAssertLessThan(jaggedAfter, jaggedBefore / 4)
    }

    func testWebFileLeavesOutAStripAboveTheCeilingButKeepsTheCeilingSurface() throws {
        var groups: [(UInt8, [Float])] = []
        var ceiling: [Float] = []
        for i in 0..<40 {
            for j in 0..<40 {
                let x0 = Float(i) * 0.1, x1 = Float(i + 1) * 0.1, z0 = Float(j) * 0.1, z1 = Float(j + 1) * 0.1
                ceiling += [x0, 2.4, z0, x1, 2.4, z0, x0, 2.4, z1, x1, 2.4, z0, x1, 2.4, z1, x0, 2.4, z1]
            }
        }
        groups.append((3, ceiling))
        var wall: [Float] = []
        var strip: [Float] = []
        for column in 0..<20 {
            let x0 = Float(column) * 0.2, x1 = Float(column + 1) * 0.2
            for row in 0..<12 {
                let y0 = Float(row) * 0.2, y1 = Float(row + 1) * 0.2
                wall += [x0, y0, 2, x1, y0, 2, x0, y1, 2, x1, y0, 2, x1, y1, 2, x0, y1, 2]
            }
            strip += [x0, 2.6, 2.1, x1, 2.6, 2.1, x0, 2.9, 2.1, x1, 2.6, 2.1, x1, 2.9, 2.1, x0, 2.9, 2.1]
        }
        groups.append((1, wall))
        groups.append((1, strip))
        var positions: [Float] = []
        var list: [MeshPhotoTexturer.Group] = []
        for (classId, soup) in groups {
            list.append(MeshPhotoTexturer.Group(slot: -1, classId: classId, start: positions.count / 3, count: soup.count / 3))
            positions += soup
        }
        let count = positions.count / 3
        let output = MeshPhotoTexturer.PartOutput(
            positions: positions.withUnsafeBufferPointer { Data(buffer: $0) },
            uvs: [Float](repeating: 0.5, count: count * 2).withUnsafeBufferPointer { Data(buffer: $0) },
            colors: Data(),
            vertexCount: count,
            groups: list
        )
        let part = LidarModelGlb.Part(output: output, transform: matrix_identity_float4x4)
        let cleaned = try XCTUnwrap(LidarModelGlb.cleanup([part]))
        XCTAssertEqual(cleaned.cut.facesCut, strip.count / 9)
        let plain = try LidarModelGlb.encode(parts: [part], images: []).get()
        let clean = try LidarModelGlb.encode(parts: [part], images: [], removeFragments: true).get()
        XCTAssertGreaterThanOrEqual(plain.triangles - clean.triangles, strip.count / 9)
        XCTAssertGreaterThan(clean.triangles, plain.triangles - strip.count / 9 - 20)
    }
}
