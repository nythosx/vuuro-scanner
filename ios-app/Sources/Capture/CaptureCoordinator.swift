import ARKit
import Combine
import Foundation
import RoomPlan
import UIKit
import simd

struct CaptureLiveStats: Equatable {
    var walls: Int
    var areaM2: Double
    var heightM: Double?
    var doors: Int = 0
    var windows: Int = 0
    var openings: Int = 0
    var areaSource: AreaSource = .none

    static let empty = CaptureLiveStats(walls: 0, areaM2: 0, heightM: nil)

    enum AreaSource: String, Equatable {
        case wallLoop = "closed wall loop"
        case wallCorners = "wall corners joined"
        case floorShape = "floor outline"
        case wallHull = "outer wall ends"
        case floorBox = "floor box"
        case none = "none"
    }

    enum MissingOpenings: Equatable {
        case doorsAndWindows
        case doors
        case windows

        var logName: String {
            switch self {
            case .doorsAndWindows: return "no doors or windows"
            case .doors: return "no door"
            case .windows: return "no window"
            }
        }

        var alertTitle: String {
            switch self {
            case .doorsAndWindows: return vuuroLocalized("No doors or windows found")
            case .doors: return vuuroLocalized("No door found")
            case .windows: return vuuroLocalized("No window found")
            }
        }

        var alertMessage: String {
            switch self {
            case .doorsAndWindows:
                return vuuroLocalized("The plan will show this room without doors or windows. Slowly pan across door frames and windows first. If this room really has none, you can go ahead.")
            case .doors:
                return vuuroLocalized("Almost every room has a door. Slowly pan across the door frame first. If this room only has an open passage, you can go ahead.")
            case .windows:
                return vuuroLocalized("If this room has a window, slowly pan across it first. Bathrooms and hallways often have none, then you can go ahead.")
            }
        }

        var finishNote: String {
            switch self {
            case .doorsAndWindows: return vuuroLocalized("No doors or windows were found in this room yet.")
            case .doors: return vuuroLocalized("No door was found in this room yet.")
            case .windows: return vuuroLocalized("No window was found in this room yet.")
            }
        }
    }

    var missingOpenings: MissingOpenings? {
        guard walls > 0 else { return nil }
        let hasDoor = doors + openings > 0
        let hasWindow = windows > 0
        switch (hasDoor, hasWindow) {
        case (false, false): return .doorsAndWindows
        case (false, true): return .doors
        case (true, false): return .windows
        case (true, true): return nil
        }
    }
}

@MainActor
final class CaptureCoordinator: NSObject, ObservableObject {
    enum State: Equatable {
        case scanning
        case finished(roomAvailable: Bool)
        case failed(String, partialRoomAvailable: Bool)
    }

    @Published private(set) var state: State = .scanning {
        didSet {
            DiagnosticsLog.shared.record("Capture state -> \(state)", category: .state)
        }
    }

    @Published private(set) var liveStats: CaptureLiveStats = .empty
    @Published private(set) var completionStatus: RoomCompletionStatus = .scanning
    @Published private(set) var lookCheck = LookUpDownCheck()
    @Published private(set) var roomPlanTip: String?

    private var completionEstimator = RoomCompletionEstimator()

    private(set) var capturedRoom: CapturedRoom?
    private(set) var capturedRoomWalkPath: [[Double]] = []

    let arSession = ARSession()
    nonisolated(unsafe) private var walkPathTask: Task<Void, Never>?
    private static let walkPathSampleIntervalNanoseconds: UInt64 = 500_000_000
    private static let walkPathMaxPoints = 400

    let lidarRecorder = LidarCaptureRecorder()
    private var arSessionEnded = false

    func endARSession(reason: String) {
        guard !arSessionEnded else { return }
        arSessionEnded = true
        arSession.pause()
        DiagnosticsLog.shared.record("AR session paused after the room: \(reason)", category: .state)
    }

    deinit {
        walkPathTask?.cancel()
    }

