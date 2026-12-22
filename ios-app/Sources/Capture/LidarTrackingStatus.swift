import SwiftUI
import simd

struct LidarPoseJumpFilter {
    static let maxSpeedMS: Float = 3
    static let slackM: Float = 0.25
    static let acceptAfterJumps = 5

    private var lastTime: TimeInterval?
    private var lastPosition = SIMD3<Float>(0, 0, 0)
    private(set) var jumpsInRow = 0

    mutating func accepts(_ position: SIMD3<Float>, at time: TimeInterval) -> Bool {
        guard let lastTime else {
            keep(position, at: time)
            return true
        }
        let allowed = Self.maxSpeedMS * Float(max(0, time - lastTime)) + Self.slackM
        if simd_distance(position, lastPosition) <= allowed || jumpsInRow + 1 >= Self.acceptAfterJumps {
            keep(position, at: time)
            return true
        }
        jumpsInRow += 1
        return false
    }

    mutating func reset() {
        lastTime = nil
        jumpsInRow = 0
    }

    private mutating func keep(_ position: SIMD3<Float>, at time: TimeInterval) {
        lastTime = time
        lastPosition = position
        jumpsInRow = 0
    }
}

struct LidarMotionSpeed {
    static let steadyAngularDegPerS: Float = 40
    static let steadyLinearMPerS: Float = 0.7
    static let steadyWaitLimitS: TimeInterval = 3

    private var last: (pose: simd_float4x4, time: TimeInterval)?
    private(set) var angularDegPerS: Float = 0
    private(set) var linearMPerS: Float = 0

    mutating func update(_ pose: simd_float4x4, at time: TimeInterval) {
        defer { last = (pose, time) }
        guard let last, time > last.time else { return }
        let dt = Float(time - last.time)
        let a = SIMD3<Float>(last.pose.columns.3.x, last.pose.columns.3.y, last.pose.columns.3.z)
        let b = SIMD3<Float>(pose.columns.3.x, pose.columns.3.y, pose.columns.3.z)
        let fa = simd_normalize(-SIMD3<Float>(last.pose.columns.2.x, last.pose.columns.2.y, last.pose.columns.2.z))
        let fb = simd_normalize(-SIMD3<Float>(pose.columns.2.x, pose.columns.2.y, pose.columns.2.z))
        let cosine = max(-1, min(1, simd_dot(fa, fb)))
        angularDegPerS = acos(cosine) * 180 / .pi / dt
        linearMPerS = simd_distance(a, b) / dt
    }

    mutating func reset() {
        last = nil
        angularDegPerS = 0
        linearMPerS = 0
    }

    var steady: Bool {
        angularDegPerS <= Self.steadyAngularDegPerS && linearMPerS <= Self.steadyLinearMPerS
    }

    static let holdBlurPx: Float = 6
    static let gateBlurPx: Float = 4
    static let paceFastPx: Float = 6
    static let paceOkPx: Float = 4

    static let holdNoteAfterS: TimeInterval = 1
    static let holdNoteRestS: TimeInterval = 6

    static func showsHoldNote(heldForS: TimeInterval, sinceHiddenS: TimeInterval = .infinity) -> Bool {
        heldForS.isFinite && heldForS >= holdNoteAfterS && sinceHiddenS >= holdNoteRestS
    }

    static func keepsHeldCandidate(bestBlurPx: Float?, blurPx: Float) -> Bool {
        guard let bestBlurPx else { return true }
        return blurPx < bestBlurPx
    }

    static func usesHeldCandidate(bestBlurPx: Float?, blurPx: Float) -> Bool {
        guard let bestBlurPx else { return false }
        return bestBlurPx < blurPx
    }

    static func holdEnd(releasing: Bool, movedFar: Bool, waitedS: TimeInterval) -> String {
        if releasing { return "room_end" }
        if movedFar { return "moved_far" }
        if waitedS >= steadyWaitLimitS { return "timed_out" }
        return "steady"
    }

    static func holdsKeyframe(steady: Bool, blurPx: Float = 0, secondsSinceLastKeyframe: TimeInterval, movedFar: Bool = false) -> Bool {
        (!steady || blurPx > gateBlurPx) && secondsSinceLastKeyframe < steadyWaitLimitS && !movedFar
    }

