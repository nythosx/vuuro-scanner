import Foundation
import simd

struct CoverageViewMask: Sendable, Equatable {
    static let sectors = 8
    static let maxRangeM: Float = 4
    static let minRangeM: Float = 0.1
    static let forwardMinCos: Float = 0.5

    private(set) var masks: [CoverageCell: UInt8] = [:]

    static func sector(from cell: SIMD2<Float>, to camera: SIMD2<Float>) -> Int {
        let angle = atan2(camera.y - cell.y, camera.x - cell.x) + Float.pi
        let width = 2 * Float.pi / Float(sectors)
        return min(sectors - 1, max(0, Int(angle / width)))
    }

    static func isOneSided(_ mask: UInt8) -> Bool {
        for start in 0..<sectors {
            let window = UInt8(1 << start) | UInt8(1 << ((start + 1) % sectors))
            if mask & ~window == 0 { return true }
        }
        return false
    }

    mutating func observe(_ cells: Set<CoverageCell>, camera: SIMD2<Float>, forward: SIMD2<Float>?) {
        guard let forward, simd_length(forward) > 0.01 else { return }
        let facing = simd_normalize(forward)
        for cell in cells {
            let center = ScanCoverageGrid.center(cell)
            let toCell = center - camera
            let distance = simd_length(toCell)
            guard distance >= Self.minRangeM, distance <= Self.maxRangeM else { continue }
            guard simd_dot(toCell / distance, facing) >= Self.forwardMinCos else { continue }
            let bit = UInt8(1 << Self.sector(from: center, to: camera))
            masks[cell, default: 0] |= bit
        }
    }

    func oneSided(in cells: Set<CoverageCell>) -> Set<CoverageCell> {
        cells.filter { Self.isOneSided(masks[$0] ?? 0) }
    }

    mutating func reset() {
        masks = [:]
    }
}
