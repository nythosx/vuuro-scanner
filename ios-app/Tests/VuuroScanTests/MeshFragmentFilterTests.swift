import XCTest
import simd
@testable import VuuroScan

final class MeshFragmentFilterTests: XCTestCase {
    private struct Mesh {
        var world: [Float] = []
        var triangles: [UInt32] = []

        mutating func point(_ x: Float, _ y: Float, _ z: Float) -> UInt32 {
            world += [x, y, z]
            return UInt32(world.count / 3 - 1)
        }

        mutating func sheet(columns: Int, rows: Int, step: Float, y: Float = 0) -> [[UInt32]] {
            var grid: [[UInt32]] = []
            for i in 0...columns {
                grid.append((0...rows).map { j in point(Float(i) * step, y, Float(j) * step) })
            }
            for i in 0..<columns {
                for j in 0..<rows {
                    triangles += [grid[i][j], grid[i + 1][j], grid[i][j + 1]]
                    triangles += [grid[i + 1][j], grid[i + 1][j + 1], grid[i][j + 1]]
                }
            }
            return grid
        }
    }

    func testSmallFloatingPieceIsLeftOutAndTheRoomStays() {
        var mesh = Mesh()
        _ = mesh.sheet(columns: 10, rows: 10, step: 0.2)
        let roomFaces = mesh.triangles.count / 3
        let a = mesh.point(5, 1, 5)
        let b = mesh.point(5.3, 1, 5)
        let c = mesh.point(5, 1, 5.3)
        let d = mesh.point(5.3, 1, 5.3)
        mesh.triangles += [a, b, c, b, d, c]
        let result = MeshFragmentFilter.keep(world: mesh.world, triangles: mesh.triangles)
        XCTAssertFalse(result.keep[roomFaces])
        XCTAssertFalse(result.keep[roomFaces + 1])
        XCTAssertGreaterThan(result.keep[0..<roomFaces].filter { $0 }.count, roomFaces * 9 / 10)
        XCTAssertGreaterThanOrEqual(result.report.fragmentFaces, 2)
    }

    func testThinSpurHangingOffTheMeshIsLeftOut() {
        var mesh = Mesh()
        let grid = mesh.sheet(columns: 10, rows: 10, step: 0.2)
        let roomFaces = mesh.triangles.count / 3
        var left = grid[5][10]
        var right = grid[6][10]
        for step in 1...4 {
            let tip = mesh.point(1.1, 0, 2 + Float(step) * 0.2)
            mesh.triangles += [left, right, tip]
            left = right
            right = tip
        }
        let result = MeshFragmentFilter.keep(world: mesh.world, triangles: mesh.triangles)
        for face in roomFaces..<(roomFaces + 4) {
            XCTAssertFalse(result.keep[face], "spur face \(face - roomFaces) was kept")
        }
        XCTAssertGreaterThan(result.keep[0..<roomFaces].filter { $0 }.count, roomFaces * 9 / 10)
        XCTAssertGreaterThan(result.report.spurFaces, 0)
    }

    func testLargePieceAboveTheFloorIsKept() {
        var mesh = Mesh()
        _ = mesh.sheet(columns: 10, rows: 10, step: 0.2)
        let roomFaces = mesh.triangles.count / 3
        var shelf = Mesh()
        _ = shelf.sheet(columns: 4, rows: 4, step: 0.2, y: 1)
        let offset = UInt32(mesh.world.count / 3)
        mesh.world += shelf.world
        mesh.triangles += shelf.triangles.map { $0 + offset }
        let result = MeshFragmentFilter.keep(world: mesh.world, triangles: mesh.triangles)
        XCTAssertGreaterThan(result.keep[roomFaces...].filter { $0 }.count, (mesh.triangles.count / 3 - roomFaces) * 3 / 4)
    }

    func testWebFileLeavesOutTheFloatingPieceOnlyWhenAsked() throws {
        var mesh = Mesh()
        _ = mesh.sheet(columns: 10, rows: 10, step: 0.2)
        let a = mesh.point(5, 1, 5)
        let b = mesh.point(5.3, 1, 5)
        let c = mesh.point(5, 1, 5.3)
        let d = mesh.point(5.3, 1, 5.3)
        mesh.triangles += [a, b, c, b, d, c]
        var soup: [Float] = []
        for index in mesh.triangles {
            soup += mesh.world[Int(index) * 3..<Int(index) * 3 + 3]
        }
        let count = soup.count / 3
        let output = MeshPhotoTexturer.PartOutput(
            positions: soup.withUnsafeBufferPointer { Data(buffer: $0) },
            uvs: [Float](repeating: 0.5, count: count * 2).withUnsafeBufferPointer { Data(buffer: $0) },
            colors: Data(),
            vertexCount: count,
            groups: [MeshPhotoTexturer.Group(slot: -1, classId: 2, start: 0, count: count)]
        )
        let part = LidarModelGlb.Part(output: output, transform: matrix_identity_float4x4)
        let plain = try LidarModelGlb.encode(parts: [part], images: []).get()
        let cleaned = try LidarModelGlb.encode(parts: [part], images: [], removeFragments: true).get()
        XCTAssertEqual(plain.triangles, count / 3)
        XCTAssertLessThanOrEqual(cleaned.triangles, count / 3 - 2)
        XCTAssertGreaterThan(cleaned.triangles, (count / 3 - 2) * 9 / 10)
    }
}
