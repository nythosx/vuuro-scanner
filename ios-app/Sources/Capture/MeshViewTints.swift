import Foundation
import simd

enum MeshViewTints {
    static let targetWeight: Float = 0.2
    static let unknownShare: Float = 0.1
    static let smoothWeight: Float = 1
    static let seamWeight: Float = 1
    static let blendScreen: Float = 0.05
    static let blendLimit: Float = 0.6
    static let solveRounds = 400
    static let solveTolerance: Float = 1e-5
    static let darkLevel: Float = 0.03
    static let brightLevel: Float = 0.96
    static let levelRadius = 1

    struct Graph {
        var nodeVertex: [Int] = []
        var nodeSlot: [Int] = []
        var cornerNode: [Int32] = []
        var neighbours: [[Int32]] = []
    }

    static func graph(faceCount: Int, slotSpan: Int, vertex: (Int, Int) -> Int, slot: (Int) -> Int?) -> Graph {
        var graph = Graph()
        graph.cornerNode = [Int32](repeating: -1, count: faceCount * 3)
        var nodeOf: [Int: Int] = [:]
        for face in 0..<faceCount {
            guard let label = slot(face) else { continue }
            for corner in 0..<3 {
                let point = vertex(face, corner)
                let key = point * slotSpan + label
                if let node = nodeOf[key] {
                    graph.cornerNode[face * 3 + corner] = Int32(node)
                } else {
                    nodeOf[key] = graph.nodeVertex.count
                    graph.cornerNode[face * 3 + corner] = Int32(graph.nodeVertex.count)
                    graph.nodeVertex.append(point)
                    graph.nodeSlot.append(label)
                }
            }
        }
        graph.neighbours = [[Int32]](repeating: [], count: graph.nodeVertex.count)
        for face in 0..<faceCount {
            let n0 = graph.cornerNode[face * 3], n1 = graph.cornerNode[face * 3 + 1], n2 = graph.cornerNode[face * 3 + 2]
            guard n0 >= 0, n1 >= 0, n2 >= 0 else { continue }
            graph.neighbours[Int(n0)].append(contentsOf: [n1, n2])
            graph.neighbours[Int(n1)].append(contentsOf: [n0, n2])
            graph.neighbours[Int(n2)].append(contentsOf: [n0, n1])
        }
        return graph
    }

    static func clipped(_ colour: SIMD3<Float>) -> Bool {
        colour.max() > brightLevel || colour.min() < darkLevel
    }

    static func logs(_ colour: SIMD3<Float>) -> SIMD3<Float> {
        let clamped = simd_clamp(colour, SIMD3<Float>(repeating: darkLevel), SIMD3<Float>(repeating: 1))
        return SIMD3<Float>(log(clamped.x), log(clamped.y), log(clamped.z))
    }

    static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func faceRatio(chosen: SIMD3<Float>?, candidates: [SIMD3<Float>?], limit: Float) -> SIMD3<Float>? {
        guard let chosen, !clipped(chosen) else { return nil }
        let usable = candidates.compactMap { $0 }.filter { !clipped($0) }
        guard !usable.isEmpty else { return nil }
        let target = SIMD3<Float>(median(usable.map(\.x)), median(usable.map(\.y)), median(usable.map(\.z)))
        let bound = SIMD3<Float>(repeating: limit)
        return simd_clamp(logs(target) - logs(chosen), -bound, bound)
    }

    static func offsets(_ graph: Graph, faceRatio: [SIMD3<Float>?], own: [SIMD3<Float>?], level: [SIMD3<Float>?], limit: Float, isCancelled: () -> Bool = { false }) -> [SIMD3<Float>] {
        let count = graph.nodeVertex.count
        guard count > 0 else { return [] }
        var total = [SIMD3<Float>](repeating: .zero, count: count)
        var seen = [Float](repeating: 0, count: count)
        for face in faceRatio.indices {
            guard let ratio = faceRatio[face] else { continue }
            for corner in 0..<3 {
                let node = Int(graph.cornerNode[face * 3 + corner])
                guard node >= 0 else { continue }
                total[node] += ratio
                seen[node] += 1
            }
        }
        var value = [SIMD3<Float>](repeating: .zero, count: count)
        var data = [Float](repeating: targetWeight * unknownShare, count: count)
        for node in 0..<count where seen[node] > 0 {
            value[node] = total[node] / seen[node]
            data[node] = targetWeight
        }
        var groups: [Int: [Int]] = [:]
        for node in 0..<count {
            groups[graph.nodeVertex[node], default: []].append(node)
        }
        let ownGood = own.map { colour -> Bool in
            guard let colour else { return false }
            return !clipped(colour)
        }
        let ownLog = own.map { $0.map(logs) ?? .zero }
        var seamPartners = [[Int32]](repeating: [], count: count)
        var rhs = [SIMD3<Float>](repeating: .zero, count: count)
        for node in 0..<count {
            rhs[node] = data[node] * value[node]
        }
        for (_, group) in groups where group.count > 1 {
            let nodes = group.sorted { graph.nodeSlot[$0] < graph.nodeSlot[$1] }
            let first = nodes[0]
            for other in nodes.dropFirst() where ownGood[first] && ownGood[other] {
                seamPartners[first].append(Int32(other))
                seamPartners[other].append(Int32(first))
                let difference = ownLog[other] - ownLog[first]
                rhs[first] += seamWeight * difference
                rhs[other] -= seamWeight * difference
            }
        }
        var diagonal = [Float](repeating: 0, count: count)
        for node in 0..<count {
            diagonal[node] = smoothWeight * Float(graph.neighbours[node].count) + seamWeight * Float(seamPartners[node].count) + data[node]
        }
        let solved = solve(count: count, start: value, rhs: rhs, isCancelled: isCancelled) { p in
            var out = [SIMD3<Float>](repeating: .zero, count: count)
            for node in 0..<count {
                var sum = SIMD3<Float>(repeating: 0)
                for neighbour in graph.neighbours[node] {
                    sum += smoothWeight * p[Int(neighbour)]
                }
                for partner in seamPartners[node] {
                    sum += seamWeight * p[Int(partner)]
                }
                out[node] = diagonal[node] * p[node] - sum
            }
            return out
        }
        let bound = SIMD3<Float>(repeating: limit)
        let result = solved.map { simd_clamp($0, -bound, bound) }
        let blend = seamBlend(graph, groups: groups, level: level, result: result, isCancelled: isCancelled)
        return result.indices.map { simd_clamp(result[$0] + blend[$0], -bound, bound) }
    }