    static let paceSmoothing: Float = 0.4
    static let paceSteps: Float = 20

    static func smoothedPace(previous: Float, blurPx: Float) -> Float {
        previous + (max(0, blurPx) - previous) * paceSmoothing
    }

    static func paceRatio(blurPx: Float) -> Float {
        let ratio = max(0, blurPx) / paceFastPx
        guard ratio.isFinite else { return 0 }
        return (min(1.5, ratio) * paceSteps).rounded() / paceSteps
    }

    static let paceFastMPerS: Float = 0.12
    static let paceOkMPerS: Float = 0.08
    static let walkSmoothing: Float = 0.15

    static func smoothedWalk(previous: Float, mPerS: Float) -> Float {
        let speed = mPerS.isFinite ? min(max(0, mPerS), steadyLinearMPerS * 4) : previous
        return previous + (speed - previous) * walkSmoothing
    }

    static func paceTooFast(blurPx: Float, walkMPerS: Float = 0, showing: Bool) -> Bool {
        showing ? blurPx > paceOkPx || walkMPerS > paceOkMPerS : blurPx > paceFastPx || walkMPerS > paceFastMPerS
    }

    static let blurryHoldNoteS: TimeInterval = 2.5

    static func warnsAfterHold(holdEnd: String?, blurPx: Float) -> Bool {
        holdEnd == "moved_far" && blurPx > holdBlurPx
    }

    static let blurryPx: Float = 3
    static let slowDownWindow = 6
    static let slowDownShowAt = 4
    static let slowDownHideAt = 1

    static func slowDownCue(recentBlurPx: [Float], showing: Bool) -> Bool {
        guard recentBlurPx.count >= slowDownShowAt else { return showing }
        let blurry = recentBlurPx.suffix(slowDownWindow).filter { $0 > gateBlurPx }.count
        if showing {
            return blurry > slowDownHideAt
        }
        return blurry >= slowDownShowAt
    }

    static let slowDownClearAfterS: TimeInterval = 3

    static func clearsSlowDownCue(steady: Bool, secondsSinceLastKeyframe: TimeInterval) -> Bool {
        steady && secondsSinceLastKeyframe >= slowDownClearAfterS
    }
    static let assumedDistanceM: Float = 2

    static func blurPixels(angularDegPerS: Float, linearMPerS: Float, exposureS: TimeInterval, focalPx: Float, distanceM: Float) -> Float {
        guard exposureS.isFinite, exposureS > 0, focalPx.isFinite, focalPx > 0 else { return 0 }
        let turn = max(0, angularDegPerS) * .pi / 180 * focalPx
        let slide = distanceM.isFinite && distanceM > 0.1 ? max(0, linearMPerS) / distanceM * focalPx : 0
        let blur = (turn + slide) * Float(exposureS)
        return blur.isFinite ? blur : 0
    }

    static func centerDepthM(_ depth: LidarDepthCopy) -> Float? {
        let index = (depth.height / 2) * depth.width + depth.width / 2
        let offset = index * 2
        guard depth.width > 0, depth.height > 0, offset + 2 <= depth.millimeters.count else { return nil }
        let start = depth.millimeters.startIndex + offset
        let millimeters = UInt16(depth.millimeters[start]) | (UInt16(depth.millimeters[start + 1]) << 8)
        guard millimeters > 0 else { return nil }
        return Float(millimeters) / 1000
    }

    static func median(_ values: [Float]) -> Float {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[sorted.count / 2]
    }
}

enum LidarHeatPlan {
    static let normalDepthOnlyIntervalS: TimeInterval = 0.2
    static let hotDepthOnlyIntervalS: TimeInterval = 0.5
    static let normalMeshIntervalS: TimeInterval = 10
    static let hotMeshIntervalS: TimeInterval = 20
    static let normalKeyframeIntervalS: TimeInterval = 0.25
    static let warmKeyframeIntervalS: TimeInterval = 0.5
    static let normalCoverageIntervalS: TimeInterval = 0.5
    static let warmCoverageIntervalS: TimeInterval = 1.5
    static let hotCoverageIntervalS: TimeInterval = 3
    static let smoothedBackAfterS: TimeInterval = 60
    static let normalLiveMeshFps = 30
    static let warmLiveMeshFps = 15
    static let hotLiveMeshFps = 10
    static let normalLiveMeshRebuildS: TimeInterval = 0.5
    static let warmLiveMeshRebuildS: TimeInterval = 1.5
    static let hotLiveMeshRebuildS: TimeInterval = 3

