import Foundation

struct MeshWalkPlan {
    enum Kind: Equatable {
        case floor
        case wall
        case furniture
    }

    struct Hit: Equatable {
        var point: SIMD3<Float>
        var normal: SIMD3<Float>
        var distance: Float
        var kind: Kind
    }

    struct Floor: Equatable {
        var points: [SIMD2<Float>]
        var y: Float
    }

    struct Wall: Equatable {
        var a: SIMD2<Float>
        var b: SIMD2<Float>
        var inward: SIMD2<Float>
        var y0: Float
        var y1: Float
    }

    struct Block: Equatable {
        var centre: SIMD3<Float>
        var axes: [SIMD3<Float>]
        var half: SIMD3<Float>
    }

    static let fallbackHeightM: Float = 3
    static let doorReachM: Float = 0.3
    static let outsideM: Float = 0.05
    static let minimumWallM: Float = 0.05
    static let lintelM: Float = 0.02
    static let poleSteps = 24

    var floors: [Floor] = []
    var walls: [Wall] = []
    var blocks: [Block] = []

    var isEmpty: Bool { floors.isEmpty }

    func hit(origin: SIMD3<Float>, direction: SIMD3<Float>, maxDistance: Float) -> Hit? {
        var best: Hit?
        func keep(_ candidate: Hit) {
            guard candidate.distance > 1e-4, candidate.distance <= maxDistance else { return }
            if best.map({ candidate.distance < $0.distance }) ?? true {
                best = candidate
            }
        }
        let flatOrigin = SIMD2<Float>(origin.x, origin.z)
        let flatDirection = SIMD2<Float>(direction.x, direction.z)
        if direction.y < -1e-6 {
            for floor in floors where origin.y > floor.y {
                let t = (floor.y - origin.y) / direction.y
                let point = origin + direction * t
                if Self.inside(SIMD2<Float>(point.x, point.z), floor.points) {
                    keep(Hit(point: point, normal: SIMD3<Float>(0, 1, 0), distance: t, kind: .floor))
                }
            }
        }
        for wall in walls {
            let mid = (wall.a + wall.b) / 2
            guard Self.flatDot(flatOrigin - mid, wall.inward) >= -Self.outsideM else { continue }
            let edge = wall.b - wall.a
            let denominator = Self.flatCross(flatDirection, edge)
            guard abs(denominator) > 1e-9 else { continue }
            let offset = wall.a - flatOrigin
            let t = Self.flatCross(offset, edge) / denominator
            let s = Self.flatCross(offset, flatDirection) / denominator
            guard s >= 0, s <= 1 else { continue }
            let y = origin.y + direction.y * t
            guard y >= wall.y0, y <= wall.y1 else { continue }
            keep(Hit(point: origin + direction * t, normal: SIMD3<Float>(wall.inward.x, 0, wall.inward.y), distance: t, kind: .wall))
        }
        for block in blocks {
            if let found = Self.enter(block, origin: origin, direction: direction) {
                keep(Hit(point: origin + direction * found.t, normal: found.normal, distance: found.t, kind: .furniture))
            }
        }
        return best
    }

    func onFloor(_ stand: SIMD3<Float>) -> Bool {
        let flat = SIMD2<Float>(stand.x, stand.z)
        return floors.contains { abs($0.y - stand.y) <= MeshWalk.stepM && Self.inside(flat, $0.points) }
    }

    func floorBelow(x: Float, z: Float, fromY: Float, drop: Float) -> Float? {
        let flat = SIMD2<Float>(x, z)
        return floors.filter { $0.y <= fromY + 1e-3 && $0.y >= fromY - drop && Self.inside(flat, $0.points) }.map { $0.y }.max()
    }

    func startStand(near target: SIMD3<Float>) -> SIMD3<Float>? {
        let flat = SIMD2<Float>(target.x, target.z)
        let containing = floors.filter { Self.inside(flat, $0.points) }
        let chosen = containing.min { abs($0.y - target.y) < abs($1.y - target.y) }
            ?? floors.max { Self.area($0.points) < Self.area($1.points) }
        guard let floor = chosen, let pole = Self.pole(floor.points) else { return nil }
        return SIMD3<Float>(pole.x, floor.y, pole.y)
    }

    static let wallMatchM: Float = 0.3
    static let lowestWallM: Float = 0.5

