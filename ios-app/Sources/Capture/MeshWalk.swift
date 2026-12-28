import Foundation

enum MeshWalk {
    static let eyeHeightM: Float = 1.5
    static let reachM: Float = 14
    static let wallGapM: Float = 0.8
    static let stepM: Float = 0.35
    static let nearBackM: Float = 0.7
    static let nearAboveM: Float = 0.3
    static let nearDropM: Float = 4
    static let floorNormalY: Float = 0.7
    static let fieldOfViewDefault: Float = 65
    static let fieldOfViewMin: Float = 22
    static let fieldOfViewMax: Float = 95
    static let maxPitch: Float = 1.45
    static let startPitch: Float = -0.1
    static let yawGain: Float = 2
    static let pitchGain: Float = 3
    static let lookSteps = 16
    static let clearanceRays = 8
    static let glideSeconds: Double = 0.55
    static let ringHoldSeconds: Double = 0.7
    static let ringLiftM: Float = 0.012

    struct Pose: Equatable {
        var stand: SIMD3<Float>
        var yaw: Float
        var pitch: Float

        var eye: SIMD3<Float> { SIMD3<Float>(stand.x, stand.y + MeshWalk.eyeHeightM, stand.z) }
    }

    struct SurfaceHit: Equatable {
        var point: SIMD3<Float>
        var normal: SIMD3<Float>
        var distance: Float
        var furniture: Bool
    }

    static func forward(yaw: Float, pitch: Float) -> SIMD3<Float> {
        let level: Float = cos(pitch)
        return SIMD3<Float>(-sin(yaw) * level, sin(pitch), -cos(yaw) * level)
    }

    static func yaw(looking direction: SIMD3<Float>) -> Float? {
        let flat: Float = (direction.x * direction.x + direction.z * direction.z).squareRoot()
        guard flat.isFinite, flat > 1e-4 else { return nil }
        return atan2(-direction.x, -direction.z)
    }

    static func clampedPitch(_ pitch: Float) -> Float {
        min(max(pitch, -maxPitch), maxPitch)
    }

    static func clampedFieldOfView(_ degrees: Float) -> Float {
        guard degrees.isFinite else { return fieldOfViewDefault }
        return min(max(degrees, fieldOfViewMin), fieldOfViewMax)
    }

    static let portraitFieldOfViewMax: Float = 100

    static func viewFieldOfView(_ degrees: Float, aspect: Float) -> Float {
        let base = clampedFieldOfView(degrees)
        guard aspect.isFinite, aspect > 0, aspect < 1 else { return base }
        let wide = 2 * atan(tan(base * Float.pi / 360) / aspect) * 180 / Float.pi
        return min(max(base, wide), max(base, portraitFieldOfViewMax))
    }

    static func radiansPerPoint(fieldOfViewDeg: Float, viewHeight: Float) -> Float {
        let height: Float = max(viewHeight, 1)
        let degrees = fieldOfViewDeg.isFinite ? min(max(fieldOfViewDeg, fieldOfViewMin), max(fieldOfViewMax, portraitFieldOfViewMax)) : fieldOfViewDefault
        return degrees * Float.pi / 180 / height
    }

    static func looked(_ pose: Pose, dragX: Float, dragY: Float, radiansPerPoint: Float) -> Pose {
        var next = pose
        next.yaw = pose.yaw + dragX * radiansPerPoint * yawGain
        next.pitch = clampedPitch(pose.pitch + dragY * radiansPerPoint * pitchGain)
        return next
    }

    static func isFloor(_ normal: SIMD3<Float>) -> Bool {
        let length: Float = (normal * normal).sum().squareRoot()
        guard length.isFinite, length > 1e-6 else { return false }
        return normal.y / length >= floorNormalY
    }

    static func lowestFloor(_ hits: [SurfaceHit]) -> Float? {
        hits.filter { isFloor($0.normal) && $0.point.y.isFinite }.map { $0.point.y }.min()
    }

    static func stand(for hit: SurfaceHit, standY: Float, camera: SIMD3<Float>, floorBelow: (SIMD3<Float>) -> Float?) -> SIMD3<Float>? {
        guard hit.point.x.isFinite, hit.point.y.isFinite, hit.point.z.isFinite, hit.distance <= reachM * 2 else { return nil }
        if !hit.furniture, isFloor(hit.normal), abs(hit.point.y - standY) <= stepM {
            return hit.point
        }
        var toward = SIMD2<Float>(camera.x - hit.point.x, camera.z - hit.point.z)
        let length: Float = (toward.x * toward.x + toward.y * toward.y).squareRoot()
        if length > 1e-6 {
            toward /= length
        }
        let origin = SIMD3<Float>(hit.point.x + toward.x * nearBackM, hit.point.y + nearAboveM, hit.point.z + toward.y * nearBackM)
        guard let y = floorBelow(origin), y.isFinite else { return nil }
        return SIMD3<Float>(origin.x, y, origin.z)
    }

    static let backMarginM: Float = 0.05

    static func clearance(_ stand: SIMD3<Float>, allowed: (SIMD3<Float>) -> Bool = { _ in true }, distance: (SIMD3<Float>, SIMD3<Float>) -> Float?) -> SIMD3<Float> {
        var eye = SIMD3<Float>(stand.x, stand.y + eyeHeightM, stand.z)
        for _ in 0..<2 {
            var moved = false
            for index in 0..<clearanceRays {
                let angle = Float(index) * 2 * Float.pi / Float(clearanceRays)
                let direction = SIMD3<Float>(cos(angle), 0, sin(angle))
                guard let gap = distance(eye, direction), gap < wallGapM else { continue }
                var push = wallGapM - gap
                if let behind = distance(eye, -direction) {
                    push = min(push, max(0, behind - backMarginM))
                }
                let next = eye - direction * push
                guard push > 1e-4, allowed(SIMD3<Float>(next.x, stand.y, next.z)) else { continue }
                eye = next
                moved = true
            }
            if !moved { break }
        }
        return SIMD3<Float>(eye.x, stand.y, eye.z)
    }

    static func openYaw(stand: SIMD3<Float>, far: Float, distance: (SIMD3<Float>, SIMD3<Float>) -> Float?) -> Float {
        let eye = SIMD3<Float>(stand.x, stand.y + eyeHeightM, stand.z)
        var best: (yaw: Float, room: Float) = (0, -1)
        for step in 0..<lookSteps {
            let yaw = Float(step) * 2 * Float.pi / Float(lookSteps)
            let room = distance(eye, SIMD3<Float>(-sin(yaw), 0, -cos(yaw))) ?? far
            if room > best.room {
                best = (yaw, room)
            }
        }
        return best.yaw
    }

    static func ringScale(distance: Float) -> Float {
        guard distance.isFinite else { return 1 }
        return min(max(distance * 0.22, 0.7), 2.6)
    }
}