    static func isHot(_ state: ProcessInfo.ThermalState) -> Bool {
        state == .serious || state == .critical
    }

    static func isWarm(_ state: ProcessInfo.ThermalState) -> Bool {
        state != .nominal
    }

    static func endsRoom(_ state: ProcessInfo.ThermalState) -> Bool {
        state == .critical
    }

    @MainActor
    static func refusesNewScan(_ state: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> Bool {
        guard endsRoom(state) else { return false }
        DiagnosticsLog.shared.record("Scan not started: the phone is critically hot", category: .state)
        VuuroToast.shared.show(vuuroLocalized("The phone is too hot to scan. Let it cool down for a few minutes, then try again."), duration: 6)
        return true
    }

    static func keyframeIntervalS(warm: Bool) -> TimeInterval {
        warm ? warmKeyframeIntervalS : normalKeyframeIntervalS
    }

    static func coverageIntervalS(warm: Bool, hot: Bool = false) -> TimeInterval {
        if hot { return hotCoverageIntervalS }
        return warm ? warmCoverageIntervalS : normalCoverageIntervalS
    }

    static func liveMeshFps(_ state: ProcessInfo.ThermalState) -> Int {
        if isHot(state) { return hotLiveMeshFps }
        return isWarm(state) ? warmLiveMeshFps : normalLiveMeshFps
    }

    static func liveMeshRebuildS(_ state: ProcessInfo.ThermalState) -> TimeInterval {
        if isHot(state) { return hotLiveMeshRebuildS }
        return isWarm(state) ? warmLiveMeshRebuildS : normalLiveMeshRebuildS
    }

    static func depthOnlyIntervalS(eased: Bool) -> TimeInterval {
        eased ? hotDepthOnlyIntervalS : normalDepthOnlyIntervalS
    }

    static func meshIntervalS(eased: Bool) -> TimeInterval {
        eased ? hotMeshIntervalS : normalMeshIntervalS
    }

    static func cpuPercent(cpuSeconds: Double, wallSeconds: Double) -> Double? {
        guard cpuSeconds.isFinite, wallSeconds.isFinite, wallSeconds > 0, cpuSeconds >= 0 else { return nil }
        return cpuSeconds / wallSeconds * 100
    }

    static func name(_ state: Int) -> String {
        switch state {
        case 0: return "nominal"
        case 1: return "fair"
        case 2: return "serious"
        case 3: return "critical"
        default: return "unknown"
        }
    }
}

struct LidarThermalEvent: Codable, Equatable, Sendable {
    var atS: Double
    var state: Int
    var cpuPercent: Double?
    var batteryPercent: Int?
    var charging: Bool?
    var lowPowerMode: Bool
    var keyframes: Int
    var depthOnlyFrames: Int
    var highResFrames: Int
    var eased: Bool

    enum CodingKeys: String, CodingKey {
        case atS = "at_s"
        case state
        case cpuPercent = "cpu_percent"
        case batteryPercent = "battery_percent"
        case charging
        case lowPowerMode = "low_power_mode"
        case keyframes
        case depthOnlyFrames = "depth_only_frames"
        case highResFrames = "high_res_frames"
        case eased
    }
}

enum LidarHighResPlan {
    static let maxPerRoom = 60
    static let minDistanceM: Float = 1.0
    static let minTurnDeg: Float = 35
    static let minIntervalS: TimeInterval = 1.5
    static let failuresToStop = 3
    static let maxBytesPerCapture: Int64 = 150 * 1024 * 1024
    static let referenceWidth: Float = 1920
    static let maxPoseDriftM: Float = 0.15
    static let maxPoseTurnDeg: Float = 10

