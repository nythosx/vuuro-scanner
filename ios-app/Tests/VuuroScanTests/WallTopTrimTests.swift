import XCTest
import simd
@testable import VuuroScan

final class WallTopTrimTests: XCTestCase {
    private func data(_ values: [Float]) -> Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private func sheet(x: ClosedRange<Float>, z: ClosedRange<Float>, step: Float, height: (Float) -> Float) -> [Float] {
        var soup: [Float] = []
        let columns = Int(((x.upperBound - x.lowerBound) / step).rounded())
        let rows = Int(((z.upperBound - z.lowerBound) / step).rounded())
        for i in 0..<columns {
            for j in 0..<rows {
                let x0 = x.lowerBound + Float(i) * step
                let x1 = x.lowerBound + Float(i + 1) * step
                let z0 = z.lowerBound + Float(j) * step
                let z1 = z.lowerBound + Float(j + 1) * step
                soup += [x0, height(x0), z0, x1, height(x1), z0, x0, height(x0), z1]
                soup += [x1, height(x1), z0, x1, height(x1), z1, x0, height(x0), z1]
            }
        }
        return soup
    }

    private func wall(columns: ClosedRange<Int>, bottom: Float, top: (Float) -> Float, z: Float = 2) -> [Float] {
        var soup: [Float] = []
        func x(_ column: Int) -> Float { Float(column) * 0.2 }
        func y(_ at: Float, _ row: Int) -> Float { bottom + (top(at) - bottom) * Float(row) / 4 }
        for column in columns.lowerBound..<columns.upperBound {
            let x0 = x(column)
            let x1 = x(column + 1)
            for row in 0..<4 {
                soup += [x0, y(x0, row), z, x1, y(x1, row), z, x0, y(x0, row + 1), z]
                soup += [x1, y(x1, row), z, x1, y(x1, row + 1), z, x0, y(x0, row + 1), z]
            }
        }
        return soup
    }

    private func part(_ groups: [(classId: UInt8, slot: Int, soup: [Float])]) -> LidarModelGlb.Part {
        var positions: [Float] = []
        var list: [MeshPhotoTexturer.Group] = []
        for group in groups {
            let start = positions.count / 3
            positions += group.soup
            list.append(MeshPhotoTexturer.Group(slot: group.slot, classId: group.classId, start: start, count: group.soup.count / 3))
        }
        let count = positions.count / 3
        let output = MeshPhotoTexturer.PartOutput(
            positions: data(positions),
            uvs: data([Float](repeating: 0.5, count: count * 2)),
            colors: Data(),
            vertexCount: count,
            groups: list
        )
        return LidarModelGlb.Part(output: output, transform: matrix_identity_float4x4)
    }

    private func heights(_ part: LidarModelGlb.Part, group: Int) throws -> [(x: Float, before: Float, after: Float)] {
        let trimmed = try XCTUnwrap(LidarModelGlb.trimmedHeights([part]))
        let positions = part.output.positions.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let entry = part.output.groups[group]
        return (entry.start..<(entry.start + entry.count)).map { vertex in
            (positions[vertex * 3], positions[vertex * 3 + 1], trimmed.heights[0][vertex])
        }
    }

    func testSeamBetweenTwoPhotoGroupsIsNotPulledUpToTheCeiling() throws {
        let ceiling = sheet(x: 0...4, z: 0...4, step: 0.1) { _ in 2.4 }
        let left = wall(columns: 5...10, bottom: 1.6, top: { _ in 2.4 })
        let right = wall(columns: 10...15, bottom: 1.6, top: { _ in 2.4 })
        let model = part([(3, 0, ceiling), (4, 1, left), (4, 2, right)])
        let seam = try heights(model, group: 1).filter { abs($0.x - 2) < 1e-4 && abs($0.before - 2.2) < 1e-4 }
        XCTAssertFalse(seam.isEmpty)
        for vertex in seam {
            XCTAssertEqual(vertex.after, 2.2, accuracy: 1e-4)
        }
        let field = try XCTUnwrap(CeilingLine.field(ceilingPoints: stride(from: 0, to: ceiling.count, by: 3).map { SIMD3<Float>(ceiling[$0], ceiling[$0 + 1], ceiling[$0 + 2]) }))
        var alone = left
        _ = CeilingLine.trim(world: &alone, indices: (0..<UInt32(left.count / 3)).map { $0 }, field: field)
        let pulled = (0..<(left.count / 3)).filter { abs(left[$0 * 3] - 2) < 1e-4 && abs(left[$0 * 3 + 1] - 2.2) < 1e-4 }
        XCTAssertFalse(pulled.isEmpty)
        for vertex in pulled {
            XCTAssertEqual(alone[vertex * 3 + 1], 2.4, accuracy: 1e-4)
        }
    }

    func testOpenWallTopUnderTheCeilingIsStillRaisedOnTheWholeMesh() throws {
        let ceiling = sheet(x: 0...4, z: 0...4, step: 0.1) { _ in 2.4 }
        let left = wall(columns: 5...10, bottom: 0, top: { _ in 2.2 })
        let right = wall(columns: 10...15, bottom: 0, top: { _ in 2.2 })
        let model = part([(3, 0, ceiling), (4, 1, left), (4, 2, right)])
        let top = try heights(model, group: 2).filter { abs($0.before - 2.2) < 1e-4 }
        XCTAssertFalse(top.isEmpty)
        for vertex in top {
            XCTAssertEqual(vertex.after, 2.4, accuracy: 1e-3)
        }
    }

