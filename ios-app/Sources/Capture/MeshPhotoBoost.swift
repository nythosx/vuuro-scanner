import CoreGraphics
import SceneKit
import Foundation
import simd

enum MeshPhotoBoost {
    static let minBoost: Float = 1.01
    static let knee: Float = 0.85
    static let edgeSlackPx: Float = 2
    static let tableScale: Float = 2
    static let tableMaxGain: Float = 4

    struct Triangle: Equatable {
        let a: SIMD2<Float>
        let b: SIMD2<Float>
        let c: SIMD2<Float>
        let boostA: SIMD3<Float>
        let boostB: SIMD3<Float>
        let boostC: SIMD3<Float>

        var maxBoost: Float { max(boostA.max(), boostB.max(), boostC.max()) }
    }

    struct Report: Equatable {
        var pagesChanged = 0
        var triangles = 0
        var maxBoost: Float = 1
    }

    static func localBoost(wanted: [[SIMD3<Float>]], slots: [[Int]], lift: [Float], cap: Float) -> [[SIMD3<Float>]] {
        let one = SIMD3<Float>(repeating: 1)
        let top = SIMD3<Float>(repeating: max(1, cap))
        var result: [[SIMD3<Float>]] = []
        result.reserveCapacity(wanted.count)
        for (part, partWanted) in wanted.enumerated() {
            var boosts = [SIMD3<Float>](repeating: one, count: partWanted.count)
            let partSlots = part < slots.count ? slots[part] : []
            for (face, slot) in partSlots.enumerated() where slot >= 0 && slot < lift.count && face * 3 + 2 < partWanted.count {
                let divisor = max(lift[slot], 0.0001)
                for corner in 0..<3 {
                    let index = face * 3 + corner
                    boosts[index] = simd_min(simd_max(partWanted[index] / divisor, one), top)
                }
            }
            result.append(boosts)
        }
        return result
    }

    static func needsBoost(_ boosts: [SIMD3<Float>]) -> Bool {
        boosts.contains { $0.max() > minBoost }
    }

    static func softClip(_ value: Float) -> Float {
        guard value > knee else { return max(0, value) }
        let room = 1 - knee
        return knee + room * (1 - exp(-(value - knee) / room))
    }

    static let clipTable: [UInt8] = {
        let count = Int(255 * tableMaxGain * tableScale) + 2
        return (0..<count).map { UInt8(min(255, max(0, (softClip(Float($0) / tableScale / 255) * 255).rounded()))) }
    }()

    static func shade(_ byte: UInt8, gain: Float) -> UInt8 {
        shade(byte, gain: gain, table: clipTable)
    }

    static func shade<Table: RandomAccessCollection>(_ byte: UInt8, gain: Float, table: Table) -> UInt8 where Table.Element == UInt8, Table.Index == Int {
        guard gain > 1 else { return byte }
        let index = min(table.count - 1, Int(Float(byte) * min(gain, tableMaxGain) * tableScale))
        return max(byte, table[table.startIndex + index])
    }