    static func skipReason(taken: Int, failures: Int, inFlight: Bool, hot: Bool, lowStorage: Bool, sharp: Bool, secondsSinceLast: TimeInterval, movedEnough: Bool, captureBytes: Int64 = 0) -> String? {
        if failures >= failuresToStop { return "stopped_after_failures" }
        if taken >= maxPerRoom { return "room_limit" }
        if captureBytes >= maxBytesPerCapture { return "capture_size_limit" }
        if hot { return "hot" }
        if lowStorage { return "low_storage" }
        if inFlight { return "busy" }
        if !sharp { return "moving" }
        if secondsSinceLast < minIntervalS || !movedEnough { return "too_close" }
        return nil
    }

    static func counted(_ reason: String) -> Bool {
        reason != "moving" && reason != "too_close"
    }

    static let fovTolerance: Float = 0.03
    static let centreTolerance: Float = 0.1

    static func mismatch(highResFx: Float, highResCx: Float, highResCy: Float, highResWidth: Float, highResHeight: Float, videoFx: Float, videoWidth: Float) -> String? {
        guard highResWidth > 0, highResHeight > 0, videoWidth > 0, highResFx > 0, videoFx > 0 else { return "intrinsics_missing" }
        if abs(highResCx / highResWidth - 0.5) > centreTolerance || abs(highResCy / highResHeight - 0.5) > centreTolerance { return "intrinsics_off_centre" }
        let high = highResFx / highResWidth
        let video = videoFx / videoWidth
        if abs(high - video) / video > fovTolerance { return "fov_differs" }
        return nil
    }

    static func referenceBlurPx(_ blurPx: Float?, imageWidth: Float) -> Float? {
        guard let blurPx, blurPx.isFinite else { return nil }
        guard imageWidth.isFinite, imageWidth > 0 else { return blurPx }
        return blurPx * referenceWidth / imageWidth
    }
}

struct LidarPoseReset: Codable, Equatable, Sendable {
    var room: Int
    var atS: Double
    var roomFirstKeyframe: Int
    var firstKeyframeAfter: Int
    var roomFirstDepthFrame: Int? = nil
    var firstDepthFrameAfter: Int? = nil

    enum CodingKeys: String, CodingKey {
        case room
        case atS = "at_s"
        case roomFirstKeyframe = "room_first_keyframe"
        case firstKeyframeAfter = "first_keyframe_after"
        case roomFirstDepthFrame = "room_first_depth_frame"
        case firstDepthFrameAfter = "first_depth_frame_after"
    }

    static let mostlyLeftOutText = "Most of the photos do not line up because the phone lost its position, so they are left out. Scan this room again for a full photo view."

    static func mostlyLeftOut(dropped: Int, total: Int) -> Bool {
        total > 0 && dropped * 2 > total
    }

    static func usable(_ frames: [MeshFrame], resets: [LidarPoseReset]) -> (frames: [MeshFrame], dropped: Int) {
        guard !resets.isEmpty else { return LidarTrackingJump.steadyRun(frames) }
        var cutoffs: [Int: (first: Int, before: Int)] = [:]
        for reset in resets {
            if let known = cutoffs[reset.room], known.before >= reset.firstKeyframeAfter { continue }
            cutoffs[reset.room] = (reset.roomFirstKeyframe, reset.firstKeyframeAfter)
        }
        let kept = frames.filter { frame in
            !cutoffs.values.contains { frame.index >= $0.first && frame.index < $0.before }
        }
        return (kept, frames.count - kept.count)
    }