    func testWallUnderASlopedCeilingFollowsTheSlope() throws {
        let slope: (Float) -> Float = { 2.0 + 0.3 * $0 }
        let ceiling = sheet(x: 0...4, z: 0...4, step: 0.05, height: slope)
        let side = wall(columns: 5...15, bottom: 0, top: { slope($0) - 0.15 })
        let model = part([(3, 0, ceiling), (4, 1, side)])
        let top = try heights(model, group: 1).filter { abs($0.before - (slope($0.x) - 0.15)) < 1e-4 }
        XCTAssertFalse(top.isEmpty)
        for vertex in top {
            XCTAssertEqual(vertex.after, slope(vertex.x), accuracy: 0.05)
            XCTAssertGreaterThan(vertex.after, vertex.before)
        }
        let middle = try heights(model, group: 1).filter { $0.before < 1.5 }
        for vertex in middle {
            XCTAssertEqual(vertex.after, vertex.before, accuracy: 1e-5)
        }
    }

    func testStrayAboveASlopedCeilingIsMovedDownToTheSlope() throws {
        let slope: (Float) -> Float = { 2.0 + 0.3 * $0 }
        let points = stride(from: Float(0), through: 4, by: 0.05).flatMap { x in
            stride(from: Float(0), through: 4, by: 0.05).map { z in SIMD3<Float>(x, slope(x), z) }
        }
        let levels = try XCTUnwrap(CeilingLine.levels(ceilingPoints: points, floorHeights: []))
        var world: [Float] = [2.0, slope(2.0) + 0.4, 2, 2.2, 1.0, 2, 2.0, 1.0, 2.2]
        let report = CeilingLine.trim(world: &world, indices: [0, 1, 2], levels: levels)
        XCTAssertEqual(world[1], slope(2.0), accuracy: 0.05)
        XCTAssertEqual(report.straysMoved, 1)
    }

    func testStoreysAreFoundFromTheFloorHeights() {
        var heights = [Float](repeating: 0, count: 2000) + [Float](repeating: 2.8, count: 1500)
        heights += stride(from: Float(0.2), to: 2.7, by: 0.18).map { $0 }
        heights += [0.02, -0.01, 2.81]
        let floors = CeilingLine.storeyFloors(floorHeights: heights)
        XCTAssertEqual(floors.count, 2)
        XCTAssertEqual(floors[0], 0, accuracy: 1e-4)
        XCTAssertEqual(floors[1], 2.8, accuracy: 1e-4)
    }

    func testStaircaseOnASmallFootprintStaysOneStorey() {
        let room = sheet(x: 0...5, z: 0...4, step: 0.1) { _ in 0 }
        var heights = stride(from: 1, to: room.count, by: 3).map { room[$0] }
        for step in 1...13 {
            let tread = sheet(x: 0...1, z: 0...0.25, step: 0.05) { _ in Float(step) * 0.2 }
            heights += stride(from: 1, to: tread.count, by: 3).map { tread[$0] }
        }
        let floors = CeilingLine.storeyFloors(floorHeights: heights)
        XCTAssertEqual(floors.count, 1)
        XCTAssertEqual(floors.first ?? -1, 0, accuracy: 1e-4)
    }

    func testSecondFloorDoesNotCollapseOntoTheLowerCeiling() throws {
        let lowerCeiling = sheet(x: 0...4, z: 0...4, step: 0.1) { _ in 2.5 }
        let upperCeiling = sheet(x: 0...4, z: 0...4, step: 0.1) { _ in 5.3 }
        let lowerFloor = sheet(x: 0...4, z: 0...4, step: 0.1) { _ in 0 }
        let upperFloor = sheet(x: 0...4, z: 0...4, step: 0.1) { _ in 2.8 }
        let lowerWall = wall(columns: 5...15, bottom: 0, top: { _ in 2.3 })
        let upperWall = wall(columns: 5...15, bottom: 2.8, top: { _ in 5.1 }, z: 2.5)
        let model = part([(3, 0, lowerCeiling), (3, 0, upperCeiling), (2, 0, lowerFloor), (2, 0, upperFloor), (4, 1, lowerWall), (4, 1, upperWall)])
        let upper = try heights(model, group: 5)
        for vertex in upper {
            XCTAssertGreaterThanOrEqual(vertex.after, 2.8 - 1e-4)
        }
        for vertex in upper where abs(vertex.before - 5.1) < 1e-4 {
            XCTAssertEqual(vertex.after, 5.3, accuracy: 1e-3)
        }
        for vertex in upper where vertex.before < 4.9 {
            XCTAssertEqual(vertex.after, vertex.before, accuracy: 1e-5)
        }
        let lower = try heights(model, group: 4)
        for vertex in lower where abs(vertex.before - 2.3) < 1e-4 {
            XCTAssertEqual(vertex.after, 2.5, accuracy: 1e-3)
        }
        let floor = try heights(model, group: 3)
        for vertex in floor {
            XCTAssertEqual(vertex.after, 2.8, accuracy: 1e-5)
        }
    }

    func testOneStoreyKeepsTheSingleCeiling() throws {
        let points = stride(from: Float(0), through: 4, by: 0.05).flatMap { x in
            stride(from: Float(0), through: 4, by: 0.05).map { z in SIMD3<Float>(x, 2.4, z) }
        }
        let levels = try XCTUnwrap(CeilingLine.levels(ceilingPoints: points, floorHeights: [Float](repeating: 0, count: 500)))
        XCTAssertEqual(levels.fields.count, 1)
        XCTAssertEqual(try XCTUnwrap(levels.height(x: 2, y: 2.0, z: 2)), 2.4, accuracy: 1e-4)
    }
}