    static func inside(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> SIMD3<Float>? {
        let area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
        guard abs(area) > 1e-8 else { return nil }
        let wa = ((b.x - p.x) * (c.y - p.y) - (c.x - p.x) * (b.y - p.y)) / area
        let wb = ((c.x - p.x) * (a.y - p.y) - (a.x - p.x) * (c.y - p.y)) / area
        let wc = 1 - wa - wb
        guard wa >= 0, wb >= 0, wc >= 0 else { return nil }
        return SIMD3<Float>(wa, wb, wc)
    }

    static func nearest(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> (weights: SIMD3<Float>, distance: Float) {
        if let weights = inside(p, a, b, c) { return (weights, 0) }
        func segment(_ start: SIMD2<Float>, _ end: SIMD2<Float>) -> (t: Float, distance: Float) {
            let edge = end - start
            let length = simd_length_squared(edge)
            let t = length > 1e-12 ? min(1, max(0, simd_dot(p - start, edge) / length)) : 0
            return (t, simd_distance(p, start + edge * t))
        }
        let ab = segment(a, b)
        let bc = segment(b, c)
        let ca = segment(c, a)
        if ab.distance <= bc.distance && ab.distance <= ca.distance {
            return (SIMD3<Float>(1 - ab.t, ab.t, 0), ab.distance)
        }
        if bc.distance <= ca.distance {
            return (SIMD3<Float>(0, 1 - bc.t, bc.t), bc.distance)
        }
        return (SIMD3<Float>(ca.t, 0, 1 - ca.t), ca.distance)
    }

    static func apply(context: CGContext, triangles: [Triangle]) -> Bool {
        let width = context.width
        let height = context.height
        guard width > 0, height > 0, context.bitsPerComponent == 8, context.bitsPerPixel == 32, let data = context.data else { return false }
        let rowBytes = context.bytesPerRow
        let pixels = data.bindMemory(to: UInt8.self, capacity: rowBytes * height)
        let size = SIMD2<Float>(Float(width), Float(height))
        var claimed = [Bool](repeating: false, count: width * height)
        clipTable.withUnsafeBufferPointer { table in
            claimed.withUnsafeMutableBufferPointer { mask in
                for pass in 0..<2 {
                    let slack: Float = pass == 0 ? 0 : edgeSlackPx
                    for triangle in triangles {
                        let a = triangle.a * size
                        let b = triangle.b * size
                        let c = triangle.c * size
                        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite, c.x.isFinite, c.y.isFinite else { continue }
                        let minX = max(0, Int(floor(min(a.x, b.x, c.x) - slack)))
                        let maxX = min(width - 1, Int(ceil(max(a.x, b.x, c.x) + slack)))
                        let minY = max(0, Int(floor(min(a.y, b.y, c.y) - slack)))
                        let maxY = min(height - 1, Int(ceil(max(a.y, b.y, c.y) + slack)))
                        guard minX <= maxX, minY <= maxY else { continue }
                        for y in minY...maxY {
                            for x in minX...maxX {
                                let index = y * width + x
                                if mask[index] { continue }
                                let p = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
                                let weights: SIMD3<Float>
                                if pass == 0 {
                                    guard let found = inside(p, a, b, c) else { continue }
                                    weights = found
                                } else {
                                    let found = nearest(p, a, b, c)
                                    guard found.distance <= slack else { continue }
                                    weights = found.weights
                                }
                                mask[index] = true
                                let gain = triangle.boostA * weights.x + triangle.boostB * weights.y + triangle.boostC * weights.z
                                guard gain.max() > 1.001 else { continue }
                                let offset = y * rowBytes + x * 4
                                pixels[offset] = shade(pixels[offset], gain: gain.x, table: table)
                                pixels[offset + 1] = shade(pixels[offset + 1], gain: gain.y, table: table)
                                pixels[offset + 2] = shade(pixels[offset + 2], gain: gain.z, table: table)
                            }
                        }
                    }
                }
            }
        }
        return true
    }

    static func apply(to page: CGImage, triangles: [Triangle]) -> CGImage? {
        let width = page.width
        let height = page.height
        guard width > 0, height > 0 else { return nil }
        let space = page.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(page, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard apply(context: context, triangles: triangles) else { return nil }
        return context.makeImage()
    }
}

enum MeshPhotoLoad: Equatable {
    case full
    case light

    static let lightCandidates = 120
    static let lightPhotos = 60

    static func forHeat(_ state: ProcessInfo.ThermalState) -> MeshPhotoLoad {
        state == .serious ? .light : .full
    }

    static func blocks(_ block: HeavyBuildGuard.Block?, thermal: ProcessInfo.ThermalState) -> HeavyBuildGuard.Block? {
        if block == .hot, forHeat(thermal) == .light { return nil }
        return block
    }

    var candidates: Int {
        switch self {
        case .full: return MeshPhotoTexturer.maxCandidates
        case .light: return Self.lightCandidates
        }
    }

    var photos: Int {
        switch self {
        case .full: return MeshPhotoTexturer.maxTextures
        case .light: return Self.lightPhotos
        }
    }

    var name: String {
        switch self {
        case .full: return "full"
        case .light: return "light"
        }
    }

    var levelsByViews: Bool {
        switch self {
        case .full: return true
        case .light: return false
        }
    }
}

enum MeshViewHeat {
    static let normalFps = 60
    static let warmFps = 30

    static func fps(_ state: ProcessInfo.ThermalState) -> Int {
        LidarHeatPlan.isHot(state) ? warmFps : normalFps
    }

    static func antialiasing(_ state: ProcessInfo.ThermalState) -> SCNAntialiasingMode {
        LidarHeatPlan.isHot(state) ? .multisampling2X : .multisampling4X
    }
}

enum MeshPhotoPacing {
    static let coolCheckSeconds: TimeInterval = 2
    static let bigFaces = 400_000
    static let bigPhotos = 300
    static let bigNominalPause: TimeInterval = 0.02
    static let bigScale: TimeInterval = 2

    static func isBig(faces: Int, photos: Int) -> Bool {
        faces > bigFaces || photos > bigPhotos
    }

    static func mustCool(_ state: ProcessInfo.ThermalState) -> Bool {
        state == .critical
    }

    static func pause(for state: ProcessInfo.ThermalState, big: Bool) -> TimeInterval {
        big ? max(bigNominalPause, pause(for: state) * bigScale) : pause(for: state)
    }

    static func pause(for state: ProcessInfo.ThermalState) -> TimeInterval {
        switch state {
        case .nominal:
            return 0
        case .fair:
            return 0.05
        case .serious:
            return 0.3
        case .critical:
            return 0.6
        @unknown default:
            return 0.3
        }
    }

    static func rest(isCancelled: () -> Bool, thermal: () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }, big: Bool = false, monitor: MeshPhotoTexturer.Monitor? = nil, sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> TimeInterval {
        if mustCool(thermal()), !isCancelled() {
            monitor?.startCooling()
            DiagnosticsLog.shared.record("Photo model paused for a hot phone to cool down", category: .state)
            while mustCool(thermal()), !isCancelled() {
                sleep(coolCheckSeconds)
            }
            monitor?.stopCooling()
            DiagnosticsLog.shared.record(isCancelled() ? "Photo model stopped while the phone was cooling down" : "Photo model goes on, the phone has cooled down", category: .state)
        }
        let seconds = pause(for: thermal(), big: big)
        guard seconds > 0, !isCancelled() else { return 0 }
        sleep(seconds)
        return seconds
    }
}
