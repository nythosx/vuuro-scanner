import ARKit
import Combine
import Foundation
import RoomPlan
import UIKit
import simd

@MainActor
final class MultiRoomCaptureCoordinator: NSObject, ObservableObject {
    enum State: Equatable {
        case scanning
        case roomFinished(roomAvailable: Bool)
        case failed(String, partialRoomAvailable: Bool)
        case merging
        case unitFinished
        case mergeFailed(String)
        case mergeTimedOut
        case mergeCancelled
    }

    private struct MergeTimeoutError: Error {}

    static let roomCountWarningThreshold = 8

    @Published private(set) var state: State = .scanning {
        didSet {
            DiagnosticsLog.shared.record("Multi-room capture state -> \(state)", category: .state)
        }
    }

    @Published private(set) var liveStats: CaptureLiveStats = .empty
    @Published private(set) var capturedRooms: [CapturedRoom] = []
    @Published private(set) var roomTypeConfirmations: [RoomTypeConfirmation?] = []
    @Published private(set) var completionStatus: RoomCompletionStatus = .scanning
    @Published private(set) var lookCheck = LookUpDownCheck()
    @Published private(set) var roomPlanTip: String?
    @Published private(set) var floorChange: FloorChangeCheck.Direction?
    private var floorChangeCheck = FloorChangeCheck()

    private var completionEstimator = RoomCompletionEstimator()

    @Published private(set) var isApproachingSizeLimit = false {
        didSet {
            guard oldValue != isApproachingSizeLimit else { return }
            DiagnosticsLog.shared.record("Room size warning (multi-room) -> \(isApproachingSizeLimit)", category: .state)
        }
    }

    @Published private(set) var liveRoomTypeGuess: RoomTypeClassifier.Guess?
    @Published private(set) var hasAnsweredRoomType: Bool = false
    private(set) var roomTypeConfirmation: String?
    private(set) var roomTypeConfirmedForGuessType: String?
    private(set) var roomCustomName: String?

    var needsRoomName: Bool {
        RoomNamePrompt.isNeeded(answered: hasAnsweredRoomType, confirmation: roomTypeConfirmation)
    }

    var roomTypeConfirmationForExport: RoomTypeConfirmation? {
        roomTypeConfirmation.map { RoomTypeConfirmation(value: $0, answeredForGuessType: roomTypeConfirmedForGuessType, customName: roomCustomName) }
    }

    func nameRoom(_ name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !trimmed.isEmpty else { return }
        roomTypeConfirmation = "other"
        roomCustomName = trimmed
        roomTypeConfirmedForGuessType = liveRoomTypeGuess?.type
        liveUpdateThrottle.markRoomTypeAnswered()
        hasAnsweredRoomType = true
        DiagnosticsLog.shared.record("Room named (multi-room): \(trimmed)", category: .info)
    }

    func confirmRoomTypeGuess() {
        roomCustomName = nil
        roomTypeConfirmation = liveRoomTypeGuess?.type
        roomTypeConfirmedForGuessType = liveRoomTypeGuess?.type
        liveUpdateThrottle.markRoomTypeAnswered()
        hasAnsweredRoomType = true
        DiagnosticsLog.shared.record("Room type confirmed (multi-room): \(liveRoomTypeGuess?.type ?? "nil")", category: .info)
    }

    func rejectRoomTypeGuess(correctedTo type: String?) {
        roomCustomName = nil
        roomTypeConfirmation = type
        roomTypeConfirmedForGuessType = liveRoomTypeGuess?.type
        liveUpdateThrottle.markRoomTypeAnswered()
        hasAnsweredRoomType = true
        DiagnosticsLog.shared.record("Room type corrected (multi-room): guess=\(liveRoomTypeGuess?.type ?? "nil") -> \(type ?? "nil")", category: .info)
    }

    private(set) var pendingPartialRoom: CapturedRoom?
    private var pendingPartialRoomWalkPath: [[Double]] = []
    private(set) var mergedStructure: CapturedStructure?
    private(set) var roomWalkPaths: [[[Double]]] = []
    private(set) var roomEntryDoorways: [[Double]?] = []
    private(set) var roomHeadroomShares: [Double?] = []
    private(set) var roomHeadroomGrids: [HeadroomGrid?] = []
    private var currentEntryDoorway: [Double]?
    @Published private(set) var hitSceneSizeLimit = false
    private(set) var roomFloors: [String] = []
    var currentFloor: String = ""
    private var currentRoomWalkPath: [[Double]] = []
    nonisolated(unsafe) private var walkPathTask: Task<Void, Never>?
    private static let walkPathSampleIntervalNanoseconds: UInt64 = 500_000_000
    private static let walkPathMaxPoints = 400

    let lidarRecorder = LidarCaptureRecorder()

    static let mergeTimeoutSeconds: Double = 45
    nonisolated(unsafe) private var mergeTask: Task<Void, Never>?
    nonisolated(unsafe) private var heartbeatTask: Task<Void, Never>?

    deinit {
        walkPathTask?.cancel()
        mergeTask?.cancel()
        heartbeatTask?.cancel()
        cameraFindTask?.cancel()
    }