    @Published private(set) var isApproachingSizeLimit = false {
        didSet {
            guard oldValue != isApproachingSizeLimit else { return }
            DiagnosticsLog.shared.record("Room size warning -> \(isApproachingSizeLimit)", category: .state)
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
        DiagnosticsLog.shared.record("Room named: \(trimmed)", category: .info)
    }

    func confirmRoomTypeGuess() {
        roomCustomName = nil
        roomTypeConfirmation = liveRoomTypeGuess?.type
        roomTypeConfirmedForGuessType = liveRoomTypeGuess?.type
        liveUpdateThrottle.markRoomTypeAnswered()
        hasAnsweredRoomType = true
        DiagnosticsLog.shared.record("Room type confirmed: \(liveRoomTypeGuess?.type ?? "nil")", category: .info)
    }

    func rejectRoomTypeGuess(correctedTo type: String?) {
        roomCustomName = nil
        roomTypeConfirmation = type
        roomTypeConfirmedForGuessType = liveRoomTypeGuess?.type
        liveUpdateThrottle.markRoomTypeAnswered()
        hasAnsweredRoomType = true
        DiagnosticsLog.shared.record("Room type corrected: guess=\(liveRoomTypeGuess?.type ?? "nil") -> \(type ?? "nil")", category: .info)
    }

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
        pendingRun = false
        stopWalkPathTracking()
        lidarRecorder.stop()
        if isRunning {
            isRunning = false
            captureSession?.stop(pauseARSession: false)
        }
        interruption.end()
        resumeWhenBack = false
        interruptedParts = []
        UIApplication.shared.isIdleTimerDisabled = false
        DiagnosticsLog.shared.record("Capture view left the screen, capture session stopped, AR session left running for the photo step", category: .state)
    }

    private func runIfReady() {
        guard pendingRun, captureView.window != nil, let captureSession else { return }
        pendingRun = false
        isRunning = true
        DiagnosticsLog.shared.record("Capture session running (view is on screen)", category: .state)
        captureSession.run(configuration: RoomCaptureSession.Configuration())
        startCameraWatchdog()
    }

