import Foundation
import SceneKit
import simd

enum FacingWallHide {
    static let outsideM: Float = 1.0
    static let depthM: Float = 0.5
    static let heightM: Float = 0.6
    static let belowM: Float = 0.05
    static let wallHalfM: Float = 0.05
    static let outsideCameraM: Float = 0.05
    static let minimumWallM: Float = 0.3
    static let fallbackHeightM: Float = 3
    static let maximumSlabs = 64
    static let ceilingMarginM: Float = 0.5
    static let parallelDot: Float = 0.9
    static let uprightNormalY: Float = 0.3
    static let nearWallM: Float = 0.15

    static func isWallPart(_ classId: UInt8) -> Bool {
        classId == DepthMeshFusion.wallClass || classId == DepthMeshFusion.windowClass || classId == DepthMeshFusion.doorClass
    }

    struct Slab: Equatable {
        var mid: SIMD2<Float>
        var along: SIMD2<Float>
        var inward: SIMD2<Float>
        var u0: Float
        var u1: Float
        var n0: Float
        var n1: Float
        var y0: Float
        var y1: Float

        func contains(_ point: SIMD3<Float>) -> Bool {
            let flat = SIMD2<Float>(point.x, point.z)
            let u = simd_dot(flat, along)
            let n = simd_dot(flat, inward)
            return u > u0 && u < u1 && n > n0 && n < n1 && point.y > y0 && point.y < y1
        }

        func hides(_ corners: [SIMD3<Float>], classId: UInt8) -> Bool {
            guard corners.count == 3 else { return false }
            let centre = (corners[0] + corners[1] + corners[2]) / 3
            guard contains(centre) else { return false }
            if FacingWallHide.isWallPart(classId) { return true }
            let n = simd_dot(SIMD2<Float>(centre.x, centre.z), inward)
            let line = n0 + FacingWallHide.outsideM + FacingWallHide.wallHalfM
            guard abs(n - line) <= FacingWallHide.wallHalfM + FacingWallHide.nearWallM else { return false }
            let across = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            let length = simd_length(across)
            guard length > 1e-12 else { return false }
            let normal = across / length
            return abs(normal.y) < FacingWallHide.uprightNormalY && abs(simd_dot(SIMD2<Float>(normal.x, normal.z), inward)) >= FacingWallHide.parallelDot
        }

        func faces(camera: SIMD3<Float>) -> Bool {
            simd_dot(SIMD2<Float>(camera.x, camera.z) - mid, inward) < -outsideCameraM
        }
    }

    static func slabs(from boxes: [LidarRoomBox]) -> [Slab] {
        let wallHeight = boxes.filter { $0.kind == "wall" && $0.dimensions.count == 3 && $0.dimensions[1].isFinite && $0.dimensions[1] > 0 }.map { $0.dimensions[1] }.max() ?? fallbackHeightM
        var result: [Slab] = []
        for box in boxes where box.kind == "floor" {
            guard let corners = box.corners, corners.count >= 3 else { continue }
            let points = corners.compactMap { corner -> SIMD3<Float>? in
                guard corner.count == 3, corner.allSatisfy({ $0.isFinite }) else { return nil }
                return SIMD3<Float>(corner[0], corner[1], corner[2])
            }
            guard points.count == corners.count else { continue }
            var twiceArea: Float = 0
            for index in points.indices {
                let a = points[index]
                let b = points[(index + 1) % points.count]
                twiceArea += a.x * b.z - b.x * a.z
            }
            guard twiceArea != 0 else { continue }
            let side: Float = twiceArea >= 0 ? 1 : -1
            let floorY = points.map { $0.y }.min() ?? 0
            for index in points.indices {
                let a = SIMD2<Float>(points[index].x, points[index].z)
                let b = SIMD2<Float>(points[(index + 1) % points.count].x, points[(index + 1) % points.count].z)
                let length = simd_length(b - a)
                guard length >= minimumWallM else { continue }
                let along = (b - a) / length
                let inward = SIMD2<Float>(-along.y * side, along.x * side)
                let start = simd_dot(a, along)
                let line = simd_dot(a, inward)
                result.append(Slab(
                    mid: (a + b) / 2,
                    along: along,
                    inward: inward,
                    u0: start,
                    u1: start + length,
                    n0: line - wallHalfM - outsideM,
                    n1: line + wallHalfM + depthM,
                    y0: floorY - belowM,
                    y1: floorY + wallHeight + heightM
                ))
                if result.count >= maximumSlabs { return result }
            }
        }
        return result
    }