    let arSession = ARSession()
    private var captureSession: RoomCaptureSession?
    private let liveUpdateThrottle = RoomLiveUpdateThrottle()
    private let viewDelegate = RoomCaptureScreenViewDelegate()
    private var pendingRun = false
    private var isRunning = false
    private let interruption = RoomInterruptionWatch()
    private var interruptedParts: [CapturedRoom] = []
    private var resumeWhenBack = false
    private var finishRequested = false
    private var finishHandled = false
    private var resumes = 0
    private var cameraWatchdog: Task<Void, Never>?
    @Published private(set) var cameraFeedMissing = false

    enum CameraPause: Equatable {
        case running
        case saving
        case paused
        case finding
        case found
        case lost
    }

    @Published private(set) var cameraPause: CameraPause = .running
    @Published private(set) var buildingRoom = false
    @Published private(set) var pauseWarning: PauseReturnCheck.Warning?
    private var pausedMap: ARWorldMap?
    private var pausedLight: Double?
    private var pausedPosition: SIMD3<Float>?
    nonisolated(unsafe) private var cameraFindTask: Task<Void, Never>?
    static let cameraFindSeconds: Double = 45

    lazy var captureView: RoomCaptureView = {
        let view = RoomCaptureView(frame: .zero, arSession: arSession)
        view.delegate = viewDelegate
        view.captureSession.delegate = self
        captureSession = view.captureSession
        return view
    }()

    func captureViewWindowDidChange() {
        runIfReady()
    }

    func tearDownIfDetached() {
        guard captureView.window == nil else { return }
        cameraWatchdog?.cancel()
        cameraFindTask?.cancel()
        pendingRun = false
        stopWalkPathTracking()
        lidarRecorder.stop()
        if isRunning {
            isRunning = false
            captureSession?.stop(pauseARSession: false)
        }
        arSession.pause()
        interruption.end()
        resumeWhenBack = false
        interruptedParts = []
        UIApplication.shared.isIdleTimerDisabled = false
        DiagnosticsLog.shared.record("Multi-room capture view left the screen, capture session stopped and AR session paused", category: .state)
    }

    private func runIfReady() {
        guard pendingRun, captureView.window != nil, let captureSession else { return }
        pendingRun = false
        isRunning = true
        logTrackingAndMapping(label: "before captureSession.run")
        DiagnosticsLog.shared.record("Multi-room capture session running (view is on screen)", category: .state)
        captureSession.run(configuration: RoomCaptureSession.Configuration())
        logTrackingAndMapping(label: "after captureSession.run")
        startCameraWatchdog()
    }

    private func logTrackingAndMapping(label: String) {
        let tracking = arSession.currentFrame.map { String(describing: $0.camera.trackingState) } ?? "no current frame"
        let mapping = arSession.currentFrame.map { String(describing: $0.worldMappingStatus) } ?? "no current frame"
        DiagnosticsLog.shared.record("AR state \(label): tracking=\(tracking), mapping=\(mapping)", category: .state)
    }

    func saveWorldMap(sessionId: String, groupId: String) async {
        if let pausedMap {
            DiagnosticsLog.shared.record("World map saved from the pause, the camera was off", category: .state)
            _ = WorldMapStore.shared.save(pausedMap, sessionId: sessionId, groupId: groupId)
            return
        }
        guard arSession.currentFrame != nil else {
            DiagnosticsLog.shared.record("World map save skipped: no current AR frame", category: .info)
            return
        }
        let status = arSession.currentFrame?.worldMappingStatus
        DiagnosticsLog.shared.record("World mapping status before save: \(String(describing: status))", category: .state)
        guard status == .mapped || status == .extending else {
            DiagnosticsLog.shared.record("World map save skipped: mapping status is \(String(describing: status))", category: .info)
            return
        }
        do {
            let map = try await currentWorldMap()
            _ = WorldMapStore.shared.save(map, sessionId: sessionId, groupId: groupId)
        } catch {
            DiagnosticsLog.shared.record("World map save failed: \(error.localizedDescription)", category: .error)
        }
    }

    private func currentWorldMap() async throws -> ARWorldMap {
        let session = arSession
        return try await withCheckedThrowingContinuation { continuation in
            session.getCurrentWorldMap { map, error in
                if let map {
                    continuation.resume(returning: map)
                } else {
                    continuation.resume(throwing: error ?? PlainError(message: "ARKit returned no world map"))
                }
            }
        }
    }

