import Foundation
import simd

enum MeshRoofSlope {
    static let wallClass: UInt8 = 1
    static let floorClass: UInt8 = 2
    static let ceilingClass: UInt8 = 3
    static let flatNormalY: Float = 0.94
    static let keepBelowM: Float = 2.2
    static let minimumKeepM: Float = 1.0
    static let keepShareOfCeiling: Float = 0.8
    static let floorSamples = 2000
    static let minimumFloorSamples = 20
    static let cellM: Float = 1
    static let floorGapM: Float = 0.2
    static let floorBandM: Float = 0.3
    static let ceilingTopShare: Float = 0.9

    struct FloorLevels {
        let fallback: Float
        let cells: [SIMD2<Int32>: [Float]]
        var ceilingTop: Float?

        var keepBelow: Float {
            guard let ceilingTop, ceilingTop.isFinite else { return MeshRoofSlope.keepBelowM }
            return min(MeshRoofSlope.keepBelowM, max(MeshRoofSlope.minimumKeepM, ceilingTop * MeshRoofSlope.keepShareOfCeiling))
        }

        init(samples: [SIMD3<Float>]) {
            let sorted = samples.map(\.y).sorted()
            fallback = sorted[sorted.count / 2]
            var cells: [SIMD2<Int32>: [Float]] = [:]
            for sample in samples {
                cells[MeshRoofSlope.cell(sample.x, sample.z), default: []].append(sample.y)
            }
            self.cells = cells
        }

        func floorY(below point: SIMD3<Float>) -> Float {
            let center = MeshRoofSlope.cell(point.x, point.z)
            var candidates: [Float] = []
            for dx: Int32 in -1...1 {
                for dz: Int32 in -1...1 {
                    for height in cells[SIMD2(center.x + dx, center.y + dz)] ?? [] where height < point.y - MeshRoofSlope.floorGapM {
                        candidates.append(height)
                    }
                }
            }
            guard let top = candidates.max() else { return fallback }
            let band = candidates.filter { $0 >= top - MeshRoofSlope.floorBandM }.sorted()
            return band[band.count / 2]
        }
    }

    static func cell(_ x: Float, _ z: Float) -> SIMD2<Int32> {
        SIMD2(Int32((x / cellM).rounded(.down)), Int32((z / cellM).rounded(.down)))
    }

    static func floorLevels(_ parts: [MeshRawPart]) -> FloorLevels? {
        var samples: [SIMD3<Float>] = []
        for part in parts {
            guard let classes = part.classes, classes.count >= part.faceCount else { continue }
            let step = max(1, part.faceCount / floorSamples)
            forEachTriangle(part, every: step) { face, a, b, c in
                guard classes[classes.startIndex + face] == floorClass else { return }
                samples.append((a + b + c) / 3)
            }
        }
        guard samples.count >= minimumFloorSamples else { return nil }
        var levels = FloorLevels(samples: samples)
        var tops: [Float] = []
        for part in parts {
            guard let classes = part.classes, classes.count >= part.faceCount else { continue }
            let step = max(1, part.faceCount / floorSamples)
            forEachTriangle(part, every: step) { face, a, b, c in
                guard classes[classes.startIndex + face] == ceilingClass else { return }
                let center = (a + b + c) / 3
                let height = center.y - levels.floorY(below: center)
                if height.isFinite { tops.append(height) }
            }
        }
        tops.sort()
        levels.ceilingTop = tops.isEmpty ? nil : tops[min(tops.count - 1, max(0, Int((Float(tops.count) * ceilingTopShare).rounded(.up)) - 1))]
        return levels
    }

    static func isLowSlope(_ triangle: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), floorY: Float, keepBelow: Float = keepBelowM) -> Bool {
        let normal = simd_cross(triangle.1 - triangle.0, triangle.2 - triangle.0)
        let length = simd_length(normal)
        guard length > 1e-9 else { return false }
        let centerY = (triangle.0.y + triangle.1.y + triangle.2.y) / 3
        return abs(normal.y / length) < flatNormalY && centerY - floorY < keepBelow
    }

    static func reclassified(_ part: MeshRawPart, floors: FloorLevels) -> (part: MeshRawPart, moved: Int) {
        guard let classes = part.classes, classes.count >= part.faceCount else { return (part, 0) }
        var updated = [UInt8](classes.prefix(part.faceCount))
        var moved = 0
        let keep = floors.keepBelow
        forEachTriangle(part) { face, a, b, c in
            guard updated[face] == ceilingClass else { return }
            if isLowSlope((a, b, c), floorY: floors.floorY(below: (a + b + c) / 3), keepBelow: keep) {
                updated[face] = wallClass
                moved += 1
            }
        }
        guard moved > 0 else { return (part, 0) }
        var result = part
        result.classes = Data(updated)
        return (result, moved)
    }

    static func forEachTriangle(_ part: MeshRawPart, every step: Int = 1, _ body: (Int, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) -> Void) {
        let transform = part.transform
        part.vertices.withUnsafeBytes { vertices in
            part.faces.withUnsafeBytes { faces in
                let indexCount = faces.count / 4
                let vertexCount = vertices.count / 12
                func point(_ slot: Int) -> SIMD3<Float>? {
                    let index = Int(faces.loadUnaligned(fromByteOffset: slot * 4, as: UInt32.self))
                    guard index < vertexCount else { return nil }
                    let offset = index * 12
                    let local = SIMD4<Float>(
                        vertices.loadUnaligned(fromByteOffset: offset, as: Float.self),
                        vertices.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                        vertices.loadUnaligned(fromByteOffset: offset + 8, as: Float.self),
                        1
                    )
                    let world = transform * local
                    return SIMD3(world.x, world.y, world.z)
                }
                var face = 0
                while face < part.faceCount, face * 3 + 2 < indexCount {
                    if let a = point(face * 3), let b = point(face * 3 + 1), let c = point(face * 3 + 2) {
                        body(face, a, b, c)
                    }
                    face += max(1, step)
                }
            }
        }
    }
}
