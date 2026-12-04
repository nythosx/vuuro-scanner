import Foundation
import simd
import UIKit

@MainActor
final class WebTourAutoPublisher: ObservableObject {
    static let shared = WebTourAutoPublisher()

    enum Phase: Equatable {
        case working(String)
        case sent(String)
        case kept(String)
        case failed(String)
    }

    struct Status: Equatable {
        let capture: String
        var phase: Phase

        var isWorking: Bool {
            if case .working = phase { return true }
            return false
        }
    }

    struct Request: Equatable {
        let captureURL: URL
        let planRooms: Int
    }

    @Published private(set) var status: Status?
    @Published private(set) var workingHidden = false
    private var running: Set<String> = []
    private var lastRequest: Request?

    static let lockName = "the web tour 3D build"
    static let coolDownSeconds: UInt64 = 180
    static let captureWaitSeconds: UInt64 = 1800

    func publish(captureURL: URL?, planRooms: Int) {
        guard let captureURL else { return }
        guard ModelQualitySettings.buildsOnPhone(UserDefaults.standard.string(forKey: ModelQualitySettings.key)) else {
            DiagnosticsLog.shared.record("Auto web tour skipped: the 3D model quality is set to build on a computer", category: .state)
            return
        }
        let request = Request(captureURL: captureURL, planRooms: planRooms)
        let key = captureURL.lastPathComponent
        guard !running.contains(key) else { return }
        running.insert(key)
        lastRequest = request
        workingHidden = false
        status = Status(capture: key, phase: .working("Getting the web tour 3D model ready"))
        let monitor = MeshPhotoTexturer.Monitor()
        let background = BackgroundWork()
        let work = Task { @MainActor [weak self] () -> Result<String, Error> in
            guard let self else { return .failure(CancellationError()) }
            return await self.run(request, monitor: monitor)
        }
        background.begin(name: "Web tour 3D model") {
            monitor.cancel()
            work.cancel()
        }
        Task { @MainActor [weak self] in
            let outcome = await work.value
            let expired = background.expired
            background.end()
            guard let self else { return }
            self.running.remove(key)
            switch outcome {
            case .success(let text):
                DiagnosticsLog.shared.record("Auto web tour: \(text)", category: .state)
            case .failure(let error):
                let message: String
                if let later = error as? BuildLaterError {
                    message = later.message
                } else if error is CancellationError || expired {
                    message = "The web tour 3D model stopped because the app was in the background too long."
                } else {
                    message = "The web tour 3D model was not sent: \(error.localizedDescription)"
                }
                self.status = Status(capture: key, phase: .failed(message))
                DiagnosticsLog.shared.record("Auto web tour not sent: \(expired ? "background time ran out" : error.localizedDescription)", category: .error)
            }
        }
    }

    func retry() {
        guard let lastRequest, case .failed = status?.phase else { return }
        publish(captureURL: lastRequest.captureURL, planRooms: lastRequest.planRooms)
    }

    func dismiss() {
        guard let status else { return }
        if case .working = status.phase {
            workingHidden = true
            return
        }
        self.status = nil
    }

    private func show(_ text: String, capture: String) {
        status = Status(capture: capture, phase: .working(text))
    }

    static let stepPrefix = "auto web tour"

    private func checkPhone(before step: String, capture: String) async throws {
        CrashWatch.shared.replaceSteps(prefix: Self.stepPrefix, with: "\(Self.stepPrefix), \(step)")
        var captureWait: UInt64 = 0
        while CaptureActivity.isRunning {
            guard captureWait < Self.captureWaitSeconds else {
                DiagnosticsLog.shared.record("Auto web tour stopped waiting: a capture still runs before \(step)", category: .state)
                throw BuildLaterError(message: "\(HeavyBuildGuard.later) Tap Retry when the capture is finished.")
            }
            if captureWait == 0 {
                DiagnosticsLog.shared.record("Auto web tour waits: a capture is running before \(step)", category: .state)
            }
            show("Waiting for the capture to finish before \(step)", capture: capture)
            try await Task.sleep(nanoseconds: 5_000_000_000)
            captureWait += 5
        }
        var waited: UInt64 = 0
        while let block = HeavyBuildGuard.current() {
            switch block {
            case .lowMemory:
                DiagnosticsLog.shared.record("Auto web tour waits: \(block.text) before \(step)", category: .error)
                throw BuildLaterError(message: "\(HeavyBuildGuard.later) Close any open 3D view, then tap Retry.")
            case .hot:
                guard waited < Self.coolDownSeconds else {
                    DiagnosticsLog.shared.record("Auto web tour waits: \(block.text) before \(step)", category: .error)
                    throw BuildLaterError(message: "\(HeavyBuildGuard.later) Let the phone cool down and tap Retry.")
                }
                show("Waiting for the phone to cool down before \(step)", capture: capture)
                try await Task.sleep(nanoseconds: 10_000_000_000)
                waited += 10
            }
        }
    }