    static func usableDepthFrames(_ depthFrames: [MeshFrame], resets: [LidarPoseReset], keyframes: [MeshFrame]) -> (frames: [MeshFrame], dropped: Int) {
        guard !resets.isEmpty else { return LidarTrackingJump.within(depthFrames, keyframes: keyframes) }
        var latest: [Int: LidarPoseReset] = [:]
        for reset in resets {
            if let known = latest[reset.room], known.firstKeyframeAfter >= reset.firstKeyframeAfter { continue }
            latest[reset.room] = reset
        }
        var indexRanges: [Range<Int>] = []
        var timeRanges: [Range<Double>] = []
        for reset in latest.values {
            if let first = reset.roomFirstDepthFrame, let after = reset.firstDepthFrameAfter {
                if after > first { indexRanges.append(first..<after) }
                continue
            }
            let start = keyframes.filter { $0.index >= reset.roomFirstKeyframe }.compactMap(\.timestamp).min()
            let end = keyframes.filter { $0.index >= reset.firstKeyframeAfter }.compactMap(\.timestamp).min()
            if let start, let end, end > start { timeRanges.append(start..<end) }
        }
        let kept = depthFrames.filter { frame in
            if indexRanges.contains(where: { $0.contains(frame.index) }) { return false }
            if let time = frame.timestamp, timeRanges.contains(where: { $0.contains(time) }) { return false }
            return true
        }
        return (kept, depthFrames.count - kept.count)
    }
}

enum LidarTrackingJump {
    static let maxSpeedMS: Float = 5
    static let maxTurnDegPerS: Float = 360

    static func isJump(_ frame: MeshFrame) -> Bool {
        frame.linearMPerS > maxSpeedMS || frame.motionDegPerS > maxTurnDegPerS
    }

    static func steadyRun(_ frames: [MeshFrame]) -> (frames: [MeshFrame], dropped: Int) {
        var runs: [[MeshFrame]] = [[]]
        for frame in frames {
            if isJump(frame), !(runs[runs.count - 1].isEmpty) {
                runs.append([])
            }
            runs[runs.count - 1].append(frame)
        }
        var kept = runs[0]
        for run in runs.dropFirst() where run.count > kept.count {
            kept = run
        }
        return (kept, frames.count - kept.count)
    }

    static func steadyTimes(_ keyframes: [MeshFrame]) -> Range<Double> {
        let kept = steadyRun(keyframes).frames
        guard let first = kept.first, let last = kept.last,
              let firstAt = keyframes.firstIndex(where: { $0.index == first.index }),
              let lastAt = keyframes.firstIndex(where: { $0.index == last.index }) else {
            return -Double.infinity..<Double.infinity
        }
        let start = firstAt == 0 ? -Double.infinity : (first.timestamp ?? -Double.infinity)
        let end = lastAt == keyframes.count - 1 ? Double.infinity : (keyframes[lastAt + 1].timestamp ?? Double.infinity)
        return start..<max(start, end)
    }

    static func within(_ frames: [MeshFrame], keyframes: [MeshFrame]) -> (frames: [MeshFrame], dropped: Int) {
        let window = steadyTimes(keyframes)
        let kept = frames.filter { frame in frame.timestamp.map { window.contains($0) } ?? true }
        return (kept, frames.count - kept.count)
    }
}

struct LidarPauseWatch {
    static let showAfterS: TimeInterval = 2

    private var since: TimeInterval?

    mutating func update(_ reason: LidarSkipReason?, at time: TimeInterval) -> LidarSkipReason? {
        guard let reason else {
            since = nil
            return nil
        }
        let start = since ?? time
        since = start
        return time - start >= Self.showAfterS ? reason : nil
    }

    mutating func reset() {
        since = nil
    }
}

struct LidarStairsHint: Equatable {
    static let showSeconds: TimeInterval = 10
    private(set) var shownAt: TimeInterval?

    mutating func update(stairsFound: Bool, at now: TimeInterval) -> Bool {
        if shownAt == nil, stairsFound { shownAt = now }
        guard let shownAt else { return false }
        return now - shownAt < Self.showSeconds
    }

    mutating func reset() {
        shownAt = nil
    }
}

@MainActor
final class LidarRecordingStatus: ObservableObject {
    @Published private(set) var pausedReason: LidarSkipReason?
    @Published private(set) var storageNote: String?
    @Published private(set) var heatNote: String?
    @Published private(set) var tooHot = false
    @Published private(set) var blurNote: String?
    @Published private(set) var stairsNote: String?
    @Published private(set) var holdNote: String?
    @Published private(set) var paceFast = false
    @Published private(set) var paceRatio: Float?
    @Published private(set) var meshUnavailable = false
    private var watch = LidarPauseWatch()