    struct Split {
        var main: [[UInt32]]
        var slabs: [Int: [[UInt32]]]
        var ceiling: [[UInt32]] = []
    }

    static func split(positions: [Float], groups: [MeshPhotoTexturer.Group], vertexCount: Int, transform: simd_float4x4, slabs: [Slab], ceiling: CeilingLine.Levels? = nil) -> Split {
        var main: [[UInt32]] = []
        var bySlab: [Int: [[UInt32]]] = [:]
        let usable = groups.filter { $0.count >= 3 }
        var ceilingLists = [[UInt32]](repeating: [], count: usable.count)
        for (groupIndex, group) in usable.enumerated() {
            var kept: [UInt32] = []
            kept.reserveCapacity(group.count)
            let end = min(group.start + group.count - group.count % 3, vertexCount, positions.count / 3)
            var vertex = group.start
            while vertex + 3 <= end {
                var corners: [SIMD3<Float>] = []
                for corner in 0..<3 {
                    let at = (vertex + corner) * 3
                    let moved = transform * SIMD4<Float>(positions[at], positions[at + 1], positions[at + 2], 1)
                    corners.append(SIMD3<Float>(moved.x, moved.y, moved.z))
                }
                if let levels = ceiling, isCeilingZone(corners, levels) {
                    ceilingLists[groupIndex].append(contentsOf: [UInt32(vertex), UInt32(vertex + 1), UInt32(vertex + 2)])
                } else if let slab = slabs.firstIndex(where: { $0.hides(corners, classId: group.classId) }) {
                    bySlab[slab, default: [[UInt32]](repeating: [], count: usable.count)][groupIndex].append(contentsOf: [UInt32(vertex), UInt32(vertex + 1), UInt32(vertex + 2)])
                } else {
                    kept.append(UInt32(vertex))
                    kept.append(UInt32(vertex + 1))
                    kept.append(UInt32(vertex + 2))
                }
                vertex += 3
            }
            main.append(kept)
        }
        return Split(main: main, slabs: bySlab, ceiling: ceilingLists)
    }

    static func isCeilingZone(_ corners: [SIMD3<Float>], _ levels: CeilingLine.Levels) -> Bool {
        guard corners.count == 3 else { return false }
        let centre = (corners[0] + corners[1] + corners[2]) / 3
        guard let top = levels.height(x: centre.x, y: centre.y, z: centre.z), CeilingCut.movable(y: centre.y, levels: levels) else { return false }
        let across = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
        let length = simd_length(across)
        let flat = length > 1e-12 && abs(across.y) / length >= CeilingLine.wallNormalY
        if flat {
            return centre.y > top - ceilingMarginM
        }
        let lowest = min(corners[0].y, min(corners[1].y, corners[2].y))
        return lowest > top + CeilingCut.beyondMarginM
    }

    static func geometry(sources: [SCNGeometrySource], lists: [[UInt32]], materials: [SCNMaterial]) -> SCNGeometry? {
        var elements: [SCNGeometryElement] = []
        var used: [SCNMaterial] = []
        for (index, list) in lists.enumerated() where list.count >= 3 && materials.indices.contains(index) {
            let data = list.withUnsafeBufferPointer { Data(buffer: $0) }
            elements.append(SCNGeometryElement(data: data, primitiveType: .triangles, primitiveCount: list.count / 3, bytesPerIndex: 4))
            used.append(materials[index])
        }
        guard !elements.isEmpty else { return nil }
        let geometry = SCNGeometry(sources: sources, elements: elements)
        geometry.materials = used
        return geometry
    }
}

final class FacingWallHider {
    private let lock = NSLock()
    private var entries: [(slab: FacingWallHide.Slab, node: SCNNode)] = []
    private var enabled = false

    func set(_ list: [(slab: FacingWallHide.Slab, node: SCNNode)]) {
        lock.lock()
        let old = entries
        entries = list
        lock.unlock()
        for entry in old {
            entry.node.removeFromParentNode()
        }
    }

    func clear() {
        set([])
    }

    func setEnabled(_ on: Bool) {
        lock.lock()
        enabled = on
        lock.unlock()
    }

    func update(camera: SIMD3<Float>) {
        lock.lock()
        let list = entries
        let on = enabled
        lock.unlock()
        for entry in list {
            let hidden = !on || entry.slab.faces(camera: camera)
            if entry.node.isHidden != hidden {
                entry.node.isHidden = hidden
            }
        }
    }
}