    func pauseCamera(keepFor scan: (sessionId: String, groupId: String)?) async {
        guard cameraPause == .running else { return }
        let status = arSession.currentFrame?.worldMappingStatus
        guard status == .mapped || status == .extending else {
            DiagnosticsLog.shared.record("Camera kept on during the pause: mapping status is \(status.map { String(describing: $0) } ?? "no current frame"), so the place could not be found again after", category: .state)
            return
        }
        cameraPause = .saving
        let frame = arSession.currentFrame
        pausedLight = frame?.lightEstimate.map { Double($0.ambientIntensity) }
        pausedPosition = frame.map { SIMD3<Float>($0.camera.transform.columns.3.x, $0.camera.transform.columns.3.y, $0.camera.transform.columns.3.z) }
        do {
            let map = try await currentWorldMap()
            pausedMap = map
            if let scan {
                switch WorldMapStore.shared.save(map, sessionId: scan.sessionId, groupId: scan.groupId) {
                case .success:
                    DiagnosticsLog.shared.record("Pause map also saved on the phone for scan \(scan.sessionId), so Continue scan can find the place if the app is closed", category: .state)
                case .failure(let error):
                    DiagnosticsLog.shared.record("Pause map could not be saved on the phone: \(error.localizedDescription)", category: .error)
                }
            } else {
                DiagnosticsLog.shared.record("Pause map kept in memory only: the scan is not on the server yet", category: .state)
            }
            arSession.pause()
            UIApplication.shared.isIdleTimerDisabled = false
            cameraPause = .paused
            DiagnosticsLog.shared.record("Camera off for the pause, map kept with \(map.anchors.count) anchor(s) and \(map.rawFeaturePoints.points.count) feature point(s), light \(pausedLight.map { String(format: "%.0f", $0) } ?? "unknown") lm", category: .state)
        } catch {
            DiagnosticsLog.shared.record("Camera kept on during the pause: the map could not be saved, \(error.localizedDescription)", category: .error)
            cameraPause = .running
        }
    }