    nonisolated static let slowDownText = "Turn slower for sharp photos."
    nonisolated static let holdStillText = "Hold still for a moment for a sharp photo."
    nonisolated static let stairsText = "Stairs found. Stand at the top and point the phone slowly down the steps and along the railing."
    nonisolated static let paceText = "Slow down"
    nonisolated static let paceOkText = "Pan speed"
    nonisolated static let heatOkText = "The phone temperature is fine."
    nonisolated static let meshUnavailableText = "LiDAR gives no live mesh in this room, so the blue lines can't show. The scan still records depth for the 3D."

    @discardableResult
    func update(_ reason: LidarSkipReason?, at time: TimeInterval) -> Bool {
        let shown = watch.update(reason, at: time)
        guard shown != pausedReason else { return false }
        pausedReason = shown
        return shown != nil
    }

    func clear() {
        watch.reset()
        if pausedReason != nil { pausedReason = nil }
        if heatNote != nil { heatNote = nil }
        if tooHot { tooHot = false }
        if blurNote != nil { blurNote = nil }
        if stairsNote != nil { stairsNote = nil }
        if holdNote != nil { holdNote = nil }
        if paceFast { paceFast = false }
        if paceRatio != nil { paceRatio = nil }
        if meshUnavailable { meshUnavailable = false }
    }

    func setMeshUnavailable(_ unavailable: Bool) {
        if meshUnavailable != unavailable { meshUnavailable = unavailable }
    }

    func setPaceRatio(_ ratio: Float?) {
        if ratio != paceRatio { paceRatio = ratio }
    }

    func setPaceFast(_ fast: Bool) {
        if fast != paceFast { paceFast = fast }
    }

    func setBlurNote(_ note: String?) {
        if note != blurNote { blurNote = note }
    }

    func setHoldNote(_ note: String?) {
        if note != holdNote { holdNote = note }
    }

    func setStairsNote(_ note: String?) {
        if note != stairsNote { stairsNote = note }
    }

    func setStorageNote(_ note: String?) {
        if note != storageNote { storageNote = note }
    }

    func setHeatNote(_ note: String?) {
        if note != heatNote { heatNote = note }
    }

    func setTooHot(_ value: Bool) {
        if value != tooHot { tooHot = value }
    }

    nonisolated static func heatNote(_ state: ProcessInfo.ThermalState) -> String? {
        switch state {
        case .serious:
            return vuuroLocalized("The phone is getting hot. Finish this room, then let it cool down.")
        case .critical:
            return vuuroLocalized("The phone is too hot. This room is finished now, let the phone cool down.")
        case .nominal, .fair:
            return nil
        @unknown default:
            return nil
        }
    }

    nonisolated static func warnsWhenStuck(_ reason: LidarSkipReason) -> Bool {
        switch reason {
        case .notMoved, .waiting: return false
        case .noFrame, .sameFrame, .trackingNotAvailable, .trackingInitializing, .trackingExcessiveMotion, .trackingInsufficientFeatures, .trackingRelocalizing, .trackingLimitedOther, .noDepth, .writerBusy, .writeFailed, .pollStalled, .poseJump, .lowStorage, .appInactive: return true
        }
    }

    nonisolated static func message(_ reason: LidarSkipReason) -> String {
        switch reason {
        case .trackingExcessiveMotion:
            return vuuroLocalized("Slow down. Nothing is being recorded.")
        case .trackingInsufficientFeatures:
            return vuuroLocalized("Point at furniture or a wall edge. Nothing is being recorded.")
        case .lowStorage:
            return vuuroLocalized("Phone storage is full. Finish this room; the plan and mesh are kept.")
        case .trackingInitializing, .trackingRelocalizing, .poseJump:
            return vuuroLocalized("Hold still and point back where you were. Nothing is being recorded.")
        case .noDepth:
            return vuuroLocalized("Point at a wall or the floor nearby. Nothing is being recorded.")
        case .writerBusy, .writeFailed:
            return vuuroLocalized("Still saving. Slow down for a moment.")
        case .appInactive:
            return vuuroLocalized("Recording paused. Come back to the app and keep scanning.")
        case .noFrame, .sameFrame, .trackingNotAvailable, .trackingLimitedOther, .notMoved, .waiting, .pollStalled:
            return vuuroLocalized("LiDAR is not recording. Keep the phone steady and point at the room.")
        }
    }
}

struct LidarPaceGauge: View {
    let ratio: Float
    let fast: Bool