    static func seamBlend(_ graph: Graph, groups: [Int: [Int]], level: [SIMD3<Float>?], result: [SIMD3<Float>], isCancelled: () -> Bool = { false }) -> [SIMD3<Float>] {
        let count = result.count
        var blend = [SIMD3<Float>](repeating: .zero, count: count)
        var fixed = [Bool](repeating: false, count: count)
        let cap = SIMD3<Float>(repeating: blendLimit)
        for (_, nodes) in groups where nodes.count > 1 {
            let good = nodes.compactMap { node -> (node: Int, level: SIMD3<Float>)? in
                guard let colour = level[node], !clipped(colour) else { return nil }
                return (node, logs(colour) + result[node])
            }
            guard good.count > 1 else { continue }
            let target = good.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.level } / Float(good.count)
            for item in good {
                blend[item.node] = simd_clamp(target - item.level, -cap, cap)
                fixed[item.node] = true
            }
        }
        guard fixed.contains(true), fixed.contains(false) else { return blend }
        var pull = [SIMD3<Float>](repeating: .zero, count: count)
        for node in 0..<count where !fixed[node] {
            for neighbour in graph.neighbours[node] where fixed[Int(neighbour)] {
                pull[node] += blend[Int(neighbour)]
            }
        }
        let free = solve(count: count, start: [SIMD3<Float>](repeating: .zero, count: count), rhs: pull, isCancelled: isCancelled) { p in
            var out = [SIMD3<Float>](repeating: .zero, count: count)
            for node in 0..<count where !fixed[node] {
                var sum = SIMD3<Float>(repeating: 0)
                for neighbour in graph.neighbours[node] where !fixed[Int(neighbour)] {
                    sum += p[Int(neighbour)]
                }
                out[node] = (Float(graph.neighbours[node].count) + blendScreen) * p[node] - sum
            }
            return out
        }
        for node in 0..<count where !fixed[node] {
            blend[node] = free[node]
        }
        return blend
    }

    static func solve(count: Int, start: [SIMD3<Float>], rhs: [SIMD3<Float>], isCancelled: () -> Bool, times: ([SIMD3<Float>]) -> [SIMD3<Float>]) -> [SIMD3<Float>] {
        func sums(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> SIMD3<Float> {
            var total = SIMD3<Float>(repeating: 0)
            for index in a.indices {
                total += a[index] * b[index]
            }
            return total
        }
        func divide(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3<Float>(abs(b.x) > 1e-20 ? a.x / b.x : 0, abs(b.y) > 1e-20 ? a.y / b.y : 0, abs(b.z) > 1e-20 ? a.z / b.z : 0)
        }
        var x = start
        let first = times(x)
        var r = [SIMD3<Float>](repeating: .zero, count: count)
        for node in 0..<count {
            r[node] = rhs[node] - first[node]
        }
        let tolerance: Float = solveTolerance * solveTolerance
        let size: SIMD3<Float> = sums(rhs, rhs)
        let goal = SIMD3<Float>(size.x * tolerance, size.y * tolerance, size.z * tolerance)
        var rr: SIMD3<Float> = sums(r, r)
        let allDone = SIMDMask<SIMD3<Float>.MaskStorage>(repeating: true)
        var done: SIMDMask<SIMD3<Float>.MaskStorage> = rr .<= goal
        if done == allDone { return x }
        var p = r
        for round in 0..<solveRounds {
            if round % 20 == 0, isCancelled() { break }
            let ap = times(p)
            var alpha = divide(rr, sums(p, ap))
            alpha.replace(with: SIMD3<Float>(repeating: 0), where: done)
            for node in 0..<count {
                x[node] += alpha * p[node]
                r[node] -= alpha * ap[node]
            }
            let next = sums(r, r)
            done = done .| (next .<= goal)
            if done == allDone { break }
            let beta = divide(next, rr)
            for node in 0..<count {
                p[node] = r[node] + beta * p[node]
            }
            rr = next
        }
        return x
    }
}