    func resumeCamera() {
        guard let map = pausedMap, cameraPause == .paused || cameraPause == .lost else { return }
        cameraPause = .finding
        pauseWarning = nil
        let lightAtPause = pausedLight
        let step = Double(Self.relocalizationPollIntervalNanoseconds) / 1_000_000_000
        let lastFrameAt = arSession.currentFrame?.timestamp ?? 0
        UIApplication.shared.isIdleTimerDisabled = true
        let configuration = ARWorldTrackingConfiguration()
        configuration.initialWorldMap = map
        arSession.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        DiagnosticsLog.shared.record("Camera back on after the pause, looking for the place in the kept map", category: .state)
        cameraFindTask?.cancel()
        let start = Date()
        cameraFindTask = Task { [weak self] in
            var returnCheck = PauseReturnCheck(pausedLight: lightAtPause)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.relocalizationPollIntervalNanoseconds)
                guard !Task.isCancelled, let self else { return }
                let elapsed = Date().timeIntervalSince(start)
                let frame = self.arSession.currentFrame.flatMap { $0.timestamp > lastFrameAt ? $0 : nil }
                if let frame, case .normal = frame.camera.trackingState {
                    let column = frame.camera.transform.columns.3
                    let distance = self.pausedPosition.map { simd_distance($0, SIMD3<Float>(column.x, column.y, column.z)) }
                    DiagnosticsLog.shared.record("Place found after the pause in \(String(format: "%.1f", elapsed)) s, \(distance.map { String(format: "%.1f", $0) } ?? "unknown") m from where the pause started, light \(frame.lightEstimate.map { String(format: "%.0f", $0.ambientIntensity) } ?? "unknown") lm", category: .state)
                    self.pauseWarning = nil
                    self.pausedMap = nil
                    self.cameraPause = .found
                    return
                }
                let light = frame?.lightEstimate.map { Double($0.ambientIntensity) }
                let warning = returnCheck.add(light: light, step: step, elapsed: elapsed)
                if warning != self.pauseWarning {
                    if let warning {
                        DiagnosticsLog.shared.record("Pause warning shown: \(warning.rawValue), \(String(format: "%.1f", elapsed)) s after the camera came back, light \(light.map { String(format: "%.0f", $0) } ?? "unknown") lm, at the pause \(self.pausedLight.map { String(format: "%.0f", $0) } ?? "unknown") lm", category: .state)
                    }
                    self.pauseWarning = warning
                }
                if elapsed >= Self.cameraFindSeconds {
                    DiagnosticsLog.shared.record("Place not found \(Int(Self.cameraFindSeconds)) s after the pause, last warning \(self.pauseWarning?.rawValue ?? "none")", category: .error)
                    self.arSession.pause()
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.cameraPause = .lost
                    return
                }
            }
        }
    }

    func stopFinding() {
        guard cameraPause == .finding else { return }
        cameraFindTask?.cancel()
        cameraFindTask = nil
        arSession.pause()
        UIApplication.shared.isIdleTimerDisabled = false
        pauseWarning = nil
        cameraPause = .lost
        DiagnosticsLog.shared.record("Looking for the place after the pause stopped by the user", category: .state)
    }

    func cameraFoundHandled() {
        guard cameraPause == .found else { return }
        cameraPause = .running
    }

    private func startCameraWatchdog() {
        cameraWatchdog?.cancel()
        cameraWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self, self.isRunning, self.state == .scanning else { return }
            if self.arSession.currentFrame == nil {
                DiagnosticsLog.shared.record("No camera frame 8s after the multi-room capture session started, surfacing an error", category: .error)
                self.cameraFeedMissing = true
            }
        }
    }

    enum RelocalizationState: Equatable {
        case idle
        case relocalizing
        case recognised
        case timedOut
        case unavailable
        case relocalizedButCaptureFailed
    }

    private var wasRelocalized = false

    @Published private(set) var relocalizationState: RelocalizationState = .idle
    nonisolated(unsafe) private var relocalizationPollTask: Task<Void, Never>?
    private static let relocalizationTimeoutSeconds: Double = 45
    private static let relocalizationPollIntervalNanoseconds: UInt64 = 250_000_000

    func startRelocalizing(with map: ARWorldMap) {
        guard ARWorldTrackingConfiguration.isSupported else {
            relocalizationState = .unavailable
            return
        }
        #if DEBUG
        if FakeLidarMode.isEnabled {
            relocalizationState = .unavailable
            return
        }
        #endif
        relocalizationState = .relocalizing
        wasRelocalized = true
        let configuration = ARWorldTrackingConfiguration()
        configuration.initialWorldMap = map
        arSession.run(configuration, options: [])
        startRelocalizationPolling()
    }

    private func startRelocalizationPolling() {
        relocalizationPollTask?.cancel()
        let start = Date()
        relocalizationPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.relocalizationPollIntervalNanoseconds)
                guard !Task.isCancelled, let self else { return }
                let elapsed = Date().timeIntervalSince(start)
                if elapsed >= Self.relocalizationTimeoutSeconds {
                    self.relocalizationState = .timedOut
                    return
                }
                guard let frame = self.arSession.currentFrame else { continue }
                switch frame.camera.trackingState {
                case .normal:
                    self.relocalizationState = .recognised
                    return
                case .limited(.relocalizing):
                    continue
                case .limited, .notAvailable:
                    continue
                }
            }
        }
    }

    func cancelRelocalization() {
        relocalizationPollTask?.cancel()
        relocalizationPollTask = nil
        relocalizationState = .idle
    }

    func currentCameraPosition() -> [Double]? {
        guard let transform = arSession.currentFrame?.camera.transform else { return nil }
        let position = transform.columns.3
        return [Double(position.x), Double(position.y), Double(position.z)]
    }

    func start(afterRelocalization: Bool = false, entryDoorway: [Double]? = nil) {
        _ = captureView
        UIApplication.shared.isIdleTimerDisabled = true
        wasRelocalized = afterRelocalization
        currentEntryDoorway = entryDoorway
        hitSceneSizeLimit = false
        roomPlanTip = nil
        if let entryDoorway {
            DiagnosticsLog.shared.record("Next room started from the doorway at \(entryDoorway)", category: .info)
        }
        state = .scanning
        liveRoomTypeGuess = nil
        roomTypeConfirmation = nil
        roomTypeConfirmedForGuessType = nil
        roomCustomName = nil
        hasAnsweredRoomType = false
        isApproachingSizeLimit = false
        liveStats = .empty
        completionStatus = .scanning
        lookCheck = LookUpDownCheck()
        floorChangeCheck = FloorChangeCheck()
        floorChange = nil
        completionEstimator = RoomCompletionEstimator()
        liveUpdateThrottle.resetRoomTypeAnswered()
        startWalkPathTracking()
        lidarRecorder.start(session: arSession)
        PerfTrace.begin(.scanStartToReady)
        interruptedParts = []
        resumeWhenBack = false
        finishRequested = false
        finishHandled = false
        resumes = 0
        interruption.onReturn = { [weak self] in
            self?.resumeAfterLeaving()
        }
        interruption.begin()
        pendingRun = true
        runIfReady()
    }

    private func keepScanningAfterLeaving(error: Error?) {
        DiagnosticsLog.shared.record("Room scan ended while the app was away (\(error.map { String(describing: $0) } ?? "no error")), the same room goes on when the app is back, \(interruptedParts.count) part(s) kept", category: .state)
        resumeWhenBack = true
        resumeAfterLeaving()
    }

    private func resumeAfterLeaving() {
        guard resumeWhenBack, !interruption.away, UIApplication.shared.applicationState == .active, state == .scanning, !isRunning, captureView.window != nil, let captureSession else { return }
        resumeWhenBack = false
        resumes += 1
        isRunning = true
        DiagnosticsLog.shared.record("Room scan goes on in the same room after the app was left, resume \(resumes) of \(RoomInterruption.maxResumes)", category: .state)
        captureSession.run(configuration: RoomCaptureSession.Configuration())
        startCameraWatchdog()
        VuuroToast.shared.show(vuuroLocalized(RoomInterruption.resumedText), duration: 6)
    }

    func stopCurrentRoom() {
        cameraWatchdog?.cancel()
        let waitingToResume = resumeWhenBack && !isRunning
        finishRequested = true
        pendingRun = false
        resumeWhenBack = false
        interruption.end()
        isRunning = false
        stopWalkPathTracking()
        lidarRecorder.stop()
        PerfTrace.cancel(.scanStartToReady)
        PerfTrace.begin(.roomProcessing)
        captureSession?.stop(pauseARSession: false)
        if waitingToResume, state == .scanning {
            DiagnosticsLog.shared.record("Finish while the room waited to go on after the app was left, finishing with the kept part", category: .state)
            finishFromParts()
        }
    }

    private func finishFromParts() {
        finishHandled = true
        let parts = interruptedParts
        interruptedParts = []
        interruption.end()
        wasRelocalized = false
        if let room = RoomInterruption.best(parts) {
            completeRoom(room, error: nil, wasReloc: false)
        } else {
            state = .failed(vuuroLocalized(RoomInterruption.nothingKeptText), partialRoomAvailable: false)
        }
        PerfTrace.end(.roomProcessing, detail: "\(capturedRooms.count) rooms")
    }

    private func completeRoom(_ room: CapturedRoom, error: Error?, wasReloc: Bool) {
        lidarRecorder.recordRoom(room)
        if let error {
            if wasReloc, case RoomCaptureSession.CaptureError.exceedSceneSizeLimit = error {
                DiagnosticsLog.shared.record("exceedSceneSizeLimit after relocalization, routing to manual placement", category: .error)
                relocalizationState = .relocalizedButCaptureFailed
                pendingPartialRoom = nil
                pendingPartialRoomWalkPath = []
                return
            }
            if case RoomCaptureSession.CaptureError.exceedSceneSizeLimit = error {
                DiagnosticsLog.shared.record("exceedSceneSizeLimit with \(capturedRooms.count) room(s) captured, offering to finish this part", category: .error)
                hitSceneSizeLimit = true
            }
            let hasUsableGeometry = !room.walls.isEmpty || !room.floors.isEmpty
            pendingPartialRoom = hasUsableGeometry ? room : nil
            pendingPartialRoomWalkPath = hasUsableGeometry ? currentRoomWalkPath : []
            let message = CaptureErrorText.message(for: error, partialAvailable: hasUsableGeometry, isUnitScan: true)
            state = .failed(message, partialRoomAvailable: hasUsableGeometry)
        } else if CapturedRoomExporter.export(room).hasUsableFloorOutline {
            DiagnosticsLog.shared.record("Room \(capturedRooms.count + 1) saved on floor \(currentFloor), RoomPlan story \(room.story), floor at \(String(format: "%.2f", Self.floorLevel(of: room) ?? .nan)) m, \(room.walls.count) walls, \(String(format: "%.2f", CaptureCoordinator.computeStats(room).areaM2)) m² by the live formula, live estimate before the stop \(String(format: "%.2f", liveStats.areaM2)) m² from \(liveStats.areaSource.rawValue)", category: .state)
            roomFloors.append(currentFloor)
            capturedRooms.append(room)
            roomTypeConfirmations.append(roomTypeConfirmationForExport)
            roomWalkPaths.append(currentRoomWalkPath)
            roomEntryDoorways.append(currentEntryDoorway)
            roomHeadroomShares.append(lidarRecorder.coverage.roomHeadroomShare)
            roomHeadroomGrids.append(lidarRecorder.coverage.roomHeadroomGrid)
            state = .roomFinished(roomAvailable: true)
        } else {
            state = .roomFinished(roomAvailable: false)
        }
    }

    @discardableResult
    func keepPendingPartialRoom() -> Bool {
        guard let pendingPartialRoom else { return false }
        guard CapturedRoomExporter.export(pendingPartialRoom).hasUsableFloorOutline else {
            DiagnosticsLog.shared.record("Partial room rejected locally: degenerate floor outline", category: .error)
            self.pendingPartialRoom = nil
            pendingPartialRoomWalkPath = []
            return false
        }
        roomFloors.append(currentFloor)
        capturedRooms.append(pendingPartialRoom)
        roomTypeConfirmations.append(roomTypeConfirmationForExport)
        roomWalkPaths.append(pendingPartialRoomWalkPath)
        roomEntryDoorways.append(currentEntryDoorway)
        roomHeadroomShares.append(lidarRecorder.coverage.roomHeadroomShare)
        roomHeadroomGrids.append(lidarRecorder.coverage.roomHeadroomGrid)
        self.pendingPartialRoom = nil
        pendingPartialRoomWalkPath = []
        return true
    }

    func discardPendingPartialRoom() {
        pendingPartialRoom = nil
        pendingPartialRoomWalkPath = []
    }

    func removeCapturedRoom(at index: Int) {
        guard capturedRooms.indices.contains(index) else { return }
        capturedRooms.remove(at: index)
        roomTypeConfirmations.remove(at: index)
        if roomWalkPaths.indices.contains(index) {
            roomWalkPaths.remove(at: index)
        }
        if roomHeadroomShares.indices.contains(index) {
            roomHeadroomShares.remove(at: index)
        }
        if roomHeadroomGrids.indices.contains(index) {
            roomHeadroomGrids.remove(at: index)
        }
        if roomEntryDoorways.indices.contains(index) {
            roomEntryDoorways.remove(at: index)
        }
        if roomFloors.indices.contains(index) {
            roomFloors.remove(at: index)
        }
        DiagnosticsLog.shared.record("Captured room removed at index \(index) (multi-room)", category: .info)
    }

    private func startWalkPathTracking() {
        stopWalkPathTracking()
        currentRoomWalkPath = []
        walkPathTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let transform = self.arSession.currentFrame?.camera.transform,
                   self.currentRoomWalkPath.count < Self.walkPathMaxPoints {
                    let t = transform.columns.3
                    self.currentRoomWalkPath.append([Double(t.x), Double(t.y), Double(t.z)])
                }
                if let frame = self.arSession.currentFrame, case .normal = frame.camera.trackingState {
                    var check = self.lookCheck
                    let pitch = LookUpDownCheck.pitchDegrees(frame.camera.transform)
                    if let done = check.add(pitchDegrees: pitch, seconds: Double(Self.walkPathSampleIntervalNanoseconds) / 1_000_000_000) {
                        DiagnosticsLog.shared.record("Room \(self.capturedRooms.count + 1): \(done.rawValue) looked at during the scan, \(check.logLine())", category: .state)
                    }
                    if check != self.lookCheck {
                        self.lookCheck = check
                    }
                    let cameraY = frame.camera.transform.columns.3.y
                    let level = self.floorLevelOfLastRoomOnCurrentFloor()
                    if let change = self.floorChangeCheck.add(cameraY: cameraY, floorLevel: level, seconds: Double(Self.walkPathSampleIntervalNanoseconds) / 1_000_000_000) {
                        DiagnosticsLog.shared.record("Room \(self.capturedRooms.count + 1): phone \(change.rawValue) a floor, camera at \(String(format: "%.2f", cameraY)) m, last room floor at \(String(format: "%.2f", level ?? .nan)) m on floor \(self.currentFloor)", category: .state)
                        self.floorChange = change
                    }
                }
                try? await Task.sleep(nanoseconds: Self.walkPathSampleIntervalNanoseconds)
            }
        }
    }

    private func stopWalkPathTracking() {
        if walkPathTask != nil {
            DiagnosticsLog.shared.record("Look up and down at room end: \(lookCheck.logLine())", category: .state)
        }
        walkPathTask?.cancel()
        walkPathTask = nil
        DiagnosticsLog.shared.record("Walk path tracking stopped, \(currentRoomWalkPath.count) point(s) recorded for this room", category: .info)
    }

    func mapMergedRoomsToOriginals(_ structure: CapturedStructure) -> [UUID: [Int]] {
        var wallToMergedRoom: [UUID: UUID] = [:]
        for mergedRoom in structure.rooms {
            for wall in mergedRoom.walls {
                wallToMergedRoom[wall.identifier] = mergedRoom.identifier
            }
        }

        var mapping: [UUID: [Int]] = [:]
        var unmatchedIndices: [Int] = []

        for (index, originalRoom) in capturedRooms.enumerated() {
            let mergedIdCounts = originalRoom.walls
                .compactMap { wallToMergedRoom[$0.identifier] }
                .reduce(into: [UUID: Int]()) { counts, mergedId in counts[mergedId, default: 0] += 1 }

            guard let bestMergedId = mergedIdCounts.max(by: { $0.value < $1.value })?.key else {
                unmatchedIndices.append(index)
                continue
            }
            mapping[bestMergedId, default: []].append(index)
        }

        for index in unmatchedIndices {
            let originalArea = floorArea(of: capturedRooms[index])
            guard let bestMergedRoom = structure.rooms.min(by: {
                abs(floorArea(of: $0) - originalArea) < abs(floorArea(of: $1) - originalArea)
            }) else { continue }
            mapping[bestMergedRoom.identifier, default: []].append(index)
        }

        return mapping
    }

    func replacementsForStructure(_ structure: CapturedStructure, replacements: [Int: String]) -> [UUID: String] {
        guard !replacements.isEmpty else { return [:] }
        var result: [UUID: String] = [:]
        for (mergedId, originalIndices) in mapMergedRoomsToOriginals(structure) {
            if let roomId = originalIndices.sorted().compactMap({ replacements[$0] }).first {
                result[mergedId] = roomId
            }
        }
        return result
    }

    func roomTypeConfirmationsForStructure(_ structure: CapturedStructure) -> [UUID: RoomTypeConfirmation] {
        let mapping = mapMergedRoomsToOriginals(structure)
        var result: [UUID: RoomTypeConfirmation] = [:]
        for (mergedId, originalIndices) in mapping {
            for index in originalIndices {
                if let confirmation = roomTypeConfirmations[index] {
                    result[mergedId] = confirmation
                    break
                }
            }
        }
        return result
    }

    func dismissFloorChange() {
        floorChange = nil
    }

    private func floorLevelOfLastRoomOnCurrentFloor() -> Float? {
        let wanted = currentFloor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = capturedRooms.indices.last(where: { self.floor(forRoomAt: $0).trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(wanted) == .orderedSame }) else { return nil }
        return Self.floorLevel(of: capturedRooms[index])
    }

    private static func floorLevel(of room: CapturedRoom) -> Float? {
        FloorChangeCheck.floorLevel(cornerHeights: room.floors.flatMap { surface in
            surface.polygonCorners.map { corner in (surface.transform * simd_float4(corner, 1)).y }
        })
    }

    func floor(forRoomAt index: Int) -> String {
        roomFloors.indices.contains(index) ? roomFloors[index] : currentFloor
    }

    func floorsForStructure(_ structure: CapturedStructure) -> [UUID: String] {
        var result: [UUID: String] = [:]
        for (mergedId, originalIndices) in mapMergedRoomsToOriginals(structure) {
            let floors = originalIndices.map { floor(forRoomAt: $0) }
            if let named = floors.first(where: { !$0.isEmpty }) ?? floors.first {
                result[mergedId] = named
            }
        }
        return result
    }

    func entryDoorwaysForStructure(_ structure: CapturedStructure) -> [UUID: [Double]] {
        let mapping = mapMergedRoomsToOriginals(structure)
        var result: [UUID: [Double]] = [:]
        for (mergedId, originalIndices) in mapping {
            for index in originalIndices.sorted() where roomEntryDoorways.indices.contains(index) {
                if let doorway = roomEntryDoorways[index] {
                    result[mergedId] = doorway
                    break
                }
            }
        }
        return result
    }

    func headroomShare(forRoomAt index: Int) -> Double? {
        roomHeadroomShares.indices.contains(index) ? roomHeadroomShares[index] : nil
    }

    func headroomGrid(forRoomAt index: Int) -> HeadroomGrid? {
        roomHeadroomGrids.indices.contains(index) ? roomHeadroomGrids[index] : nil
    }

    func headroomGridsForStructure(_ structure: CapturedStructure) -> [UUID: HeadroomGrid] {
        var result: [UUID: HeadroomGrid] = [:]
        for (mergedId, originalIndices) in mapMergedRoomsToOriginals(structure) {
            let grids = originalIndices.compactMap { headroomGrid(forRoomAt: $0) }
            if let merged = HeadroomGrid.merged(grids, maximumCells: ScanCoverageGrid.maximumHeadroomCells) {
                result[mergedId] = merged
            }
        }
        return result
    }

    func headroomSharesForStructure(_ structure: CapturedStructure) -> [UUID: Double] {
        var result: [UUID: Double] = [:]
        for (mergedId, originalIndices) in mapMergedRoomsToOriginals(structure) {
            let shares = originalIndices.compactMap { headroomShare(forRoomAt: $0) }
            if let lowest = shares.min() {
                result[mergedId] = lowest
            }
        }
        return result
    }

    func walkPathsForStructure(_ structure: CapturedStructure) -> [UUID: [[Double]]] {
        let mapping = mapMergedRoomsToOriginals(structure)
        var result: [UUID: [[Double]]] = [:]
        for (mergedId, originalIndices) in mapping {
            let combined = originalIndices.flatMap { index -> [[Double]] in
                guard roomWalkPaths.indices.contains(index) else { return [] }
                return roomWalkPaths[index]
            }
            if !combined.isEmpty {
                result[mergedId] = combined
            }
        }
        return result
    }

    private func floorArea(of room: CapturedRoom) -> Double {
        room.floors.reduce(0.0) { sum, floor in
            sum + polygonArea(corners: floor.polygonCorners, transform: floor.transform)
        }
    }

    private func polygonArea(corners: [simd_float3], transform: simd_float4x4) -> Double {
        let worldCorners = corners.map { corner -> (x: Double, z: Double) in
            let world = transform * simd_float4(corner, 1)
            return (Double(world.x), Double(world.z))
        }
        guard worldCorners.count >= 3 else { return 0 }
        var area = 0.0
        for i in worldCorners.indices {
            let a = worldCorners[i]
            let b = worldCorners[(i + 1) % worldCorners.count]
            area += a.x * b.z - b.x * a.z
        }
        return abs(area) / 2.0
    }

    func finishUnit() {
        cameraWatchdog?.cancel()
        interruption.end()
        resumeWhenBack = false
        pendingRun = false
        isRunning = false
        stopWalkPathTracking()
        lidarRecorder.stop()
        captureSession?.stop(pauseARSession: false)
        arSession.pause()
        guard !capturedRooms.isEmpty else {
            UIApplication.shared.isIdleTimerDisabled = false
            state = .mergeFailed("No rooms were captured in this walkthrough.")
            return
        }
        state = .merging
        startMergeHeartbeat()
        let rooms = capturedRooms
        mergeTask = Task { [weak self] in
            do {
                let structure = try await Self.runMerge(rooms: rooms, timeoutSeconds: Self.mergeTimeoutSeconds)
                guard !Task.isCancelled, let self else { return }
                self.stopMergeHeartbeat()
                self.mergedStructure = structure
                self.state = .unitFinished
            } catch is CancellationError {
                self?.stopMergeHeartbeat()
            } catch is MergeTimeoutError {
                self?.stopMergeHeartbeat()
                DiagnosticsLog.shared.record("Merge timed out after \(Int(Self.mergeTimeoutSeconds))s, falling back to unmerged rooms", category: .error)
                self?.state = .mergeTimedOut
            } catch {
                self?.stopMergeHeartbeat()
                self?.state = .mergeFailed(error.localizedDescription)
            }
        }
    }

    func cancelMerge() {
        mergeTask?.cancel()
        mergeTask = nil
        stopMergeHeartbeat()
        DiagnosticsLog.shared.record("Merge cancelled by user, keeping \(capturedRooms.count) captured room(s)", category: .info)
        state = .mergeCancelled
    }

    private static func runMerge(rooms: [CapturedRoom], timeoutSeconds: Double) async throws -> CapturedStructure {
        try await withThrowingTaskGroup(of: CapturedStructure.self) { group in
            group.addTask {
                try await StructureBuilder(options: [.beautifyObjects]).capturedStructure(from: rooms)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                throw MergeTimeoutError()
            }
            guard let result = try await group.next() else {
                throw MergeTimeoutError()
            }
            group.cancelAll()
            return result
        }
    }

    private func startMergeHeartbeat() {
        let start = Date()
        heartbeatTask = Task {
            var step = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                step += 1
                let elapsed = Int(Date().timeIntervalSince(start))
                DiagnosticsLog.shared.record("Merging rooms, step \(step), elapsed \(elapsed)s", category: .state)
            }
        }
    }

    private func stopMergeHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    static func tip(for instruction: RoomCaptureSession.Instruction) -> String? {
        switch instruction {
        case .normal:
            return nil
        case .moveCloseToWall:
            return "Move closer to the wall"
        case .moveAwayFromWall:
            return "Move farther away from the wall"
        case .slowDown:
            return "Move the phone more slowly"
        case .turnOnLight:
            return "Turn on more light"
        case .lowTexture:
            return "Point at a spot with more detail"
        @unknown default:
            return nil
        }
    }
}

