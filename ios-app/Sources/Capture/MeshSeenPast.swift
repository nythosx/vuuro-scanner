import Foundation
import simd

enum MeshSeenPast {
    static let nearestM: Float = 0.3
    static let farthestM: Float = 5
    static let maxViews = 300

    struct View {
        let view: simd_float4x4
        let width: Float
        let height: Float
        let fx: Float
        let fy: Float
        let cx: Float
        let cy: Float
        let depth: [UInt16]
        let depthWidth: Int
        let depthHeight: Int
    }

    static func views(captureURL: URL) -> [View] {
        switch MeshFrameIndex.load(captureURL: captureURL) {
        case .success(let loaded):
            let withDepth = loaded.frames.filter { $0.depthURL != nil }
            let step = max(1, Int((Double(withDepth.count) / Double(maxViews)).rounded(.up)))
            let views = stride(from: 0, to: withDepth.count, by: step).compactMap { view(withDepth[$0]) }
            if views.isEmpty {
                DiagnosticsLog.shared.record("Mesh planes: none of the \(loaded.frames.count) capture frames has readable depth, so the wall behind furniture is left open and door boxes are not checked", category: .state)
            }
            return views
        case .failure(let error):
            DiagnosticsLog.shared.record("Mesh planes: the capture frames could not be read, so the wall behind furniture is not filled: \(error.localizedDescription)", category: .error)
            return []
        }
    }

    static func view(_ frame: MeshFrame) -> View? {
        guard let url = frame.depthURL, frame.depthWidth > 0, frame.depthHeight > 0, frame.imageWidth > 0, frame.imageHeight > 0 else { return nil }
        let count = frame.depthWidth * frame.depthHeight
        guard let data = FileManager.default.contents(atPath: url.path), data.count >= count * 2 else { return nil }
        var values = [UInt16](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return View(
            view: frame.cameraTransform.inverse,
            width: Float(frame.imageWidth),
            height: Float(frame.imageHeight),
            fx: frame.fx,
            fy: frame.fy,
            cx: frame.cx,
            cy: frame.cy,
            depth: values,
            depthWidth: frame.depthWidth,
            depthHeight: frame.depthHeight
        )
    }

    static func counts(_ points: [SIMD3<Float>], views: [View]) -> [MeshPlaneFill.SeenPast] {
        var counts = [MeshPlaneFill.SeenPast](repeating: MeshPlaneFill.SeenPast(through: 0, hit: 0), count: points.count)
        for camera in views {
            for (index, point) in points.enumerated() {
                let local = camera.view * SIMD4<Float>(point, 1)
                let along = -local.z
                guard along >= nearestM, along <= farthestM else { continue }
                let u = camera.fx * local.x / along + camera.cx
                let v = -camera.fy * local.y / along + camera.cy
                guard u >= 0, v >= 0, u < camera.width, v < camera.height else { continue }
                let du = min(max(Int(u * Float(camera.depthWidth) / camera.width), 0), camera.depthWidth - 1)
                let dv = min(max(Int(v * Float(camera.depthHeight) / camera.height), 0), camera.depthHeight - 1)
                let millimeters = camera.depth[dv * camera.depthWidth + du]
                guard millimeters > 0 else { continue }
                let measured = Float(millimeters) / 1000
                let slack = 0.1 + 0.03 * along
                if measured - along > slack {
                    counts[index].through += 1
                } else if abs(measured - along) <= slack {
                    counts[index].hit += 1
                }
            }
        }
        return counts
    }
}
