import Foundation

enum MeshFragmentFilter {
    static let pieceMinAreaM2: Float = 0.3
    static let spurRounds = 6
    static let spurMinNeighbours = 2

    struct Report: Equatable {
        var fragmentFaces = 0
        var spurFaces = 0
    }

    struct Neighbours {
        let src: [Int32]
        let dst: [Int32]
    }

    static func neighbours(triangles: [UInt32], alive: [Bool]) -> Neighbours {
        let count = triangles.count / 3
        var entries: [(key: UInt64, owner: Int32)] = []
        entries.reserveCapacity(count * 3)
        for face in 0..<count where alive[face] {
            let a = triangles[face * 3]
            let b = triangles[face * 3 + 1]
            let c = triangles[face * 3 + 2]
            let owner = Int32(face)
            entries.append((UInt64(min(a, b)) << 32 | UInt64(max(a, b)), owner))
            entries.append((UInt64(min(b, c)) << 32 | UInt64(max(b, c)), owner))
            entries.append((UInt64(min(c, a)) << 32 | UInt64(max(c, a)), owner))
        }
        entries.sort { $0.key < $1.key || ($0.key == $1.key && $0.owner < $1.owner) }
        var src: [Int32] = []
        var dst: [Int32] = []
        if entries.count > 1 {
            for index in 1..<entries.count where entries[index].key == entries[index - 1].key && entries[index].owner != entries[index - 1].owner {
                src.append(entries[index - 1].owner)
                dst.append(entries[index].owner)
                src.append(entries[index].owner)
                dst.append(entries[index - 1].owner)
            }
        }
        return Neighbours(src: src, dst: dst)
    }

    static func area(world: [Float], triangles: [UInt32], face: Int) -> Float {
        func point(_ corner: Int) -> SIMD3<Float> {
            let at = Int(triangles[face * 3 + corner]) * 3
            return SIMD3<Float>(world[at], world[at + 1], world[at + 2])
        }
        let a = point(0)
        let ab = point(1) - a
        let ac = point(2) - a
        let cross = SIMD3<Float>(ab.y * ac.z - ab.z * ac.y, ab.z * ac.x - ab.x * ac.z, ab.x * ac.y - ab.y * ac.x)
        let value = 0.5 * (cross.x * cross.x + cross.y * cross.y + cross.z * cross.z).squareRoot()
        return value.isFinite ? value : 0
    }

    static func pieceKeep(world: [Float], triangles: [UInt32], alive: [Bool], neighbours: Neighbours, minimum: Float = pieceMinAreaM2) -> [Bool] {
        let count = triangles.count / 3
        var parent = Array(0..<count)
        func root(_ value: Int) -> Int {
            var node = value
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        for index in neighbours.src.indices {
            let a = root(Int(neighbours.src[index]))
            let b = root(Int(neighbours.dst[index]))
            if a != b { parent[a] = b }
        }
        var total = [Float](repeating: 0, count: count)
        for face in 0..<count where alive[face] {
            total[root(face)] += area(world: world, triangles: triangles, face: face)
        }
        return (0..<count).map { alive[$0] && total[root($0)] >= minimum }
    }

    static func spurKeep(count: Int, alive: [Bool], neighbours: Neighbours, rounds: Int = spurRounds, minimum: Int = spurMinNeighbours) -> [Bool] {
        var keep = alive
        for _ in 0..<rounds {
            var counts = [Int](repeating: 0, count: count)
            for index in neighbours.src.indices {
                let a = Int(neighbours.src[index])
                let b = Int(neighbours.dst[index])
                if keep[a] && keep[b] { counts[a] += 1 }
            }
            var changed = false
            for face in 0..<count where keep[face] && counts[face] < minimum {
                keep[face] = false
                changed = true
            }
            if !changed { break }
        }
        return keep
    }

    static func keep(world: [Float], triangles: [UInt32], alive: [Bool]? = nil) -> (keep: [Bool], report: Report) {
        let count = triangles.count / 3
        let all = alive ?? [Bool](repeating: true, count: count)
        let first = neighbours(triangles: triangles, alive: all)
        let pieces = pieceKeep(world: world, triangles: triangles, alive: all, neighbours: first)
        let spurs = spurKeep(count: count, alive: all, neighbours: first)
        let loose = (0..<count).map { pieces[$0] && spurs[$0] }
        let second = neighbours(triangles: triangles, alive: loose)
        let kept = pieceKeep(world: world, triangles: triangles, alive: loose, neighbours: second)
        var report = Report()
        report.fragmentFaces = (0..<count).filter { all[$0] && !pieces[$0] }.count
        report.spurFaces = (0..<count).filter { pieces[$0] && !spurs[$0] }.count
        report.fragmentFaces += (0..<count).filter { loose[$0] && !kept[$0] }.count
        return (kept, report)
    }
}