    static let size: CGFloat = 30

    static func tint(ratio: Float, fast: Bool) -> LidarPaceTint {
        if fast { return .tooFast }
        return ratio >= 0.67 ? .nearLimit : .good
    }

    static func fill(_ ratio: Float) -> CGFloat {
        CGFloat(min(1, max(0.04, ratio)))
    }

    static func caption(fast: Bool) -> String {
        fast ? LidarRecordingStatus.paceText : LidarRecordingStatus.paceOkText
    }

    private var color: Color {
        switch Self.tint(ratio: ratio, fast: fast) {
        case .good: return .green
        case .nearLimit: return .orange
        case .tooFast: return .red
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.25), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: Self.fill(ratio))
                    .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.2), value: ratio)
            }
            .frame(width: Self.size, height: Self.size)
            Text(vuuroLocalized(Self.caption(fast: fast)))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vuuroLocalized(Self.caption(fast: fast)))
    }
}

enum LidarPaceTint: Equatable {
    case good
    case nearLimit
    case tooFast
}

struct LidarHeatButton: View {
    @ObservedObject var status: LidarRecordingStatus
    @State private var showsText = false

    static let textWidth: CGFloat = 230

    static func text(_ note: String?) -> String {
        note ?? vuuroLocalized(LidarRecordingStatus.heatOkText)
    }

    private var hot: Bool { status.heatNote != nil }

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                showsText.toggle()
            }
        } label: {
            Image(systemName: hot ? "thermometer.high" : "thermometer.medium")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(hot ? Color.red : Color.white)
                .frame(width: 34, height: 34)
                .background(Color.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("capture.heatButton")
        .accessibilityLabel(Self.text(status.heatNote))
        .overlay(alignment: .leading) {
            if showsText {
                Text(Self.text(status.heatNote))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(width: Self.textWidth, alignment: .leading)
                    .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .offset(x: 42)
                    .transition(.scale(scale: 0.05, anchor: .leading).combined(with: .opacity))
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.3)) { showsText = false }
                    }
                    .accessibilityIdentifier("capture.lidarHeat")
            }
        }
        .zIndex(1)
        .onAppear {
            if hot { reveal() }
        }
        .onChange(of: status.heatNote) { old, new in
            if new != nil, new != old {
                reveal()
            } else if new == nil, old != nil {
                withAnimation(.easeInOut(duration: 0.3)) { showsText = false }
            }
        }
    }

    private func reveal() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showsText = true }
    }
}

struct LidarScanSideGauges: View {
    @ObservedObject var status: LidarRecordingStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let ratio = status.paceRatio, status.pausedReason == nil {
                LidarPaceGauge(ratio: ratio, fast: status.paceFast)
                    .accessibilityIdentifier("capture.lidarPace")
            }
            LidarHeatButton(status: status)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

struct LidarRecordingPausedBanner: View {
    @ObservedObject var status: LidarRecordingStatus

    var body: some View {
        VStack(spacing: 6) {
            if let reason = status.pausedReason {
                line(LidarRecordingStatus.message(reason), icon: "exclamationmark.triangle.fill")
                    .accessibilityIdentifier("capture.lidarPaused")
            }
            if let note = status.storageNote, status.pausedReason != .lowStorage {
                line(note, icon: "internaldrive")
                    .accessibilityIdentifier("capture.lidarStorage")
            }
            if let note = status.holdNote, status.pausedReason == nil {
                line(note, icon: "hand.raised.fill")
                    .accessibilityIdentifier("capture.lidarHoldStill")
            }
            if let note = status.blurNote, status.pausedReason == nil, status.holdNote == nil {
                line(note, icon: "tortoise.fill")
                    .accessibilityIdentifier("capture.lidarSlowDown")
            }
            if let note = status.stairsNote, status.pausedReason == nil {
                line(note, icon: "figure.stairs")
                    .accessibilityIdentifier("capture.lidarStairs")
            }
        }
        .padding(.horizontal, 16)
    }

    private func line(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.top, 8)
    }
}
