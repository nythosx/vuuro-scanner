import ARKit
import simd

struct ScanCoverageDepthPoint: Equatable, Sendable {
    let world: SIMD3<Float>
    let depth: Float
}

enum ScanCoverageDepth {
    static let columns = 48
    static let rows = 36
    static let minDepthM: Float = 0.2
    static let maxDepthM: Float = 4.0
    static let jumpBaseM: Float = 0.08
    static let jumpPerMetre: Float = 0.05
    static let floorBelowCameraM: Float = 0.8
    static let ceilingAboveCameraM: Float = 0.3
    static let minConfidence: UInt8 = 1

    static func faces(frame: ARFrame) -> [ScanCoverageFace]? {
        guard let depthData = frame.sceneDepth ?? frame.smoothedSceneDepth else { return nil }
        let camera = frame.camera
        let resolution = camera.imageResolution
        guard resolution.width > 0, resolution.height > 0 else { return nil }
        guard let points = Self.points(
            depthMap: depthData.depthMap,
            confidenceMap: depthData.confidenceMap,
            intrinsics: camera.intrinsics,
            imageWidth: Float(resolution.width),
            imageHeight: Float(resolution.height),
            cameraTransform: camera.transform
        ) else { return nil }
        let position = SIMD3<Float>(camera.transform.columns.3.x, camera.transform.columns.3.y, camera.transform.columns.3.z)
        let result = faces(points: points, columns: columns, rows: rows, camera: position)
        return result.isEmpty ? nil : result
    }

    static func points(depthMap: CVPixelBuffer, confidenceMap: CVPixelBuffer?, intrinsics: simd_float3x3, imageWidth: Float, imageHeight: Float, cameraTransform: simd_float4x4) -> [ScanCoverageDepthPoint?]? {
        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0 else { return nil }
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let depthBase = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let depthRowBytes = CVPixelBufferGetBytesPerRow(depthMap)

        var confidenceBase: UnsafeMutableRawPointer?
        var confidenceRowBytes = 0
        var confidenceLocked = false
        if let confidenceMap,
           CVPixelBufferGetPixelFormatType(confidenceMap) == kCVPixelFormatType_OneComponent8,
           CVPixelBufferGetWidth(confidenceMap) == width,
           CVPixelBufferGetHeight(confidenceMap) == height {
            CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
            confidenceLocked = true
            confidenceBase = CVPixelBufferGetBaseAddress(confidenceMap)
            confidenceRowBytes = CVPixelBufferGetBytesPerRow(confidenceMap)
        }
        defer {
            if confidenceLocked, let confidenceMap { CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly) }
        }

        let scaleX = Float(width) / imageWidth
        let scaleY = Float(height) / imageHeight
        let fx = intrinsics.columns.0.x * scaleX
        let fy = intrinsics.columns.1.y * scaleY
        let cx = intrinsics.columns.2.x * scaleX
        let cy = intrinsics.columns.2.y * scaleY
        guard fx > 0, fy > 0 else { return nil }

        var result: [ScanCoverageDepthPoint?] = []
        result.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let y = min(height - 1, Int((Float(row) + 0.5) * Float(height) / Float(rows)))
            for column in 0..<columns {
                let x = min(width - 1, Int((Float(column) + 0.5) * Float(width) / Float(columns)))
                if let confidenceBase {
                    let confidence = confidenceBase.load(fromByteOffset: y * confidenceRowBytes + x, as: UInt8.self)
                    if confidence < minConfidence {
                        result.append(nil)
                        continue
                    }
                }
                let depth = depthBase.load(fromByteOffset: y * depthRowBytes + x * 4, as: Float32.self)
                guard depth.isFinite, depth >= minDepthM, depth <= maxDepthM else {
                    result.append(nil)
                    continue
                }
                let u = Float(x) + 0.5
                let v = Float(y) + 0.5
                let local = SIMD4<Float>((u - cx) * depth / fx, -(v - cy) * depth / fy, -depth, 1)
                let world = cameraTransform * local
                result.append(ScanCoverageDepthPoint(world: SIMD3<Float>(world.x, world.y, world.z), depth: depth))
            }
        }
        return result
    }

    static func faces(points: [ScanCoverageDepthPoint?], columns: Int, rows: Int, camera: SIMD3<Float>) -> [ScanCoverageFace] {
        guard columns > 1, rows > 1, points.count == columns * rows else { return [] }
        var result: [ScanCoverageFace] = []
        result.reserveCapacity((columns - 1) * (rows - 1) * 2)
        func at(_ column: Int, _ row: Int) -> ScanCoverageDepthPoint? {
            points[row * columns + column]
        }
        for row in 0..<(rows - 1) {
            for column in 0..<(columns - 1) {
                let topLeft = at(column, row)
                let topRight = at(column + 1, row)
                let bottomLeft = at(column, row + 1)
                let bottomRight = at(column + 1, row + 1)
                for corners in [[topLeft, bottomLeft, bottomRight], [topLeft, bottomRight, topRight]] {
                    guard let a = corners[0], let b = corners[1], let c = corners[2], connected([a, b, c]) else { continue }
                    append(a.world, b.world, c.world, camera: camera, to: &result)
                }
            }
        }
        return result
    }

    static func connected(_ points: [ScanCoverageDepthPoint]) -> Bool {
        let depths = points.map(\.depth)
        guard let nearest = depths.min(), let farthest = depths.max() else { return false }
        return farthest - nearest <= jumpBaseM + jumpPerMetre * nearest
    }

    static func classify(center: SIMD3<Float>, normalY: Float, cameraY: Float) -> UInt8 {
        if normalY >= ScanCoverageGrid.upNormalMin {
            return center.y < cameraY - floorBelowCameraM ? ScanCoverageGrid.floorClass : ScanCoverageGrid.tableClass
        }
        if normalY <= -ScanCoverageGrid.upNormalMin {
            return center.y > cameraY + ceilingAboveCameraM ? ScanCoverageGrid.ceilingClass : 0
        }
        if abs(normalY) <= ScanCoverageGrid.sideNormalMax {
            return ScanCoverageGrid.wallClass
        }
        return 0
    }

    private static func append(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, camera: SIMD3<Float>, to result: inout [ScanCoverageFace]) {
        var normal = simd_cross(b - a, c - a)
        let length = simd_length(normal)
        guard length > 0, length.isFinite else { return }
        normal /= length
        let center = (a + b + c) / 3
        if simd_dot(normal, camera - center) < 0 { normal = -normal }
        let classification = classify(center: center, normalY: normal.y, cameraY: camera.y)
        result.append(ScanCoverageFace(center: center, normalY: normal.y, classification: classification))
        let longest = max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
        if longest > ScanCoverageGrid.cellM {
            for corner in [a, b, c] {
                result.append(ScanCoverageFace(center: corner + (center - corner) * 0.1, normalY: normal.y, classification: classification))
            }
        }
    }
}