extension MultiRoomCaptureCoordinator: RoomCaptureSessionDelegate {
    nonisolated func captureSession(_ session: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration) {
        Task { @MainActor in
            self.lidarRecorder.prepareSession(self.arSession)
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        Task { @MainActor in
            self.isRunning = false
            DiagnosticsLog.shared.record("Room scan ended: \(self.interruption.describe(error: error)), finish asked \(self.finishRequested), resumes \(self.resumes)", category: .state)
            if self.finishHandled {
                DiagnosticsLog.shared.record("Room scan end ignored: the room was already finished with the kept part", category: .state)
                return
            }
            let leaving = self.state == .scanning && !self.finishRequested && self.resumes < RoomInterruption.maxResumes && self.interruption.endedByLeaving(error: error)
            self.lidarRecorder.recordSessionEnd(error: error)
            if leaving {
                do {
                    let part = try await RoomBuilder(options: [.beautifyObjects]).capturedRoom(from: data)
                    if !part.walls.isEmpty || !part.floors.isEmpty {
                        self.interruptedParts.append(part)
                    }
                } catch let buildError {
                    DiagnosticsLog.shared.record("The part of the room before the app was left could not be built: \(buildError.localizedDescription)", category: .error)
                }
                if self.finishRequested {
                    self.finishFromParts()
                } else {
                    PerfTrace.cancel(.roomProcessing)
                    self.keepScanningAfterLeaving(error: error)
                }
                return
            }
            let wasReloc = self.wasRelocalized
            self.wasRelocalized = false
            let parts = self.interruptedParts
            self.interruptedParts = []
            self.interruption.end()
            self.buildingRoom = true
            defer { self.buildingRoom = false }
            do {
                let built = try await RoomBuilder(options: [.beautifyObjects]).capturedRoom(from: data)
                self.completeRoom(RoomInterruption.pick(built, parts: parts), error: error, wasReloc: wasReloc)
            } catch let buildError {
                if let kept = RoomInterruption.best(parts) {
                    self.completeRoom(kept, error: error, wasReloc: wasReloc)
                } else {
                    self.state = .failed(buildError.localizedDescription, partialRoomAvailable: false)
                }
            }
            PerfTrace.end(.roomProcessing, detail: "\(self.capturedRooms.count) rooms")
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        PerfTrace.end(.scanStartToReady, detail: "first instruction")
        Task { @MainActor in
            DiagnosticsLog.shared.record("RoomPlan instruction (multi-room): \(instruction)", category: .instruction)
            self.roomPlanTip = Self.tip(for: instruction)
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        PerfTrace.end(.scanStartToReady, detail: "first room update")
        let decision = liveUpdateThrottle.decideUpdate()
        guard decision.shouldProcess else { return }
        let exceedsSizeLimit = RoomSizeGuard.exceedsPracticalLimit(room)
        let guess = RoomTypeGuessSettings.isEnabled ? RoomTypeClassifier.guess(for: room) : nil
        let stats = CaptureCoordinator.computeStats(room)
        let walls = room.walls.compactMap { ScanCoverageWall(transform: $0.transform, widthM: $0.dimensions.x, heightM: $0.dimensions.y) }
        let stairs = room.objects.filter { $0.category == .stairs }.compactMap { ScanCoverageStair(transform: $0.transform, dimensions: $0.dimensions) }
        Task { @MainActor in
            self.lidarRecorder.coverage.updateWalls(walls, stairs: stairs, roomAreaM2: stats.areaM2 > 0 ? stats.areaM2 : nil)
            self.lidarRecorder.noteStairs(found: !stairs.isEmpty)
            if self.isApproachingSizeLimit != exceedsSizeLimit {
                self.isApproachingSizeLimit = exceedsSizeLimit
            }
            if self.liveStats != stats {
                self.liveStats = stats
            }
            let completion = self.completionEstimator.update(stats: stats, isApproachingSizeLimit: exceedsSizeLimit)
            if self.completionStatus != completion {
                self.completionStatus = completion
            }
            if let guess, !self.liveUpdateThrottle.isRoomTypeAnswered(), self.liveRoomTypeGuess?.type != guess.type {
                self.liveRoomTypeGuess = guess
            }
        }
    }
}