    static func edgeTop(a: SIMD2<Float>, along: SIMD2<Float>, inward: SIMD2<Float>, length: Float, floorY: Float, wallTops: [(centre: SIMD2<Float>, bottom: Float, top: Float)]) -> Float? {
        var best: (off: Float, top: Float)?
        for wall in wallTops {
            let offset = wall.centre - a
            let off = abs(flatDot(offset, inward))
            let u = flatDot(offset, along)
            guard off <= wallMatchM, u >= -wallMatchM, u <= length + wallMatchM, wall.top > floorY + lowestWallM, abs(wall.bottom - floorY) <= lowestWallM else { continue }
            if best.map({ off < $0.off }) ?? true {
                best = (off, wall.top)
            }
        }
        return best?.top
    }

    func allows(_ stand: SIMD3<Float>) -> Bool {
        isEmpty || onFloor(stand)
    }

    static func flatDot(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        a.x * b.x + a.y * b.y
    }

    static func flatCross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        a.x * b.y - a.y * b.x
    }

    static func flatLength(_ a: SIMD2<Float>) -> Float {
        (a.x * a.x + a.y * a.y).squareRoot()
    }

    static func area(_ points: [SIMD2<Float>]) -> Float {
        var twice: Float = 0
        for index in points.indices {
            twice += flatCross(points[index], points[(index + 1) % points.count])
        }
        return abs(twice) / 2
    }

    static func inside(_ point: SIMD2<Float>, _ polygon: [SIMD2<Float>]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var result = false
        var previous = polygon[polygon.count - 1]
        for current in polygon {
            if (current.y > point.y) != (previous.y > point.y) {
                let x = (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x
                if point.x < x {
                    result.toggle()
                }
            }
            previous = current
        }
        return result
    }

    static func edgeDistance(_ point: SIMD2<Float>, _ polygon: [SIMD2<Float>]) -> Float {
        var best = Float.greatestFiniteMagnitude
        for index in polygon.indices {
            let a = polygon[index]
            let edge = polygon[(index + 1) % polygon.count] - a
            let size = flatDot(edge, edge)
            let along: Float = size > 1e-12 ? min(max(flatDot(point - a, edge) / size, 0), 1) : 0
            best = min(best, flatLength(point - (a + edge * along)))
        }
        return best
    }

    static func pole(_ polygon: [SIMD2<Float>]) -> SIMD2<Float>? {
        guard polygon.count >= 3 else { return nil }
        let xs = polygon.map { $0.x }
        let zs = polygon.map { $0.y }
        guard let minX = xs.min(), let maxX = xs.max(), let minZ = zs.min(), let maxZ = zs.max() else { return nil }
        var best: (point: SIMD2<Float>, room: Float)?
        for i in 0...poleSteps {
            for j in 0...poleSteps {
                let point = SIMD2<Float>(minX + (maxX - minX) * Float(i) / Float(poleSteps), minZ + (maxZ - minZ) * Float(j) / Float(poleSteps))
                guard inside(point, polygon) else { continue }
                let room = edgeDistance(point, polygon)
                if best.map({ room > $0.room }) ?? true {
                    best = (point, room)
                }
            }
        }
        return best?.point
    }

    private static func enter(_ block: Block, origin: SIMD3<Float>, direction: SIMD3<Float>) -> (t: Float, normal: SIMD3<Float>)? {
        let offset = origin - block.centre
        var near = -Float.greatestFiniteMagnitude
        var far = Float.greatestFiniteMagnitude
        var normal = SIMD3<Float>(0, 1, 0)
        for index in 0..<3 {
            let axis = block.axes[index]
            let start = (offset * axis).sum()
            let speed = (direction * axis).sum()
            let half = block.half[index]
            if abs(speed) < 1e-9 {
                if abs(start) > half { return nil }
                continue
            }
            var t0 = (-half - start) / speed
            var t1 = (half - start) / speed
            if t0 > t1 {
                swap(&t0, &t1)
            }
            if t0 > near {
                near = t0
                normal = speed > 0 ? -axis : axis
            }
            far = min(far, t1)
            if near > far { return nil }
        }
        guard near > 0 else { return nil }
        return (near, normal)
    }
}

