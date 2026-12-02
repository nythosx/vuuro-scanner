import Foundation
import simd

@MainActor
final class WebTourAutoPublisher {
    static let shared = WebTourAutoPublisher()

    private var running: Set<String> = []

    func publish(captureURL: URL?) {
        guard let captureURL else { return }
        guard ModelQualitySettings.buildsOnPhone(UserDefaults.standard.string(forKey: ModelQualitySettings.key)) else {
            DiagnosticsLog.shared.record("Auto web tour skipped: the 3D model quality is set to build on a computer", category: .state)
            return
        }
        let key = captureURL.lastPathComponent
        guard !running.contains(key) else { return }
        running.insert(key)
        Task { @MainActor [weak self] in
            let outcome = await Self.run(captureURL: captureURL)
            self?.running.remove(key)
            switch outcome {
            case .success(let text):
                DiagnosticsLog.shared.record("Auto web tour: \(text)", category: .state)
            case .failure(let error):
                DiagnosticsLog.shared.record("Auto web tour not sent: \(error.localizedDescription)", category: .error)
            }
        }
    }

    private static func run(captureURL: URL) async -> Result<String, Error> {
        do {
            let manifest = try LidarCaptureLibrary.manifest(at: captureURL)
            guard let sessionId = manifest.sessionId else {
                throw PlainError(message: "the capture is not linked to a saved scan")
            }
            guard let token = ScanHistoryStore.shared.all().first(where: { $0.sessionId == sessionId })?.accessToken, !token.isEmpty else {
                throw PlainError(message: "the access token of this scan is not on this phone")
            }
            if MeshHoleFill.needsRun(captureURL: captureURL, manifest: manifest) {
                let fill = await Task.detached(priority: .utility) {
                    DepthMeshFusion.run(captureURL: captureURL, folder: MeshHoleFill.folder) { _ in }
                }.value
                switch fill {
                case .success:
                    try MeshHoleFill.markBuilt(captureURL: captureURL)
                case .failure(let error):
                    DiagnosticsLog.shared.record("Auto web tour: mesh holes not filled: \(error.localizedDescription)", category: .error)
                }
            }
            let built = try await Task.detached(priority: .utility) {
                try MeshSceneBuilder.build(captureURL: captureURL).get()
            }.value
            let loaded = try await Task.detached(priority: .utility) {
                try MeshFrameIndex.load(captureURL: captureURL).get()
            }.value
            let frames = loaded.frames.filter { $0.imageURL != nil }
            guard !frames.isEmpty else {
                throw PlainError(message: "the capture has no frame photos")
            }
            let resets = manifest.stats.poseResetEvents ?? []
            let inputs = built.parts.map {
                MeshPhotoTexturer.PartInput(vertices: $0.vertices, vertexCount: $0.vertexCount, faces: $0.faces, faceCount: $0.faceCount, classes: $0.classes, transform: $0.transform)
            }
            let usable: PoseResetRealigner.Outcome
            if resets.isEmpty {
                let plain = LidarPoseReset.usable(frames, resets: resets)
                usable = PoseResetRealigner.Outcome(frames: plain.frames, dropped: plain.dropped, realigned: 0)
            } else {
                usable = await Task.detached(priority: .utility) {
                    PoseResetRealigner.realign(frames: frames, resets: resets, meshPoints: PoseResetRealigner.meshPoints(inputs))
                }.value
            }
            let monitor = MeshPhotoTexturer.Monitor()
            let output = try await Task.detached(priority: .utility) {
                try MeshPhotoTexturer.texture(parts: inputs, frames: usable.frames, monitor: monitor).get()
            }.value
            let parts = zip(built.parts, output.parts).map { LidarModelGlb.Part(output: $0.1, transform: $0.0.transform) }
            let images = output.images
            let startView = LidarModelGlb.startView(
                cameraTransform: built.cameraNode.simdTransform,
                lookingToward: SIMD3<Float>(Float(built.center.x), Float(built.center.y), Float(built.center.z))
            )
            let boxes = DepthMeshFusion.loadBoxes(captureURL: captureURL)
            let rooms = LidarModelGlb.roomMarks(from: boxes.boxes)
            let encoded = try await Task.detached(priority: .utility) {
                try LidarModelGlb.encode(parts: parts, images: images, startView: startView, rooms: rooms).get()
            }.value
            let info = try await ScanServiceClient().uploadLidarModel(
                sessionId: sessionId,
                accessToken: token,
                glb: encoded.data,
                triangles: encoded.triangles,
                photos: encoded.photos,
                capture: captureURL.lastPathComponent
            ) { _ in }
            return .success("sent \(info.bytes) bytes, \(encoded.triangles) triangles for scan \(sessionId)")
        } catch {
            return .failure(error)
        }
    }
}