    private func run(_ request: Request, monitor: MeshPhotoTexturer.Monitor) async -> Result<String, Error> {
        let captureURL = request.captureURL
        let capture = captureURL.lastPathComponent
        var lockId: UUID?
        defer {
            if let lockId { HeavyBuildLock.shared.release(lockId) }
            CrashWatch.shared.finishSteps(prefix: Self.stepPrefix, name: "the auto web tour build")
        }
        do {
            let manifest = try LidarCaptureLibrary.manifest(at: captureURL)
            guard let sessionId = manifest.sessionId else {
                throw PlainError(message: "the capture is not linked to a saved scan")
            }
            guard let token = ScanHistoryStore.shared.all().first(where: { $0.sessionId == sessionId })?.accessToken, !token.isEmpty else {
                throw PlainError(message: "the access token of this scan is not on this phone")
            }
            let boxes = DepthMeshFusion.loadBoxes(captureURL: captureURL)
            let captureRooms = boxes.boxes.filter { $0.kind == "floor" }.count
            if let reason = WebTourModelOwners.keepReason(sessionId: sessionId, capture: capture, captureRooms: captureRooms, planRooms: request.planRooms) {
                status = Status(capture: capture, phase: .kept(reason))
                return .success("kept the model of scan \(sessionId): \(reason)")
            }
            lockId = try await HeavyBuildLock.shared.acquire(Self.lockName) { holder in
                show("Waiting for \(holder) to finish", capture: capture)
            }
            if MeshHoleFill.needsRun(captureURL: captureURL, manifest: manifest) {
                try await checkPhone(before: "filling holes in the mesh", capture: capture)
                show("Filling holes in the mesh", capture: capture)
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
            try await checkPhone(before: "building the mesh", capture: capture)
            show("Building the 3D mesh", capture: capture)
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
            try await checkPhone(before: "building the photo texture", capture: capture)
            show("Building the photo texture", capture: capture)
            let poll = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.show("Building the photo texture \(Int((monitor.fraction * 100).rounded()))%", capture: capture)
                    do {
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    } catch {
                        return
                    }
                }
            }
            let texture = await Task.detached(priority: .utility) {
                MeshPhotoTexturer.texture(parts: inputs, frames: usable.frames, monitor: monitor, streaming: true)
            }.value
            poll.cancel()
            let output = try texture.get()
            try Task.checkCancellation()
            let parts = zip(built.parts, output.parts).map { LidarModelGlb.Part(output: $0.1, transform: $0.0.transform) }
            let startView = LidarModelGlb.startView(
                cameraTransform: built.cameraNode.simdTransform,
                lookingToward: SIMD3<Float>(Float(built.center.x), Float(built.center.y), Float(built.center.z))
            )
            let rooms = LidarModelGlb.roomMarks(from: boxes.boxes)
            try await checkPhone(before: "writing the web file", capture: capture)
            show("Writing the web file", capture: capture)
            let encoded = try await Task.detached(priority: .utility) {
                try LidarModelGlb.encode(parts: parts, sources: output.photoSources, startView: startView, rooms: rooms, removeFragments: true).get()
            }.value
            show("Sending to the web tour", capture: capture)
            let info = try await ScanServiceClient().uploadLidarModel(
                sessionId: sessionId,
                accessToken: token,
                glb: encoded.data,
                triangles: encoded.triangles,
                photos: encoded.photos,
                capture: capture
            ) { [weak self] fraction in
                self?.show("Sending to the web tour \(Int((fraction * 100).rounded()))%", capture: capture)
            }
            WebTourModelOwners.set(capture, for: sessionId)
            status = Status(capture: capture, phase: .sent(MeshViewer.sentNote(bytes: info.bytes, triangles: encoded.triangles, photos: encoded.photos)))
            return .success("sent \(info.bytes) bytes, \(encoded.triangles) triangles for scan \(sessionId)")
        } catch {
            return .failure(error)
        }
    }
}

@MainActor
final class BackgroundWork {
    private var id: UIBackgroundTaskIdentifier = .invalid
    private(set) var expired = false

    func begin(name: String, onExpire: @escaping @MainActor () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                self?.expired = true
                onExpire()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