extension MeshWalkPlan {
    init(boxes: [LidarRoomBox]) {
        var heights: [Float] = []
        for box in boxes where box.kind == "wall" && box.dimensions.count == 3 {
            let height = box.dimensions[1]
            if height.isFinite, height > 0 {
                heights.append(height)
            }
        }
        let wallHeight = heights.max() ?? Self.fallbackHeightM
        let wallTops: [(centre: SIMD2<Float>, bottom: Float, top: Float)] = boxes.compactMap { box in
            guard box.kind == "wall", box.transform.count == 16, box.dimensions.count == 3,
                  box.transform.allSatisfy({ $0.isFinite }), box.dimensions[1].isFinite, box.dimensions[1] > 0 else { return nil }
            let t = box.transform
            return (SIMD2<Float>(t[12], t[14]), t[13] - box.dimensions[1] / 2, t[13] + box.dimensions[1] / 2)
        }
        let openings: [(centre: SIMD3<Float>, width: Float, height: Float)] = boxes.compactMap { box in
            guard box.kind == "door" || box.kind == "opening", box.transform.count == 16, box.dimensions.count >= 2,
                  box.transform.allSatisfy({ $0.isFinite }), box.dimensions.allSatisfy({ $0.isFinite }) else { return nil }
            let t = box.transform
            return (SIMD3<Float>(t[12], t[13], t[14]), max(0, box.dimensions[0]), max(0, box.dimensions[1]))
        }
        var floors: [Floor] = []
        var walls: [Wall] = []
        for box in boxes where box.kind == "floor" {
            guard let corners = box.corners, corners.count >= 3 else { continue }
            let points3 = corners.compactMap { corner -> SIMD3<Float>? in
                guard corner.count == 3, corner.allSatisfy({ $0.isFinite }) else { return nil }
                return SIMD3<Float>(corner[0], corner[1], corner[2])
            }
            guard points3.count == corners.count else { continue }
            let points = points3.map { SIMD2<Float>($0.x, $0.z) }
            var twice: Float = 0
            for index in points.indices {
                twice += Self.flatCross(points[index], points[(index + 1) % points.count])
            }
            guard twice != 0 else { continue }
            let side: Float = twice > 0 ? 1 : -1
            let floorY = points3.map { $0.y }.min() ?? 0
            floors.append(Floor(points: points, y: floorY))
            for index in points.indices {
                let a = points[index]
                let b = points[(index + 1) % points.count]
                let length = Self.flatLength(b - a)
                guard length >= Self.minimumWallM else { continue }
                let along = (b - a) / length
                let inward = SIMD2<Float>(-along.y * side, along.x * side)
                let top = Self.edgeTop(a: a, along: along, inward: inward, length: length, floorY: floorY, wallTops: wallTops) ?? floorY + wallHeight
                var cuts: [(u0: Float, u1: Float, top: Float)] = []
                for opening in openings {
                    let offset = SIMD2<Float>(opening.centre.x, opening.centre.z) - a
                    guard abs(Self.flatDot(offset, inward)) <= Self.doorReachM else { continue }
                    let u = Self.flatDot(offset, along)
                    let u0 = max(0, u - opening.width / 2)
                    let u1 = min(length, u + opening.width / 2)
                    guard u1 > u0 else { continue }
                    cuts.append((u0, u1, min(top, opening.centre.y + opening.height / 2)))
                }
                cuts.sort { $0.u0 < $1.u0 }
                var cursor: Float = 0
                func piece(_ u0: Float, _ u1: Float, _ y0: Float) {
                    guard u1 - u0 >= Self.minimumWallM, top - y0 > Self.lintelM else { return }
                    walls.append(Wall(a: a + along * u0, b: a + along * u1, inward: inward, y0: y0, y1: top))
                }
                for cut in cuts {
                    if cut.u0 > cursor {
                        piece(cursor, cut.u0, floorY)
                    }
                    piece(max(cursor, cut.u0), cut.u1, cut.top)
                    cursor = max(cursor, cut.u1)
                }
                piece(cursor, length, floorY)
            }
        }
        var blocks: [Block] = []
        for box in boxes where box.kind == "object" {
            guard box.transform.count == 16, box.dimensions.count == 3,
                  box.transform.allSatisfy({ $0.isFinite }), box.dimensions.allSatisfy({ $0.isFinite && $0 > 0 }) else { continue }
            let t = box.transform
            let raw = [SIMD3<Float>(t[0], t[1], t[2]), SIMD3<Float>(t[4], t[5], t[6]), SIMD3<Float>(t[8], t[9], t[10])]
            let axes = raw.map { axis -> SIMD3<Float> in
                let length = (axis * axis).sum().squareRoot()
                return length > 1e-6 ? axis / length : axis
            }
            guard axes.allSatisfy({ ($0 * $0).sum() > 0.5 }) else { continue }
            blocks.append(Block(centre: SIMD3<Float>(t[12], t[13], t[14]), axes: axes, half: SIMD3<Float>(box.dimensions[0], box.dimensions[1], box.dimensions[2]) / 2))
        }
        self.init(floors: floors, walls: walls, blocks: blocks)
    }
}