    private func startCameraWatchdog() {
        cameraWatchdog?.cancel()
        cameraWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self, self.isRunning, self.state == .scanning else { return }
            if self.arSession.currentFrame == nil {
                DiagnosticsLog.shared.record("No camera frame 8s after the capture session started, surfacing an error", category: .error)
                self.cameraFeedMissing = true
            }
        }
    }

    func start() {
        _ = captureView
        UIApplication.shared.isIdleTimerDisabled = true
        state = .scanning
        liveRoomTypeGuess = nil
        roomTypeConfirmation = nil
        roomTypeConfirmedForGuessType = nil
        roomCustomName = nil
        hasAnsweredRoomType = false
        isApproachingSizeLimit = false
        roomPlanTip = nil
        liveStats = .empty
        completionStatus = .scanning
        lookCheck = LookUpDownCheck()
        completionEstimator = RoomCompletionEstimator()
        liveUpdateThrottle.resetRoomTypeAnswered()
        startWalkPathTracking()
        lidarRecorder.start(session: arSession)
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

    private func finishFromParts() {
        finishHandled = true
        let parts = interruptedParts
        interruptedParts = []
        interruption.end()
        guard let room = RoomInterruption.best(parts) else {
            state = .failed(vuuroLocalized(RoomInterruption.nothingKeptText), partialRoomAvailable: false)
            return
        }
        completeRoom(room, error: nil)
    }

    private func completeRoom(_ room: CapturedRoom, error: Error?) {
        lidarRecorder.recordRoom(room)
        capturedRoom = room
        let hasUsableGeometry = !room.walls.isEmpty || !room.floors.isEmpty
        if let error {
            state = .failed(CaptureErrorText.message(for: error, partialAvailable: hasUsableGeometry, isUnitScan: false), partialRoomAvailable: hasUsableGeometry)
        } else {
            state = .finished(roomAvailable: hasUsableGeometry)
        }
    }

    func stop() {
        cameraWatchdog?.cancel()
        let waitingToResume = resumeWhenBack && !isRunning
        finishRequested = true
        interruption.end()
        resumeWhenBack = false
        pendingRun = false
        isRunning = false
        stopWalkPathTracking()
        lidarRecorder.stop()
        captureSession?.stop(pauseARSession: false)
        UIApplication.shared.isIdleTimerDisabled = false
        if waitingToResume, state == .scanning {
            DiagnosticsLog.shared.record("Finish while the room waited to go on after the app was left, finishing with the kept part", category: .state)
            finishFromParts()
        }
    }

    private func startWalkPathTracking() {
        stopWalkPathTracking()
        capturedRoomWalkPath = []
        walkPathTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let transform = self.arSession.currentFrame?.camera.transform,
                   self.capturedRoomWalkPath.count < Self.walkPathMaxPoints {
                    let t = transform.columns.3
                    self.capturedRoomWalkPath.append([Double(t.x), Double(t.y), Double(t.z)])
                }
                if let frame = self.arSession.currentFrame, case .normal = frame.camera.trackingState {
                    var check = self.lookCheck
                    let pitch = LookUpDownCheck.pitchDegrees(frame.camera.transform)
                    if let done = check.add(pitchDegrees: pitch, seconds: Double(Self.walkPathSampleIntervalNanoseconds) / 1_000_000_000) {
                        DiagnosticsLog.shared.record("Room 1: \(done.rawValue) looked at during the scan, \(check.logLine())", category: .state)
                    }
                    if check != self.lookCheck {
                        self.lookCheck = check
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
        DiagnosticsLog.shared.record("Walk path tracking stopped, \(capturedRoomWalkPath.count) point(s) recorded", category: .info)
    }

    nonisolated static func computeStats(_ room: CapturedRoom) -> CaptureLiveStats {
        let walls = room.walls.count
        let segments = wallSegments(room)
        let floors = computeLiveAreaFromFloors(room)
        let pick = liveArea(loop: wallLoopArea(segments), corners: wallCornerArea(segments), floorShape: floors.shape, hull: wallHullArea(segments), floorBox: floors.box)
        let height = room.walls.map { Double($0.dimensions.y) }.max()
        return CaptureLiveStats(walls: walls, areaM2: pick.area, heightM: height, doors: room.doors.count, windows: room.windows.count, openings: room.openings.count, areaSource: pick.source)
    }

    nonisolated static func liveArea(loop: Double?, corners: Double?, floorShape: Double, hull: Double, floorBox: Double) -> (area: Double, source: CaptureLiveStats.AreaSource) {
        if let loop { return (loop, .wallLoop) }
        if let corners { return (corners, .wallCorners) }
        if floorShape > 0 { return (floorShape, .floorShape) }
        if hull > 0 { return (hull, .wallHull) }
        if floorBox > 0 { return (floorBox, .floorBox) }
        return (0, .none)
    }

    nonisolated static func wallCornerArea(_ segments: [(SIMD2<Double>, SIMD2<Double>)], joinToleranceM: Double = 0.8) -> Double? {
        guard segments.count >= 3 else { return nil }
        let lengths = segments.map { simd_distance($0.0, $0.1) }
        guard let first = lengths.indices.max(by: { lengths[$0] < lengths[$1] }) else { return nil }
        var used = Array(repeating: false, count: segments.count)
        used[first] = true
        var walls = [segments[first]]
        while let last = walls.last {
            if walls.count >= 3, simd_distance(last.1, walls[0].0) < joinToleranceM { break }
            var best: (distance: Double, index: Int, wall: (SIMD2<Double>, SIMD2<Double>))?
            for index in segments.indices where !used[index] {
                for wall in [(segments[index].0, segments[index].1), (segments[index].1, segments[index].0)] {
                    let distance = simd_distance(last.1, wall.0)
                    if distance < joinToleranceM, distance < (best?.distance ?? .infinity) {
                        best = (distance, index, wall)
                    }
                }
            }
            guard let best else { return nil }
            used[best.index] = true
            walls.append(best.wall)
        }
        guard walls.count >= 3, let close = walls.last, simd_distance(close.1, walls[0].0) < joinToleranceM else { return nil }
        let corners = walls.indices.map { index -> SIMD2<Double> in
            let before = walls[(index + walls.count - 1) % walls.count]
            let after = walls[index]
            let gapMiddle = (before.1 + after.0) / 2
            guard let meet = lineMeet(before, after), simd_distance(meet, before.1) < joinToleranceM, simd_distance(meet, after.0) < joinToleranceM else { return gapMiddle }
            return meet
        }
        guard !selfCrossing(corners) else { return nil }
        var twice = 0.0
        for index in corners.indices {
            let a = corners[index]
            let b = corners[(index + 1) % corners.count]
            twice += a.x * b.y - b.x * a.y
        }
        let area = abs(twice) / 2
        return area > 0.25 ? area : nil
    }

    nonisolated static func lineMeet(_ first: (SIMD2<Double>, SIMD2<Double>), _ second: (SIMD2<Double>, SIMD2<Double>)) -> SIMD2<Double>? {
        let d1 = first.1 - first.0
        let d2 = second.1 - second.0
        let denominator = d1.x * d2.y - d1.y * d2.x
        let scale = simd_length(d1) * simd_length(d2)
        guard scale > 0, abs(denominator) / scale > 0.2 else { return nil }
        let offset = second.0 - first.0
        let t = (offset.x * d2.y - offset.y * d2.x) / denominator
        return first.0 + d1 * t
    }

    nonisolated private static func wallSegments(_ room: CapturedRoom) -> [(SIMD2<Double>, SIMD2<Double>)] {
        room.walls.compactMap { wall in
            let axis = wall.transform.columns.0
            let center = wall.transform.columns.3
            let half = Double(wall.dimensions.x) / 2
            let start = SIMD2<Double>(Double(center.x) - Double(axis.x) * half, Double(center.z) - Double(axis.z) * half)
            let end = SIMD2<Double>(Double(center.x) + Double(axis.x) * half, Double(center.z) + Double(axis.z) * half)
            guard start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else { return nil }
            return (start, end)
        }
    }

    nonisolated static func wallLoopArea(_ segments: [(SIMD2<Double>, SIMD2<Double>)], joinToleranceM: Double = 0.3) -> Double? {
        guard segments.count >= 3 else { return nil }
        let lengths = segments.map { simd_distance($0.0, $0.1) }
        guard let first = lengths.indices.max(by: { lengths[$0] < lengths[$1] }) else { return nil }
        var used = Array(repeating: false, count: segments.count)
        used[first] = true
        var loop = [segments[first].0, segments[first].1]
        while let end = loop.last {
            if loop.count >= 4, simd_distance(end, loop[0]) < joinToleranceM { break }
            var best: (distance: Double, index: Int, far: SIMD2<Double>)?
            for index in segments.indices where !used[index] {
                for (near, far) in [(segments[index].0, segments[index].1), (segments[index].1, segments[index].0)] {
                    let distance = simd_distance(end, near)
                    if distance < joinToleranceM, distance < (best?.distance ?? .infinity) {
                        best = (distance, index, far)
                    }
                }
            }
            guard let best else { break }
            used[best.index] = true
            loop.append(best.far)
        }
        guard loop.count >= 4, let start = loop.first, let close = loop.last, simd_distance(start, close) < joinToleranceM else { return nil }
        loop.removeLast()
        guard !selfCrossing(loop) else { return nil }
        var twice = 0.0
        for index in loop.indices {
            let a = loop[index]
            let b = loop[(index + 1) % loop.count]
            twice += a.x * b.y - b.x * a.y
        }
        let area = abs(twice) / 2
        return area > 0.25 ? area : nil
    }

    nonisolated static func selfCrossing(_ loop: [SIMD2<Double>]) -> Bool {
        let count = loop.count
        guard count >= 4 else { return false }
        func side(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        for i in 0..<count {
            let a = loop[i]
            let b = loop[(i + 1) % count]
            for j in stride(from: i + 2, to: count, by: 1) where !(i == 0 && j == count - 1) {
                let c = loop[j]
                let d = loop[(j + 1) % count]
                if side(a, b, c) * side(a, b, d) < 0, side(c, d, a) * side(c, d, b) < 0 {
                    return true
                }
            }
        }
        return false
    }

    nonisolated private static func computeLiveAreaFromFloors(_ room: CapturedRoom) -> (shape: Double, box: Double) {
        guard !room.floors.isEmpty else { return (0, 0) }

        let box = room.floors.reduce(0.0) { $0 + max(Double($1.dimensions.x), 0) * max(Double($1.dimensions.y), 0) }
        guard room.floors.allSatisfy({ $0.polygonCorners.count >= 3 }) else { return (0, box) }
        var total = 0.0
        for floor in room.floors {
            let worldCorners = floor.polygonCorners.map { corner -> (x: Double, z: Double) in
                let world = floor.transform * simd_float4(corner, 1)
                return (Double(world.x), Double(world.z))
            }
            var area = 0.0
            for i in worldCorners.indices {
                let a = worldCorners[i]
                let b = worldCorners[(i + 1) % worldCorners.count]
                area += a.x * b.z - b.x * a.z
            }
            total += abs(area) / 2.0
        }
        return (total, box)
    }

    nonisolated static func wallHullArea(_ segments: [(SIMD2<Double>, SIMD2<Double>)]) -> Double {
        let points = segments.flatMap { [$0.0, $0.1] }
        guard points.count >= 3 else { return 0 }

        let hull = convexHull(points)
        guard hull.count >= 3 else { return 0 }

        var area = 0.0
        for i in hull.indices {
            let a = hull[i]
            let b = hull[(i + 1) % hull.count]
            area += a.x * b.y - b.x * a.y
        }
        return abs(area) / 2.0
    }

    nonisolated private static func convexHull(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let unique = Array(Set(points.map { PointKey(x: $0.x, y: $0.y) }))
            .map { SIMD2<Double>($0.x, $0.y) }

        guard unique.count >= 3 else { return unique }

        let sorted = unique.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }

        func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }

        var lower: [SIMD2<Double>] = []
        lower.reserveCapacity(sorted.count)
        for p in sorted {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }

        var upper: [SIMD2<Double>] = []
        upper.reserveCapacity(sorted.count)
        for p in sorted.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }

        lower.removeLast()
        upper.removeLast()

        let hull = lower + upper

        return hull
    }

    private struct PointKey: Hashable {
        private static let precision: Double = 1000

        let x: Double
        let y: Double

        init(x: Double, y: Double) {
            self.x = (x * Self.precision).rounded() / Self.precision
            self.y = (y * Self.precision).rounded() / Self.precision
        }

        static func == (lhs: PointKey, rhs: PointKey) -> Bool {
            lhs.x == rhs.x && lhs.y == rhs.y
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(x)
            hasher.combine(y)
        }
    }
}

extension CaptureCoordinator: RoomCaptureSessionDelegate {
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
                    self.keepScanningAfterLeaving(error: error)
                }
                return
            }
            let parts = self.interruptedParts
            self.interruptedParts = []
            self.interruption.end()
            do {
                let built = try await RoomBuilder(options: [.beautifyObjects]).capturedRoom(from: data)
                self.completeRoom(RoomInterruption.pick(built, parts: parts), error: error)
            } catch let buildError {
                if let kept = RoomInterruption.best(parts) {
                    self.completeRoom(kept, error: error)
                } else {
                    self.state = .failed(buildError.localizedDescription, partialRoomAvailable: false)
                }
            }
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        Task { @MainActor in
            DiagnosticsLog.shared.record("RoomPlan instruction: \(instruction)", category: .instruction)
            self.roomPlanTip = MultiRoomCaptureCoordinator.tip(for: instruction)
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let decision = liveUpdateThrottle.decideUpdate()
        guard decision.shouldProcess else { return }
        let exceedsSizeLimit = RoomSizeGuard.exceedsPracticalLimit(room)
        let guess = RoomTypeGuessSettings.isEnabled ? RoomTypeClassifier.guess(for: room) : nil
        let stats = Self.computeStats(room)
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
