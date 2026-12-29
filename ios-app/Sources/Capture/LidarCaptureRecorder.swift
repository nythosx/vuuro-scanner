import ARKit
import CoreImage
import Foundation
import ImageIO
import Metal
import UIKit
import os
import RoomPlan

struct LidarRoomBox: Codable, Equatable {
    var kind: String
    var category: String
    var transform: [Float]
    var dimensions: [Float]
    var corners: [[Float]]? = nil
    var attributes: [String]? = nil
    var room: Int? = nil
}

struct LidarCaptureStats: Codable, Equatable {
    var frames = 0
    var depthFrames = 0
    var meshAnchors = 0
    var meshVertices = 0
    var meshFaces = 0
    var frameBytes: Int64 = 0
    var meshBytes: Int64 = 0
    var sceneDepthSeen = false
    var meshSeen = false
    var classificationSeen = false
    var worstThermalState = 0
    var lowestFreeMemoryMB = 0
    var writeFailures = 0
    var skippedBusyFrames = 0
    var depthOnlyFrames: Int?
    var depthOnlyBytes: Int64?
    var smoothedDepthOnlyFrames: Int?
    var lowestFreeDiskMB: Int?
    var poseResets: Int?
    var poseResetEvents: [LidarPoseReset]?
    var highResFrames: Int?
    var highResBytes: Int64?
    var thermalEvents: [LidarThermalEvent]?

    var totalBytes: Int64 { frameBytes + meshBytes + (depthOnlyBytes ?? 0) }

    enum CodingKeys: String, CodingKey {
        case frames
        case depthFrames = "depth_frames"
        case meshAnchors = "mesh_anchors"
        case meshVertices = "mesh_vertices"
        case meshFaces = "mesh_faces"
        case frameBytes = "frame_bytes"
        case meshBytes = "mesh_bytes"
        case sceneDepthSeen = "scene_depth_seen"
        case meshSeen = "mesh_seen"
        case classificationSeen = "classification_seen"
        case worstThermalState = "worst_thermal_state"
        case lowestFreeMemoryMB = "lowest_free_memory_mb"
        case writeFailures = "write_failures"
        case skippedBusyFrames = "skipped_busy_frames"
        case depthOnlyFrames = "depth_only_frames"
        case depthOnlyBytes = "depth_only_bytes"
        case smoothedDepthOnlyFrames = "smoothed_depth_only_frames"
        case lowestFreeDiskMB = "lowest_free_disk_mb"
        case poseResets = "pose_resets"
        case poseResetEvents = "pose_reset_events"
        case highResFrames = "high_res_frames"
        case highResBytes = "high_res_bytes"
        case thermalEvents = "thermal_events"
    }
}

struct LidarSessionConfigReport: Codable, Equatable {
    var sceneDepth: Bool
    var smoothedSceneDepth: Bool
    var sceneReconstruction: String
    var videoWidth: Int? = nil
    var videoHeight: Int? = nil
    var videoFps: Int? = nil
    var fourKAvailable: Bool? = nil
    var highResRecommended: Bool? = nil

    static let settleLimitS: TimeInterval = 10

    var hasMesh: Bool {
        sceneReconstruction == "mesh" || sceneReconstruction == "mesh_with_classification"
    }

    static func settled(_ report: LidarSessionConfigReport, secondsSinceFirstRead: TimeInterval) -> Bool {
        report.hasMesh || secondsSinceFirstRead >= settleLimitS
    }

    enum CodingKeys: String, CodingKey {
        case sceneDepth = "scene_depth"
        case smoothedSceneDepth = "smoothed_scene_depth"
        case sceneReconstruction = "scene_reconstruction"
        case videoWidth = "video_width"
        case videoHeight = "video_height"
        case videoFps = "video_fps"
        case fourKAvailable = "four_k_available"
        case highResRecommended = "high_res_recommended"
    }
}

struct LidarRoomRunReport: Codable, Equatable {
    var room: Int
    var roomPlanConfig: LidarSessionConfigReport? = nil
    var configAfter: LidarSessionConfigReport? = nil
    var configAtEnd: LidarSessionConfigReport? = nil
    var meshFacesAtStart = 0
    var meshFacesMax = 0
    var newMeshAnchors = 0
    var depthSeen = false
    var keyframes = 0
    var depthOnlyFrames = 0
    var durationS: Double = 0
    var blurryKeyframes: Int? = nil
    var medianBlurPx: Double? = nil
    var medianExposureMs: Double? = nil
    var heldKeyframes: Int? = nil
    var heldStillBlurry: Int? = nil
    var heldSharperKept: Int? = nil
    var holdEnds: [String: Int]? = nil
    var holdNoteShown: Int? = nil
    var medianLightLumens: Double? = nil
    var medianSubjectDistanceM: Double? = nil
    var highResTaken: Int? = nil
    var highResFailed: Int? = nil
    var highResSkipped: [String: Int]? = nil
    var worstThermalState: Int? = nil
    var secondsWarm: Double? = nil
    var secondsHot: Double? = nil
    var averageCpuPercent: Double? = nil
    var peakCpuPercent: Double? = nil
    var secondsEased: Double? = nil
    var cpuSeconds: Double? = nil
    var workS: [String: Double]? = nil
    var smoothedDepthDroppedS: Double? = nil

    var meshGrew: Bool { newMeshAnchors > 0 || meshFacesMax > meshFacesAtStart }

    enum CodingKeys: String, CodingKey {
        case room
        case roomPlanConfig = "roomplan_config"
        case configAfter = "config_after"
        case configAtEnd = "config_at_end"
        case meshFacesAtStart = "mesh_faces_at_start"
        case meshFacesMax = "mesh_faces_max"
        case newMeshAnchors = "new_mesh_anchors"
        case depthSeen = "depth_seen"
        case keyframes
        case depthOnlyFrames = "depth_only_frames"
        case durationS = "duration_s"
        case blurryKeyframes = "blurry_keyframes"
        case medianBlurPx = "median_blur_px"
        case medianExposureMs = "median_exposure_ms"
        case heldKeyframes = "held_keyframes"
        case heldStillBlurry = "held_still_blurry"
        case heldSharperKept = "held_sharper_kept"
        case holdEnds = "hold_ends"
        case holdNoteShown = "hold_note_shown"
        case medianLightLumens = "median_light_lumens"
        case medianSubjectDistanceM = "median_subject_distance_m"
        case highResTaken = "high_res_taken"
        case highResFailed = "high_res_failed"
        case highResSkipped = "high_res_skipped"
        case worstThermalState = "worst_thermal_state"
        case secondsWarm = "seconds_warm"
        case secondsHot = "seconds_hot"
        case averageCpuPercent = "average_cpu_percent"
        case peakCpuPercent = "peak_cpu_percent"
        case secondsEased = "seconds_eased"
        case cpuSeconds = "cpu_s"
        case workS = "work_s"
        case smoothedDepthDroppedS = "smoothed_depth_dropped_s"
    }
}

struct LidarCaptureManifest: Codable, Equatable {
    var version = 1
    var createdAt: String
    var updatedAt: String
    var device: String
    var deviceName: String? = nil
    var systemVersion: String
    var supportsSceneDepth: Bool
    var supportsMeshClassification: Bool
    var roomPlanConfig: LidarSessionConfigReport?
    var configAugmented = false
    var configAfter: LidarSessionConfigReport?
    var configNotes: [String] = []
    var roomRuns = 0
    var durationS: Double = 0
    var stats = LidarCaptureStats()
    var sessionId: String? = nil
    var liveCoverage: LidarLiveCoverage? = nil
    var liveCoverageRooms: [LidarLiveCoverage]? = nil
    var recordingGaps: [LidarRecordingGap]? = nil
    var skipReasons: [String: Int]? = nil
    var roomReports: [LidarRoomRunReport]? = nil
    var appEvents: [String]? = nil

    enum CodingKeys: String, CodingKey {
        case version
        case appEvents = "app_events"
        case roomReports = "room_reports"
        case sessionId = "session_id"
        case recordingGaps = "recording_gaps"
        case skipReasons = "skip_reasons"
        case liveCoverage = "live_coverage"
        case liveCoverageRooms = "live_coverage_rooms"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case device
        case deviceName = "device_name"
        case systemVersion = "system_version"
        case supportsSceneDepth = "supports_scene_depth"
        case supportsMeshClassification = "supports_mesh_classification"
        case roomPlanConfig = "roomplan_config"
        case configAugmented = "config_augmented"
        case configAfter = "config_after"
        case configNotes = "config_notes"
        case roomRuns = "room_runs"
        case durationS = "duration_s"
        case stats
    }
}

struct LidarDepthCopy {
    let width: Int
    let height: Int
    let millimeters: Data
    let confidence: Data?
}

struct LidarKeyframe {
    let index: Int
    let image: CIImage
    let imageWidth: Int
    let imageHeight: Int
    let depthData: ARDepthData?
    let transform: [Float]
    let intrinsics: [Float]
    let timestamp: TimeInterval
    let tracking: String
    var motionDegPerS: Float = 0
    var linearMPerS: Float = 0
    var exposureS: Double = 0
    var blurPx: Float = 0
    var lightLumens: Float? = nil
    var subjectDistanceM: Float? = nil
    var holdEnd: String? = nil
    var heldS: Double? = nil
    var fromHeld = false
    var highRes = false
}

struct LidarHeldKeyframe {
    let image: CIImage
    let imageWidth: Int
    let imageHeight: Int
    let depthData: ARDepthData?
    let pose: simd_float4x4
    let intrinsics: simd_float3x3
    let timestamp: TimeInterval
    let motionDegPerS: Float
    let linearMPerS: Float
    let exposureS: Double
    let blurPx: Float
    let lightLumens: Float?
    let subjectDistanceM: Float?
}

struct LidarKeyframeWrite {
    let bytes: Int64
    let hadDepth: Bool
}

struct LidarDepthFrame {
    let index: Int
    let imageWidth: Int
    let imageHeight: Int
    let depthData: ARDepthData
    let smoothed: Bool
    let transform: [Float]
    let intrinsics: [Float]
    let timestamp: TimeInterval
}

struct LidarMeshAnchorCopy {
    let identifier: String
    let transform: [Float]
    let vertexCount: Int
    let faceCount: Int
    let vertices: Data
    let normals: Data?
    let faces: Data
    let classification: Data?
}

struct LidarMeshBox: Equatable {
    var low: SIMD3<Float>
    var high: SIMD3<Float>

    static let padM: Float = 0.05

    var volume: Float {
        let size = simd_max(high - low, SIMD3<Float>(repeating: 0))
        return size.x * size.y * size.z
    }

    func overlap(_ other: LidarMeshBox) -> Float {
        LidarMeshBox(low: simd_max(low, other.low), high: simd_min(high, other.high)).volume
    }

    func contains(_ point: SIMD3<Float>) -> Bool {
        all(point .>= low) && all(point .<= high)
    }

    static let coverSamplesPerSide = 6

    func coveredShare(by others: [LidarMeshBox]) -> Float {
        let touching = others.filter { overlap($0) > 0 }
        guard !touching.isEmpty else { return 0 }
        let side = Self.coverSamplesPerSide
        let step = (high - low) / Float(side)
        var covered = 0
        for i in 0..<side {
            for j in 0..<side {
                for k in 0..<side {
                    let point = low + step * SIMD3<Float>(Float(i) + 0.5, Float(j) + 0.5, Float(k) + 0.5)
                    if touching.contains(where: { $0.contains(point) }) {
                        covered += 1
                    }
                }
            }
        }
        return Float(covered) / Float(side * side * side)
    }

    static func of(_ copy: LidarMeshAnchorCopy) -> LidarMeshBox? {
        guard copy.transform.count == 16, copy.vertexCount > 0, copy.vertices.count >= copy.vertexCount * 12 else { return nil }
        let t = copy.transform
        let matrix = simd_float4x4(
            SIMD4<Float>(t[0], t[1], t[2], t[3]),
            SIMD4<Float>(t[4], t[5], t[6], t[7]),
            SIMD4<Float>(t[8], t[9], t[10], t[11]),
            SIMD4<Float>(t[12], t[13], t[14], t[15])
        )
        var low = SIMD3<Float>(repeating: .infinity)
        var high = SIMD3<Float>(repeating: -.infinity)
        copy.vertices.withUnsafeBytes { raw in
            for i in 0..<copy.vertexCount {
                let x = raw.loadUnaligned(fromByteOffset: i * 12, as: Float.self)
                let y = raw.loadUnaligned(fromByteOffset: i * 12 + 4, as: Float.self)
                let z = raw.loadUnaligned(fromByteOffset: i * 12 + 8, as: Float.self)
                let world = matrix * SIMD4<Float>(x, y, z, 1)
                let point = SIMD3<Float>(world.x, world.y, world.z)
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
        }
        guard low.x.isFinite, high.x.isFinite else { return nil }
        let pad = SIMD3<Float>(repeating: padM)
        return LidarMeshBox(low: low - pad, high: high + pad)
    }
}

struct LidarMeshKeep {
    static let shrinkShare = 0.5
    static let coveredShare: Float = 0.5

    private(set) var pieces: [String: LidarMeshAnchorCopy] = [:]
    private(set) var order: [String] = []
    private var boxes: [String: LidarMeshBox] = [:]
    private var currentIds: Set<String> = []

    var all: [LidarMeshAnchorCopy] {
        let currentBoxes = currentIds.compactMap { boxes[$0] }
        return order.compactMap { id -> LidarMeshAnchorCopy? in
            guard let copy = pieces[id] else { return nil }
            if currentIds.contains(id) { return copy }
            guard let box = boxes[id], box.volume > 0 else { return copy }
            return box.coveredShare(by: currentBoxes) >= Self.coveredShare ? nil : copy
        }
    }

    var faceCount: Int { all.reduce(0) { $0 + $1.faceCount } }

    mutating func update(_ current: [LidarMeshAnchorCopy]) -> (kept: Int, current: Int) {
        currentIds = Set(current.map(\.identifier))
        for copy in current {
            if pieces[copy.identifier] == nil { order.append(copy.identifier) }
            pieces[copy.identifier] = copy
            boxes[copy.identifier] = LidarMeshBox.of(copy)
        }
        return (faceCount, current.reduce(0) { $0 + $1.faceCount })
    }

    static func shrank(kept: Int, current: Int) -> Bool {
        kept > 0 && Double(current) < Double(kept) * shrinkShare
    }

    mutating func clear() {
        pieces = [:]
        order = []
        boxes = [:]
        currentIds = []
    }
}

@MainActor
final class LidarCaptureRecorder {
    static let keyframeMinDistanceM: Float = 0.3
    static let keyframeMinTurnDeg: Float = 15
    static let keyframeHoldMaxDistanceM: Float = 0.6
    static let keyframeHoldMaxTurnDeg: Float = 30
    static let paceHapticMinIntervalS: TimeInterval = 2
    static let meshSnapshotIntervalS: TimeInterval = 10
    static let healthSampleIntervalS: TimeInterval = 1
    static let pollIntervalNanoseconds: UInt64 = 100_000_000
    static let framesFolder = "frames"
    static let meshFolder = "mesh"
    static let roomBoxesName = "roomplan_boxes.json"
    static let depthFramesFolder = "depth_frames"
    static let depthOnlyMinDistanceM: Float = 0.1
    static let depthOnlyMinTurnDeg: Float = 5
    static let depthOnlyMinIntervalS: TimeInterval = LidarHeatPlan.normalDepthOnlyIntervalS

    private(set) var directory: URL?
    private var folderGoneLogged = false
    private(set) var manifest: LidarCaptureManifest?
    private weak var session: ARSession?
    private var pollTask: Task<Void, Never>?
    private var lastPose: simd_float4x4?
    private var lastKeyframeAt: TimeInterval = -.infinity
    private var lastMeshAt: TimeInterval = -.infinity
    private var lastHealthAt = Date.distantPast
    private var startedAt: Date?
    private var frameWriteInFlight = false
    private var meshWriteInFlight = false
    private var frameIndex = 0
    private var latestMeshAnchors: [ARMeshAnchor] = []
    private var finalMeshPending: [ARMeshAnchor]?
    private var meshKeep = LidarMeshKeep()
    private var meshShrinkLogged = false
    private let appObservers = LidarAppObservers()
    static let maxAppEvents = 100
    private var lateConfigChecked = false
    private var augmentDueAt: TimeInterval?
    static let augmentDelayS: TimeInterval = 0.5
    private var configAfterDueAt: TimeInterval?
    private var configAfterFirstReadAt: TimeInterval?
    static let configAfterDelayS: TimeInterval = 1
    static let configCheckIntervalS: TimeInterval = 3
    static let maxRestoresPerRoom = 5
    private var nextConfigCheckAt: TimeInterval = .infinity
    private var roomRestores = 0
    private var restoreLimitLogged = false
    static let meshKickAfterS: TimeInterval = 20
    static let meshUnavailableAfterKickS: TimeInterval = 15
    private var meshKickedAt: TimeInterval = 0
    private var roomStartedUptime: TimeInterval = 0
    private var meshKicked = false
    private var lastFrameMeshPieces = 0
    private var roomBoxes: [LidarRoomBox] = []
    private var lastDepthPose: simd_float4x4?
    private var lastDepthAt: TimeInterval = -.infinity
    private var depthWriteInFlight = false
    private var depthIndex = 0
    private var gaps = LidarGapTracker()
    private var lastFrameTimestamp: TimeInterval?
    private var poseFilter = LidarPoseJumpFilter()
    private var motion = LidarMotionSpeed()
    private var roomFirstKeyframe = 1
    private var roomFirstDepthFrame = 1
    private var storageLevel = LidarStorageBudget.Level.ok
    private var lastStorageAt = Date.distantPast
    private var storageReadFailed = false
    private var pendingRoomConfig: (before: LidarSessionConfigReport?, after: LidarSessionConfigReport?)?
    private var earlierMeshAnchorIds: Set<UUID> = []
    private var roomMeshAnchorIds: Set<UUID> = []
    private var roomStartedAt: Date?

    var roomSeconds: Double? {
        roomStartedAt.map { Date().timeIntervalSince($0) }
    }
    private var roomStartFrames = 0
    private var roomBlurs: [Float] = []
    private var slowDownShown = 0
    private var stairsHint = LidarStairsHint()
    private var roomExposures: [Double] = []
    private var keyframeHeld = false
    private var releasingHeldKeyframe = false
    private var bestHeld: LidarHeldKeyframe?
    private var heldSince: TimeInterval?
    private var roomHeldBestKept = 0
    private var roomHoldEnds: [String: Int] = [:]
    private var roomHoldNoteShown = 0
    private var roomLights: [Float] = []
    private var roomDistances: [Float] = []
    private var highResInFlight = false
    private var lastHighResPose: simd_float4x4?
    private var lastHighResAt: TimeInterval = -.infinity
    private var roomHighResTaken = 0
    private var roomHighResFailures = 0
    private var roomHighResSkips: [String: Int] = [:]
    private var videoFxPerWidth: (fx: Float, width: Float)?
    private var holdNoteHiddenAt: TimeInterval = -.infinity
    private var heatEased = false
    private var heatWarm = false
    private var highResOn = false
    private var lastThermalState: Int?
    private var lastCpuClock: clock_t?
    private var lastCpuAt: Date?
    private var roomWorstThermal = 0
    private var roomSecondsWarm: Double = 0
    private var roomSecondsHot: Double = 0
    private var roomSecondsEased: Double = 0
    private var roomCpuSum: Double = 0
    private var roomCpuSamples = 0
    private var roomCpuPeak: Double = 0
    private var roomCpuSeconds: Double = 0
    private var smoothedDepthDropped = false
    private var roomConfigPrepared = false
    private var smoothedSwitchedAt: TimeInterval = -.infinity
    private var roomSecondsSmoothedDropped: Double = 0
    private var lastPaceHapticAt: TimeInterval = -.infinity
    private var paceBlur: Float = 0
    private var paceWalk: Float = 0
    private var blurryHoldNoteUntil: TimeInterval = -.infinity
    private var roomBlurryHoldWarnings = 0
    private let paceHaptic = UIImpactFeedbackGenerator(style: .light)
    private var roomHeldKeyframes = 0
    private var roomHeldStillBlurry = 0
    private var roomStartDepthOnly = 0
    private let writer = LidarCaptureWriter()
    let coverage = ScanCoverageTracker()
    let status = LidarRecordingStatus()

    func prepareSession(_ session: ARSession, deferred: Bool = true) {
        ensureDirectory()
        if deferred, session.configuration is ARWorldTrackingConfiguration {
            augmentDueAt = ProcessInfo.processInfo.systemUptime + Self.augmentDelayS
            DiagnosticsLog.shared.record(String(format: "LiDAR recorder: RoomPlan started, depth and mesh are added in %.1f s", Self.augmentDelayS), category: .state)
            return
        }
        augmentDueAt = nil
        let current = session.configuration as? ARWorldTrackingConfiguration
        var notes: [String] = []
        if let current {
            manifest?.roomPlanConfig = Self.report(current)
        } else {
            notes.append("RoomPlan session has no ARWorldTrackingConfiguration: \(String(describing: session.configuration.map { type(of: $0) }))")
        }
        guard let current, let updated = current.copy() as? ARWorldTrackingConfiguration else {
            manifest?.configNotes.append(contentsOf: notes)
            DiagnosticsLog.shared.record("LiDAR recorder: \(notes.joined(separator: "; "))", category: .state)
            persistManifest()
            return
        }
        var changed = false
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth), !updated.frameSemantics.contains(.sceneDepth) {
            updated.frameSemantics.insert(.sceneDepth)
            changed = true
        }
        let smoothedSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth)
        smoothedDepthDropped = smoothedSupported && heatEased && !current.frameSemantics.contains(.smoothedSceneDepth)
        if smoothedSupported, !smoothedDepthDropped, !updated.frameSemantics.contains(.smoothedSceneDepth) {
            updated.frameSemantics.insert(.smoothedSceneDepth)
            changed = true
        }
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification), !updated.sceneReconstruction.contains(.meshWithClassification) {
            updated.sceneReconstruction.insert(.meshWithClassification)
            changed = true
        }
        roomConfigPrepared = true
        if smoothedDepthDropped {
            smoothedSwitchedAt = ProcessInfo.processInfo.systemUptime
            notes.append("Smoothed depth left off because the phone is hot")
        }
        if changed {
            session.run(updated)
            manifest?.configAugmented = true
            notes.append("Added the missing depth or mesh options to RoomPlan's own configuration without resetting tracking")
        } else {
            notes.append("RoomPlan's configuration already had depth and mesh, nothing changed")
        }
        manifest?.configAfter = nil
        configAfterFirstReadAt = nil
        configAfterDueAt = ProcessInfo.processInfo.systemUptime + Self.configAfterDelayS
        recordRoomConfig(before: Self.report(current), after: nil)
        manifest?.configNotes.append(contentsOf: notes)
        DiagnosticsLog.shared.record("LiDAR recorder: \(notes.joined(separator: "; "))", category: .state)
        persistManifest()
    }

    func start(session: ARSession) {
        stopPolling()
        CaptureActivity.started(self)
        ExposureCap.applyIfEnabled()
        self.session = session
        ensureDirectory()
        watchAppEvents()
        lastPose = nil
        coverage.startRoom()
        gaps.startRoom(at: ProcessInfo.processInfo.systemUptime)
        lastFrameTimestamp = nil
        poseFilter.reset()
        motion.reset()
        paceBlur = 0
        paceWalk = 0
        blurryHoldNoteUntil = -.infinity
        roomBlurryHoldWarnings = 0
        roomBlurs = []
        slowDownShown = 0
        stairsHint.reset()
        roomExposures = []
        keyframeHeld = false
        bestHeld = nil
        heldSince = nil
        roomHeldBestKept = 0
        roomHoldEnds = [:]
        roomHoldNoteShown = 0
        roomLights = []
        roomDistances = []
        highResInFlight = false
        lastHighResPose = nil
        lastHighResAt = -.infinity
        roomHighResTaken = 0
        meshShrinkLogged = false
        nextConfigCheckAt = ProcessInfo.processInfo.systemUptime + Self.configCheckIntervalS
        roomRestores = 0
        restoreLimitLogged = false
        roomStartedUptime = ProcessInfo.processInfo.systemUptime
        meshKicked = false
        meshKickedAt = 0
        augmentDueAt = nil
        roomHighResFailures = 0
        roomHighResSkips = [:]
        highResOn = HighResPhotoSettings.isEnabled
        videoFxPerWidth = nil
        holdNoteHiddenAt = -.infinity
        lastThermalState = nil
        lastCpuClock = nil
        lastCpuAt = nil
        roomWorstThermal = 0
        roomSecondsWarm = 0
        roomSecondsHot = 0
        roomSecondsEased = 0
        roomCpuSum = 0
        roomCpuSamples = 0
        roomCpuPeak = 0
        roomCpuSeconds = 0
        roomSecondsSmoothedDropped = 0
        smoothedDepthDropped = false
        roomConfigPrepared = false
        LidarWorkMeter.shared.reset()
        UIDevice.current.isBatteryMonitoringEnabled = true
        roomHeldKeyframes = 0
        roomHeldStillBlurry = 0
        roomFirstKeyframe = frameIndex + 1
        roomFirstDepthFrame = depthIndex + 1
        status.clear()
        lastStorageAt = .distantPast
        if startedAt == nil { startedAt = Date() }
        manifest?.roomRuns += 1
        beginRoomReport()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let recorder = self else { return }
                recorder.sample()
                try? await Task.sleep(nanoseconds: Self.pollIntervalNanoseconds)
            }
        }
    }

    func recordRoom(_ room: CapturedRoom) {
        guard let directory else { return }
        roomBoxes.append(contentsOf: Self.numbered(Self.boxes(from: room), after: roomBoxes))
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(roomBoxes).write(to: directory.appendingPathComponent(Self.roomBoxesName), options: .atomic)
        } catch {
            manifest?.stats.writeFailures += 1
            DiagnosticsLog.shared.record("LiDAR recorder could not save the RoomPlan boxes: \(error.localizedDescription)", category: .error)
        }
    }

    nonisolated static func numbered(_ boxes: [LidarRoomBox], after earlier: [LidarRoomBox]) -> [LidarRoomBox] {
        let index = (earlier.compactMap(\.room).max() ?? -1) + 1
        return boxes.map { box in
            var numbered = box
            numbered.room = index
            return numbered
        }
    }

    static func boxes(from room: CapturedRoom) -> [LidarRoomBox] {
        var boxes: [LidarRoomBox] = []
        for door in room.doors {
            boxes.append(LidarRoomBox(kind: "door", category: "door", transform: flatten(door.transform), dimensions: [door.dimensions.x, door.dimensions.y, door.dimensions.z]))
        }
        for wall in room.walls {
            boxes.append(LidarRoomBox(kind: "wall", category: "wall", transform: flatten(wall.transform), dimensions: [wall.dimensions.x, wall.dimensions.y, wall.dimensions.z]))
        }
        for opening in room.openings {
            boxes.append(LidarRoomBox(kind: "opening", category: "opening", transform: flatten(opening.transform), dimensions: [opening.dimensions.x, opening.dimensions.y, opening.dimensions.z]))
        }
        for window in room.windows {
            boxes.append(LidarRoomBox(kind: "window", category: "window", transform: flatten(window.transform), dimensions: [window.dimensions.x, window.dimensions.y, window.dimensions.z]))
        }
        for floor in room.floors {
            let corners = CapturedRoomExporter.worldCorners(transform: floor.transform, dimensions: floor.dimensions, polygonCorners: floor.polygonCorners)
            boxes.append(LidarRoomBox(kind: "floor", category: "floor", transform: flatten(floor.transform), dimensions: [floor.dimensions.x, floor.dimensions.y, floor.dimensions.z], corners: corners.map { $0.map(Float.init) }))
        }
        for object in room.objects {
            let attributes = object.attributes.map { "\(type(of: $0)).\($0)" }
            boxes.append(LidarRoomBox(kind: "object", category: String(describing: object.category), transform: flatten(object.transform), dimensions: [object.dimensions.x, object.dimensions.y, object.dimensions.z], attributes: attributes.isEmpty ? nil : attributes))
        }
        return boxes
    }

    func stop() {
        CaptureActivity.stopped(self)
        ExposureCap.restore()
        guard pollTask != nil else { return }
        releaseHeldKeyframe()
        stopPolling()
        stopWatchingAppEvents()
        status.clear()
        if let gap = gaps.finishRoom(at: ProcessInfo.processInfo.systemUptime) {
            logGap(gap)
        }
        storeGaps()
        endRoomReport()
        if !latestMeshAnchors.isEmpty, !captureFolderGone() {
            if meshWriteInFlight {
                finalMeshPending = latestMeshAnchors
            } else {
                snapshotMesh(latestMeshAnchors, at: Date().timeIntervalSince1970)
            }
        }
        if let summary = coverage.finishRoom() {
            manifest?.liveCoverage = summary
            var rooms = manifest?.liveCoverageRooms ?? []
            rooms.append(summary)
            manifest?.liveCoverageRooms = rooms
        }
        persistManifest()
    }

    private func releaseHeldKeyframe() {
        guard keyframeHeld, let session, let directory, manifest != nil, let frame = session.currentFrame else { return }
        guard LidarSkipReason.tracking(frame.camera.trackingState) == nil else { return }
        let column = frame.camera.transform.columns.3
        let mark = GapMark(uptime: ProcessInfo.processInfo.systemUptime, position: SIMD3<Float>(column.x, column.y, column.z))
        releasingHeldKeyframe = true
        let skipped = sampleKeyframe(frame, at: frame.timestamp, directory: directory, mark: mark)
        releasingHeldKeyframe = false
        DiagnosticsLog.shared.record(skipped == nil ? "The room ended during a hold, the last photo was kept" : "The room ended during a hold, the last photo could not be kept: \(skipped?.label ?? "")", category: .state)
    }

    private func watchAppEvents() {
        guard appObservers.tokens.isEmpty else { return }
        let events: [(Notification.Name, String)] = [
            (UIApplication.willResignActiveNotification, "app inactive"),
            (UIApplication.didBecomeActiveNotification, "app active"),
            (UIApplication.userDidTakeScreenshotNotification, "screenshot")
        ]
        appObservers.tokens = events.map { name, label in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.recordAppEvent(label) }
            }
        }
    }

    private func stopWatchingAppEvents() {
        appObservers.removeAll()
    }

    @discardableResult
    func markMoment() -> Bool {
        recordAppEvent("marked by tester")
    }

    func recordSessionEnd(error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        recordAppEvent("room session ended by error \(nsError.domain) \(nsError.code): \(String(describing: error))", whileRecording: false)
    }

    @discardableResult
    private func recordAppEvent(_ label: String, whileRecording: Bool = true) -> Bool {
        guard !whileRecording || pollTask != nil, directory != nil, manifest != nil else { return false }
        let elapsed = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        var events = manifest?.appEvents ?? []
        guard events.count < Self.maxAppEvents else { return false }
        events.append(String(format: "%.1f s: %@ (room %ld)", elapsed, label, manifest?.roomRuns ?? 0))
        manifest?.appEvents = events
        DiagnosticsLog.shared.record("LiDAR recorder: \(label) at \(String(format: "%.1f", elapsed)) s", category: .state)
        return persistManifest()
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func ensureDirectory() {
        guard directory == nil else { return }
        LidarCaptureLibrary.pruneOld(keeping: ScanHistoryStore.shared.entriesWithoutTokens())
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(8))"
        let url = LidarCaptureLibrary.rootDirectory.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url.appendingPathComponent(Self.framesFolder, isDirectory: true), withIntermediateDirectories: true)
            directory = url
            let now = ISO8601DateFormatter().string(from: Date())
            let model = Self.deviceModel()
            manifest = LidarCaptureManifest(
                createdAt: now,
                updatedAt: now,
                device: model,
                deviceName: LidarDeviceName.display(model),
                systemVersion: UIDevice.current.systemVersion,
                supportsSceneDepth: ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth),
                supportsMeshClassification: ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
            )
            manifest?.stats.lowestFreeMemoryMB = Int(os_proc_available_memory() / 1_048_576)
        } catch {
            DiagnosticsLog.shared.record("LiDAR recorder could not create its folder: \(error.localizedDescription)", category: .error)
        }
    }

    private func sample() {
        guard let session, let directory, manifest != nil else { return }
        let workStarted = LidarWorkMeter.threadSeconds()
        defer { LidarWorkMeter.shared.add(.mainLoop, since: workStarted) }
        let uptime = ProcessInfo.processInfo.systemUptime
        gaps.tick(at: uptime)
        if let due = augmentDueAt, uptime >= due {
            augmentDueAt = nil
            prepareSession(session, deferred: false)
        }
        guard let frame = session.currentFrame else {
            gaps.skipped(.noFrame)
            showPause(.noFrame, at: uptime)
            return
        }
        let isSameFrame = frame.timestamp == lastFrameTimestamp
        lastFrameTimestamp = frame.timestamp
        let position = SIMD3<Float>(frame.camera.transform.columns.3.x, frame.camera.transform.columns.3.y, frame.camera.transform.columns.3.z)
        gaps.seen(position: position)
        if !isSameFrame {
            motion.update(frame.camera.transform, at: frame.timestamp)
            updatePace(frame)
        }
        sampleHealth()
        if let due = configAfterDueAt, uptime >= due, let configuration = session.configuration as? ARWorldTrackingConfiguration {
            readConfigAfter(configuration, at: uptime)
        }
        if uptime >= nextConfigCheckAt {
            nextConfigCheckAt = uptime + Self.configCheckIntervalS
            restoreLostOptions(session, at: uptime)
        }
        if !lateConfigChecked, augmentDueAt == nil, manifest?.roomPlanConfig == nil, let configuration = session.configuration {
            lateConfigChecked = true
            let elapsed = startedAt.map { Date().timeIntervalSince($0) } ?? 0
            manifest?.configNotes.append(String(format: "RoomPlan configuration appeared during the scan at %.1f s: %@", elapsed, String(describing: type(of: configuration))))
            prepareSession(session, deferred: false)
        }
        let meshAnchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
        lastFrameMeshPieces = meshAnchors.count
        coverage.ingest(frame: frame, meshAnchors: meshAnchors, intervalS: LidarHeatPlan.coverageIntervalS(warm: heatWarm, hot: heatEased))
        updateRoomReport(meshAnchors: meshAnchors, depthSeen: frame.sceneDepth != nil || frame.smoothedSceneDepth != nil)
        if !meshAnchors.isEmpty {
            latestMeshAnchors = meshAnchors
            manifest?.stats.meshSeen = true
            if meshAnchors.contains(where: { $0.geometry.classification != nil }) {
                manifest?.stats.classificationSeen = true
            }
        }
        if frame.sceneDepth != nil || frame.smoothedSceneDepth != nil {
            manifest?.stats.sceneDepthSeen = true
        }
        let now = frame.timestamp
        if !meshAnchors.isEmpty, !meshWriteInFlight, now - lastMeshAt >= LidarHeatPlan.meshIntervalS(eased: heatEased) {
            lastMeshAt = now
            snapshotMesh(meshAnchors, at: now)
        }
        if isSameFrame {
            let reason: LidarSkipReason = UIApplication.shared.applicationState == .active ? .sameFrame : .appInactive
            gaps.skipped(reason)
            showPause(reason, at: uptime)
            return
        }
        let jumpsBefore = poseFilter.jumpsInRow
        let poseIsPlausible = poseFilter.accepts(position, at: frame.timestamp)
        if poseIsPlausible, jumpsBefore + 1 >= LidarPoseJumpFilter.acceptAfterJumps {
            let resets = (manifest?.stats.poseResets ?? 0) + 1
            manifest?.stats.poseResets = resets
            let elapsed = startedAt.map { Date().timeIntervalSince($0) } ?? 0
            var events = manifest?.stats.poseResetEvents ?? []
            events.append(LidarPoseReset(room: manifest?.roomRuns ?? 0, atS: elapsed, roomFirstKeyframe: roomFirstKeyframe, firstKeyframeAfter: frameIndex + 1, roomFirstDepthFrame: roomFirstDepthFrame, firstDepthFrameAfter: depthIndex + 1))
            manifest?.stats.poseResetEvents = events
            bestHeld = nil
            meshKeep.clear()
            DiagnosticsLog.shared.record(String(format: "LiDAR position reset accepted at %.1f s after %ld jumped frames", elapsed, jumpsBefore), category: .state)
        }
        if let reason = LidarSkipReason.tracking(frame.camera.trackingState) {
            gaps.skipped(reason)
            showPause(reason, at: uptime)
            return
        }
        guard poseIsPlausible else {
            gaps.skipped(.poseJump)
            showPause(.poseJump, at: uptime)
            if poseFilter.jumpsInRow == 1 {
                DiagnosticsLog.shared.record("LiDAR frame dropped: the phone position jumped further than it can move between two frames", category: .state)
            }
            return
        }
        if storageLevel == .full {
            gaps.skipped(.lowStorage)
            showPause(.lowStorage, at: uptime)
            return
        }
        let mark = GapMark(uptime: uptime, position: position)
        let depthSkip = sampleDepthOnly(frame, at: now, directory: directory, mark: mark)
        let keyframeSkip = sampleKeyframe(frame, at: now, directory: directory, mark: mark)
        if let depthSkip, let keyframeSkip {
            let reason = LidarSkipReason.moreTelling(depthSkip, keyframeSkip)
            gaps.skipped(reason)
            showPause(LidarRecordingStatus.warnsWhenStuck(reason) ? reason : nil, at: uptime)
        } else {
            showPause(nil, at: uptime)
        }
    }

    private func showPause(_ reason: LidarSkipReason?, at uptime: TimeInterval) {
        guard status.update(reason, at: uptime), let reason else { return }
        DiagnosticsLog.shared.record("LiDAR not recording for \(Int(LidarPauseWatch.showAfterS)) s: \(reason.label). Warning shown.", category: .state)
    }

    private struct GapMark: Sendable {
        let uptime: TimeInterval
        let position: SIMD3<Float>
    }

    private func frameSaved(_ mark: GapMark) {
        guard pollTask != nil, let gap = gaps.recorded(at: mark.uptime, position: mark.position) else { return }
        logGap(gap)
        storeGaps()
        persistManifest()
    }

    nonisolated static func lostOptions(depthSupported: Bool, hasDepth: Bool, smoothedSupported: Bool, hasSmoothed: Bool, meshSupported: Bool, hasMesh: Bool) -> [String] {
        var lost: [String] = []
        if depthSupported && !hasDepth { lost.append("depth") }
        if smoothedSupported && !hasSmoothed { lost.append("smoothed depth") }
        if meshSupported && !hasMesh { lost.append("mesh") }
        return lost
    }

    nonisolated static func meshKickDue(meshOn: Bool, roomMeshPieces: Int, secondsInRoom: TimeInterval, alreadyKicked: Bool) -> Bool {
        meshOn && roomMeshPieces == 0 && secondsInRoom >= meshKickAfterS && !alreadyKicked
    }

    nonisolated static func meshUnavailableDue(kicked: Bool, secondsSinceKick: TimeInterval, roomMeshPieces: Int, alreadyShown: Bool) -> Bool {
        kicked && roomMeshPieces == 0 && secondsSinceKick >= meshUnavailableAfterKickS && !alreadyShown
    }

    private func restoreLostOptions(_ session: ARSession, at uptime: TimeInterval) {
        guard let current = session.configuration as? ARWorldTrackingConfiguration else { return }
        let lost = Self.lostOptions(
            depthSupported: ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth),
            hasDepth: current.frameSemantics.contains(.sceneDepth),
            smoothedSupported: ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth),
            hasSmoothed: current.frameSemantics.contains(.smoothedSceneDepth) || smoothedDepthDropped,
            meshSupported: ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification),
            hasMesh: current.sceneReconstruction.contains(.meshWithClassification)
        )
        guard !lost.isEmpty else {
            let meshOn = current.sceneReconstruction.contains(.meshWithClassification) || current.sceneReconstruction.contains(.mesh)
            let pieces = max(roomMeshAnchorIds.count, lastFrameMeshPieces)
            if pieces > 0, status.meshUnavailable {
                status.setMeshUnavailable(false)
                recordAppEvent("Live mesh arrived after all, the no live mesh note is cleared")
            }
            if Self.meshUnavailableDue(kicked: meshKicked, secondsSinceKick: uptime - meshKickedAt, roomMeshPieces: pieces, alreadyShown: status.meshUnavailable) {
                status.setMeshUnavailable(true)
                recordAppEvent(String(format: "Still no mesh from ARKit %.0f s after the settings were run again, the no live mesh note is shown", uptime - meshKickedAt))
            }
            if Self.meshKickDue(meshOn: meshOn, roomMeshPieces: pieces, secondsInRoom: uptime - roomStartedUptime, alreadyKicked: meshKicked),
               let again = current.copy() as? ARWorldTrackingConfiguration {
                meshKicked = true
                meshKickedAt = uptime
                session.run(again, options: [.resetSceneReconstruction])
                recordAppEvent(String(format: "Mesh is on but ARKit gave no mesh after %.0f s, the same settings were run again with the mesh restarted", uptime - roomStartedUptime))
            }
            return
        }
        guard roomRestores < Self.maxRestoresPerRoom else {
            if !restoreLimitLogged {
                restoreLimitLogged = true
                recordAppEvent("RoomPlan dropped \(lost.joined(separator: ", ")) again, not added back after \(Self.maxRestoresPerRoom) times in this room")
            }
            return
        }
        guard let updated = current.copy() as? ARWorldTrackingConfiguration else { return }
        if lost.contains("depth") { updated.frameSemantics.insert(.sceneDepth) }
        if lost.contains("smoothed depth") { updated.frameSemantics.insert(.smoothedSceneDepth) }
        if lost.contains("mesh") { updated.sceneReconstruction.insert(.meshWithClassification) }
        session.run(updated)
        roomRestores += 1
        recordAppEvent("RoomPlan dropped \(lost.joined(separator: ", ")), added back (\(roomRestores) time(s) in this room)")
    }

    private func readConfigAfter(_ configuration: ARWorldTrackingConfiguration, at uptime: TimeInterval) {
        let firstReadAt = configAfterFirstReadAt ?? uptime
        configAfterFirstReadAt = firstReadAt
        let report = Self.report(configuration)
        let settled = LidarSessionConfigReport.settled(report, secondsSinceFirstRead: uptime - firstReadAt)
        if settled { configAfterDueAt = nil }
        guard settled || report != manifest?.configAfter else { return }
        manifest?.configAfter = report
        if pendingRoomConfig != nil {
            pendingRoomConfig?.after = report
        } else {
            updateLastRoomReport { $0.configAfter = report }
        }
        persistManifest()
    }

    private func recordRoomConfig(before: LidarSessionConfigReport?, after: LidarSessionConfigReport?) {
        if let last = manifest?.roomReports?.last, last.room == manifest?.roomRuns, last.roomPlanConfig == nil, pollTask != nil {
            updateLastRoomReport { report in
                report.roomPlanConfig = before
                report.configAfter = after
            }
        } else {
            pendingRoomConfig = (before: before, after: after)
        }
    }

    private func beginRoomReport() {
        guard let manifest else { return }
        var report = LidarRoomRunReport(room: manifest.roomRuns)
        if let pendingRoomConfig {
            report.roomPlanConfig = pendingRoomConfig.before
            report.configAfter = pendingRoomConfig.after
            self.pendingRoomConfig = nil
        }
        let faces = latestMeshAnchors.reduce(0) { $0 + $1.geometry.faces.count }
        report.meshFacesAtStart = faces
        report.meshFacesMax = faces
        earlierMeshAnchorIds.formUnion(roomMeshAnchorIds)
        roomMeshAnchorIds = []
        roomStartedAt = Date()
        roomStartFrames = manifest.stats.frames
        roomStartDepthOnly = manifest.stats.depthOnlyFrames ?? 0
        var reports = manifest.roomReports ?? []
        reports.append(report)
        self.manifest?.roomReports = reports
    }

    private func updateRoomReport(meshAnchors: [ARMeshAnchor], depthSeen: Bool) {
        var fresh = 0
        for anchor in meshAnchors where !earlierMeshAnchorIds.contains(anchor.identifier) {
            if roomMeshAnchorIds.insert(anchor.identifier).inserted { fresh += 1 }
        }
        let faces = meshAnchors.reduce(0) { $0 + $1.geometry.faces.count }
        let newAnchors = roomMeshAnchorIds.count
        guard let last = manifest?.roomReports?.last,
              fresh > 0 || (depthSeen && !last.depthSeen) || faces > last.meshFacesMax else { return }
        updateLastRoomReport { report in
            report.newMeshAnchors = newAnchors
            report.meshFacesMax = max(report.meshFacesMax, faces)
            if depthSeen { report.depthSeen = true }
        }
    }

    private func endRoomReport() {
        guard let stats = manifest?.stats else { return }
        let started = roomStartedAt
        let frames = stats.frames - roomStartFrames
        let depthOnly = (stats.depthOnlyFrames ?? 0) - roomStartDepthOnly
        let configAtEnd = (session?.configuration as? ARWorldTrackingConfiguration).map(Self.report)
        let work = LidarWorkMeter.shared.read()
        let cpuSeconds = roomCpuSamples > 0 ? roomCpuSeconds : nil
        updateLastRoomReport { report in
            report.configAtEnd = configAtEnd
            report.keyframes = frames
            report.depthOnlyFrames = depthOnly
            if !roomBlurs.isEmpty {
                report.blurryKeyframes = roomBlurs.filter { $0 > LidarMotionSpeed.blurryPx }.count
                report.medianBlurPx = Double(LidarMotionSpeed.median(roomBlurs))
                report.medianExposureMs = Double(LidarMotionSpeed.median(roomExposures.map { Float($0 * 1000) }))
                report.heldKeyframes = roomHeldKeyframes
                report.heldStillBlurry = roomHeldStillBlurry
                report.heldSharperKept = roomHeldBestKept
                report.holdEnds = roomHoldEnds
                report.holdNoteShown = roomHoldNoteShown
                if !roomLights.isEmpty { report.medianLightLumens = Double(LidarMotionSpeed.median(roomLights)) }
                if !roomDistances.isEmpty { report.medianSubjectDistanceM = Double(LidarMotionSpeed.median(roomDistances)) }
            }
            report.highResTaken = roomHighResTaken
            report.highResFailed = roomHighResFailures
            report.highResSkipped = roomHighResSkips
            report.worstThermalState = roomWorstThermal
            report.secondsWarm = roomSecondsWarm.rounded()
            report.secondsHot = roomSecondsHot.rounded()
            report.secondsEased = roomSecondsEased.rounded()
            if roomCpuSamples > 0 {
                report.averageCpuPercent = (roomCpuSum / Double(roomCpuSamples)).rounded()
                report.peakCpuPercent = roomCpuPeak.rounded()
                report.cpuSeconds = roomCpuSeconds.rounded()
            }
            report.workS = LidarWorkMeter.keyed(work)
            report.smoothedDepthDroppedS = roomSecondsSmoothedDropped.rounded()
            if let started { report.durationS = Date().timeIntervalSince(started) }
        }
        if let report = manifest?.roomReports?.last {
            DiagnosticsLog.shared.record(
                "LiDAR room \(report.room): mesh \(report.configAtEnd?.sceneReconstruction ?? report.configAfter?.sceneReconstruction ?? "unknown"), \(report.newMeshAnchors) new mesh pieces, triangles \(report.meshFacesAtStart) to \(report.meshFacesMax), depth \(report.depthSeen ? "yes" : "no"), \(report.keyframes) keyframes, \(report.blurryKeyframes ?? 0) with blur above \(Int(LidarMotionSpeed.blurryPx)) px, median blur \(String(format: "%.1f", report.medianBlurPx ?? 0)) px, median exposure \(String(format: "%.1f", report.medianExposureMs ?? 0)) ms, \(report.heldKeyframes ?? 0) waited for a steadier moment, \(report.heldStillBlurry ?? 0) still blurry when the wait ended, \(report.heldSharperKept ?? 0) used a sharper frame from the wait, wait ends \(report.holdEnds ?? [:]), hold still note \(report.holdNoteShown ?? 0) time(s), median light \(String(format: "%.0f", report.medianLightLumens ?? 0)) lm, median subject distance \(String(format: "%.2f", report.medianSubjectDistanceM ?? 0)) m, high resolution photos \(report.highResTaken ?? 0) taken, \(report.highResFailed ?? 0) failed, skipped \(report.highResSkipped ?? [:]), hottest \(LidarHeatPlan.name(report.worstThermalState ?? 0)), \(Int(report.secondsWarm ?? 0)) s warm, \(Int(report.secondsHot ?? 0)) s hot, \(Int(report.secondsEased ?? 0)) s with less work for heat, CPU average \(Int(report.averageCpuPercent ?? 0))% peak \(Int(report.peakCpuPercent ?? 0))%, smoothed depth off for heat \(Int(report.smoothedDepthDroppedS ?? 0)) s, \(LidarWorkMeter.summary(work, cpuSeconds: cpuSeconds))",
                category: .state
            )
        }
    }

    private func updateLastRoomReport(_ change: (inout LidarRoomRunReport) -> Void) {
        guard var reports = manifest?.roomReports, !reports.isEmpty else { return }
        change(&reports[reports.count - 1])
        manifest?.roomReports = reports
    }

    private func logGap(_ gap: LidarRecordingGap) {
        let moved = gap.movedM.map { String(format: ", moved %.1f m, height %+.1f m", $0, gap.heightChangeM ?? 0) } ?? ""
        let reasons = gap.reasonShares.prefix(3).map { String(format: "%@ %.0f%%", $0.reason.label, $0.percent) }.joined(separator: ", ")
        DiagnosticsLog.shared.record(
            String(format: "LiDAR recording gap in room %ld: %.1f s from %.1f s%@%@: %@", gap.room, gap.durationS, gap.startS, moved, gap.atRoomEnd ? ", until the room ended" : "", reasons.isEmpty ? "no samples" : reasons),
            category: .state
        )
    }

    private func storeGaps() {
        let recorded = gaps.gaps
        let totals = gaps.totals
        manifest?.recordingGaps = recorded
        manifest?.skipReasons = totals
    }

    private func updatePace(_ frame: ARFrame) {
        ExposureCap.keep(exposureS: frame.camera.exposureDuration, now: ProcessInfo.processInfo.systemUptime)
        let blur = LidarMotionSpeed.blurPixels(angularDegPerS: motion.angularDegPerS, linearMPerS: motion.linearMPerS, exposureS: frame.camera.exposureDuration, focalPx: frame.camera.intrinsics[0][0], distanceM: LidarMotionSpeed.assumedDistanceM)
        paceBlur = LidarMotionSpeed.smoothedPace(previous: paceBlur, blurPx: blur)
        paceWalk = LidarMotionSpeed.smoothedWalk(previous: paceWalk, mPerS: motion.linearMPerS)
        status.setPaceRatio(LidarMotionSpeed.paceRatio(blurPx: paceBlur))
        let showing = status.paceFast
        let fast = LidarMotionSpeed.paceTooFast(blurPx: paceBlur, walkMPerS: paceWalk, showing: showing)
        guard fast != showing else { return }
        status.setPaceFast(fast)
        guard fast else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastPaceHapticAt >= Self.paceHapticMinIntervalS {
            lastPaceHapticAt = now
            paceHaptic.impactOccurred()
        }
    }

    func noteStairs(found: Bool) {
        updateStairsNote(found: found)
    }

    private func updateStairsNote(found: Bool) {
        let firstTime = found && stairsHint.shownAt == nil
        let show = stairsHint.update(stairsFound: found, at: ProcessInfo.processInfo.systemUptime)
        if firstTime {
            DiagnosticsLog.shared.record("Stairs tip shown: RoomPlan found stairs in this room", category: .state)
        }
        let showing = status.stairsNote != nil
        guard show != showing else { return }
        status.setStairsNote(show ? vuuroLocalized(LidarRecordingStatus.stairsText) : nil)
    }

    private func updateHoldNote(heldForS: TimeInterval, at now: TimeInterval) {
        let showing = status.holdNote != nil
        let show = showing ? heldForS > 0 || now < blurryHoldNoteUntil : LidarMotionSpeed.showsHoldNote(heldForS: heldForS, sinceHiddenS: now - holdNoteHiddenAt)
        guard show != showing else { return }
        status.setHoldNote(show ? vuuroLocalized(LidarRecordingStatus.holdStillText) : nil)
        if show {
            roomHoldNoteShown += 1
        } else {
            holdNoteHiddenAt = now
        }
    }

    private func warnBlurryHold(blurPx: Float, at now: TimeInterval) {
        blurryHoldNoteUntil = now + LidarMotionSpeed.blurryHoldNoteS
        roomBlurryHoldWarnings += 1
        if status.holdNote == nil {
            status.setHoldNote(vuuroLocalized(LidarRecordingStatus.holdStillText))
            roomHoldNoteShown += 1
        }
        if now - lastPaceHapticAt >= Self.paceHapticMinIntervalS {
            lastPaceHapticAt = now
            paceHaptic.impactOccurred()
        }
        DiagnosticsLog.shared.record(String(format: "Hold still note and vibration: the phone moved on before a sharp photo (%.1f px blur), %ld time(s) in this room", blurPx, roomBlurryHoldWarnings), category: .state)
    }

    private func updateSlowDownCue() {
        let showing = status.blurNote != nil
        let show = LidarMotionSpeed.slowDownCue(recentBlurPx: Array(roomBlurs.suffix(LidarMotionSpeed.slowDownWindow)), showing: showing)
        guard show != showing else { return }
        status.setBlurNote(show ? vuuroLocalized(LidarRecordingStatus.slowDownText) : nil)
        if show {
            slowDownShown += 1
            DiagnosticsLog.shared.record("Turn slower cue shown (\(slowDownShown) time(s) in this room): \(LidarMotionSpeed.slowDownShowAt) of the last \(LidarMotionSpeed.slowDownWindow) photos were blurry", category: .state)
        }
    }

    private func sampleKeyframe(_ frame: ARFrame, at now: TimeInterval, directory: URL, mark: GapMark) -> LidarSkipReason? {
        if status.stairsNote != nil {
            updateStairsNote(found: false)
        }
        if status.holdNote != nil, heldSince == nil, now >= blurryHoldNoteUntil {
            updateHoldNote(heldForS: 0, at: now)
        }
        if status.blurNote != nil, LidarMotionSpeed.clearsSlowDownCue(steady: motion.steady, secondsSinceLastKeyframe: now - lastKeyframeAt) {
            status.setBlurNote(nil)
            DiagnosticsLog.shared.record("Turn slower cue hidden: the phone has been steady for \(Int(LidarMotionSpeed.slowDownClearAfterS)) s", category: .state)
        }
        guard now - lastKeyframeAt >= LidarHeatPlan.keyframeIntervalS(warm: heatWarm) else { return .waiting }
        let pose = frame.camera.transform
        if let lastPose, !Self.movedEnough(from: lastPose, to: pose, distance: Self.keyframeMinDistanceM, turnDeg: Self.keyframeMinTurnDeg) { return .notMoved }
        let depthData = Self.usableDepth(frame)
        let intrinsics = frame.camera.intrinsics
        let exposure = frame.camera.exposureDuration
        let subjectDistance = depthData.flatMap { Self.centerDepthM($0.depthMap) }
        let light = frame.lightEstimate.map { Float($0.ambientIntensity) }
        let blur = LidarMotionSpeed.blurPixels(angularDegPerS: motion.angularDegPerS, linearMPerS: motion.linearMPerS, exposureS: exposure, focalPx: intrinsics[0][0], distanceM: subjectDistance ?? LidarMotionSpeed.assumedDistanceM)
        let movedFar = lastPose.map { Self.movedEnough(from: $0, to: pose, distance: Self.keyframeHoldMaxDistanceM, turnDeg: Self.keyframeHoldMaxTurnDeg) } ?? true
        if !releasingHeldKeyframe, LidarMotionSpeed.holdsKeyframe(steady: motion.steady, blurPx: blur, secondsSinceLastKeyframe: now - lastKeyframeAt, movedFar: movedFar) {
            keyframeHeld = true
            if LidarMotionSpeed.keepsHeldCandidate(bestBlurPx: bestHeld?.blurPx, blurPx: blur) {
                let resolution = frame.camera.imageResolution
                bestHeld = LidarHeldKeyframe(
                    image: CIImage(cvPixelBuffer: frame.capturedImage),
                    imageWidth: Int(resolution.width),
                    imageHeight: Int(resolution.height),
                    depthData: depthData,
                    pose: pose,
                    intrinsics: intrinsics,
                    timestamp: now,
                    motionDegPerS: motion.angularDegPerS,
                    linearMPerS: motion.linearMPerS,
                    exposureS: exposure,
                    blurPx: blur,
                    lightLumens: light,
                    subjectDistanceM: subjectDistance
                )
            }
            let since = heldSince ?? now
            heldSince = since
            updateHoldNote(heldForS: now - since, at: now)
            return .waiting
        }
        guard !frameWriteInFlight else {
            manifest?.stats.skippedBusyFrames += 1
            return .writerBusy
        }
        let resolution = frame.camera.imageResolution
        let held = keyframeHeld && LidarMotionSpeed.usesHeldCandidate(bestBlurPx: bestHeld?.blurPx, blurPx: blur) ? bestHeld : nil
        let chosen = held ?? LidarHeldKeyframe(
            image: CIImage(cvPixelBuffer: frame.capturedImage),
            imageWidth: Int(resolution.width),
            imageHeight: Int(resolution.height),
            depthData: depthData,
            pose: pose,
            intrinsics: intrinsics,
            timestamp: now,
            motionDegPerS: motion.angularDegPerS,
            linearMPerS: motion.linearMPerS,
            exposureS: exposure,
            blurPx: blur,
            lightLumens: light,
            subjectDistanceM: subjectDistance
        )
        let holdEnd = keyframeHeld ? LidarMotionSpeed.holdEnd(releasing: releasingHeldKeyframe, movedFar: movedFar, waitedS: now - lastKeyframeAt) : nil
        let heldS = keyframeHeld ? heldSince.map { now - $0 } : nil
        lastPose = chosen.pose
        lastKeyframeAt = now
        frameIndex += 1
        if keyframeHeld {
            roomHeldKeyframes += 1
            if chosen.blurPx > LidarMotionSpeed.gateBlurPx { roomHeldStillBlurry += 1 }
            if held != nil { roomHeldBestKept += 1 }
            if let holdEnd { roomHoldEnds[holdEnd, default: 0] += 1 }
            if LidarMotionSpeed.warnsAfterHold(holdEnd: holdEnd, blurPx: chosen.blurPx) {
                warnBlurryHold(blurPx: chosen.blurPx, at: now)
            }
            keyframeHeld = false
        }
        bestHeld = nil
        heldSince = nil
        updateHoldNote(heldForS: 0, at: now)
        videoFxPerWidth = (chosen.intrinsics[0][0], Float(chosen.imageWidth))
        roomBlurs.append(chosen.blurPx)
        updateSlowDownCue()
        roomExposures.append(chosen.exposureS)
        if let lightLumens = chosen.lightLumens { roomLights.append(lightLumens) }
        if let subjectDistanceM = chosen.subjectDistanceM { roomDistances.append(subjectDistanceM) }
        let keyframe = LidarKeyframe(
            index: frameIndex,
            image: chosen.image,
            imageWidth: chosen.imageWidth,
            imageHeight: chosen.imageHeight,
            depthData: chosen.depthData,
            transform: Self.flatten(chosen.pose),
            intrinsics: [chosen.intrinsics[0][0], chosen.intrinsics[1][1], chosen.intrinsics[2][0], chosen.intrinsics[2][1]],
            timestamp: chosen.timestamp,
            tracking: "normal",
            motionDegPerS: chosen.motionDegPerS,
            linearMPerS: chosen.linearMPerS,
            exposureS: chosen.exposureS,
            blurPx: chosen.blurPx,
            lightLumens: chosen.lightLumens,
            subjectDistanceM: chosen.subjectDistanceM,
            holdEnd: holdEnd,
            heldS: heldS,
            fromHeld: held != nil
        )
        frameWriteInFlight = true
        let writer = self.writer
        Task { [weak self] in
            let result = await writer.writeKeyframe(keyframe, to: directory.appendingPathComponent(Self.framesFolder, isDirectory: true))
            self?.frameWriteFinished(result, mark: mark)
        }
        considerHighRes(sharp: !releasingHeldKeyframe && held == nil && motion.steady && chosen.blurPx <= LidarMotionSpeed.gateBlurPx, pose: pose, at: now, directory: directory)
        return nil
    }

    private func considerHighRes(sharp: Bool, pose: simd_float4x4, at now: TimeInterval, directory: URL) {
        guard highResOn, let session else { return }
        let moved = lastHighResPose.map { Self.movedEnough(from: $0, to: pose, distance: LidarHighResPlan.minDistanceM, turnDeg: LidarHighResPlan.minTurnDeg) } ?? true
        let hot = LidarHeatPlan.isHot(ProcessInfo.processInfo.thermalState)
        let lowStorage = storageLevel != .ok
        if let reason = LidarHighResPlan.skipReason(taken: roomHighResTaken, failures: roomHighResFailures, inFlight: highResInFlight, hot: hot, lowStorage: lowStorage, sharp: sharp, secondsSinceLast: now - lastHighResAt, movedEnough: moved, captureBytes: manifest?.stats.highResBytes ?? 0) {
            if LidarHighResPlan.counted(reason) { roomHighResSkips[reason, default: 0] += 1 }
            return
        }
        highResInFlight = true
        lastHighResAt = now
        let resets = manifest?.stats.poseResets ?? 0
        let room = manifest?.roomRuns ?? 0
        session.captureHighResolutionFrame { [weak self] frame, error in
            Task { @MainActor in
                self?.highResCaptured(frame, error: error, requested: pose, resets: resets, room: room, directory: directory)
            }
        }
    }

    private func highResCaptured(_ frame: ARFrame?, error: Error?, requested: simd_float4x4, resets: Int, room: Int, directory: URL) {
        guard let frame else {
            highResInFlight = false
            roomHighResFailures += 1
            DiagnosticsLog.shared.record("High resolution photo failed (\(roomHighResFailures) in this room): \(error?.localizedDescription ?? "no frame returned")", category: .state)
            if roomHighResFailures == LidarHighResPlan.failuresToStop {
                DiagnosticsLog.shared.record("High resolution photos stopped for this room after \(LidarHighResPlan.failuresToStop) failures", category: .state)
            }
            return
        }
        guard pollTask != nil, manifest?.roomRuns == room, (manifest?.stats.poseResets ?? 0) == resets, LidarSkipReason.tracking(frame.camera.trackingState) == nil else {
            highResInFlight = false
            roomHighResSkips["dropped_position_changed", default: 0] += 1
            return
        }
        let pose = frame.camera.transform
        let intrinsics = frame.camera.intrinsics
        let resolution = frame.camera.imageResolution
        if Self.movedEnough(from: requested, to: pose, distance: LidarHighResPlan.maxPoseDriftM, turnDeg: LidarHighResPlan.maxPoseTurnDeg) {
            highResInFlight = false
            roomHighResSkips["pose_differs", default: 0] += 1
            DiagnosticsLog.shared.record("High resolution photo left out (pose_differs): its position is more than \(LidarHighResPlan.maxPoseDriftM) m or \(Int(LidarHighResPlan.maxPoseTurnDeg)) degrees from the video frame it was asked for", category: .state)
            return
        }
        if let video = videoFxPerWidth, let problem = LidarHighResPlan.mismatch(highResFx: intrinsics[0][0], highResCx: intrinsics[2][0], highResCy: intrinsics[2][1], highResWidth: Float(resolution.width), highResHeight: Float(resolution.height), videoFx: video.fx, videoWidth: video.width) {
            highResInFlight = false
            roomHighResFailures += 1
            roomHighResSkips[problem, default: 0] += 1
            DiagnosticsLog.shared.record("High resolution photo left out (\(problem)): \(Int(resolution.width))x\(Int(resolution.height)) fx \(intrinsics[0][0]) cx \(intrinsics[2][0]) cy \(intrinsics[2][1]), video fx \(video.fx) at width \(Int(video.width))", category: .state)
            return
        }
        let exposure = frame.camera.exposureDuration
        let depthData = Self.usableDepth(frame)
        let subjectDistance = depthData.flatMap { Self.centerDepthM($0.depthMap) }
        let blur = LidarMotionSpeed.blurPixels(angularDegPerS: motion.angularDegPerS, linearMPerS: motion.linearMPerS, exposureS: exposure, focalPx: intrinsics[0][0], distanceM: subjectDistance ?? LidarMotionSpeed.assumedDistanceM)
        frameIndex += 1
        lastHighResPose = pose
        roomHighResTaken += 1
        let keyframe = LidarKeyframe(
            index: frameIndex,
            image: CIImage(cvPixelBuffer: frame.capturedImage),
            imageWidth: Int(resolution.width),
            imageHeight: Int(resolution.height),
            depthData: depthData,
            transform: Self.flatten(pose),
            intrinsics: [intrinsics[0][0], intrinsics[1][1], intrinsics[2][0], intrinsics[2][1]],
            timestamp: frame.timestamp,
            tracking: "normal",
            motionDegPerS: motion.angularDegPerS,
            linearMPerS: motion.linearMPerS,
            exposureS: exposure,
            blurPx: blur,
            lightLumens: frame.lightEstimate.map { Float($0.ambientIntensity) },
            subjectDistanceM: subjectDistance,
            highRes: true
        )
        let writer = self.writer
        Task { [weak self] in
            let result = await writer.writeKeyframe(keyframe, to: directory.appendingPathComponent(Self.framesFolder, isDirectory: true))
            self?.highResWriteFinished(result)
        }
    }

    private func highResWriteFinished(_ result: Result<LidarKeyframeWrite, Error>) {
        highResInFlight = false
        switch result {
        case .success(let write):
            manifest?.stats.frames += 1
            if write.hadDepth { manifest?.stats.depthFrames += 1 }
            manifest?.stats.frameBytes += write.bytes
            let frames = (manifest?.stats.highResFrames ?? 0) + 1
            let bytes = (manifest?.stats.highResBytes ?? 0) + write.bytes
            manifest?.stats.highResFrames = frames
            manifest?.stats.highResBytes = bytes
        case .failure(let error):
            guard !captureFolderGone() else { return }
            manifest?.stats.writeFailures += 1
            roomHighResFailures += 1
            DiagnosticsLog.shared.record("High resolution photo write failed: \(error.localizedDescription)", category: .error)
        }
    }

    private func sampleDepthOnly(_ frame: ARFrame, at now: TimeInterval, directory: URL, mark: GapMark) -> LidarSkipReason? {
        guard now - lastDepthAt >= LidarHeatPlan.depthOnlyIntervalS(eased: heatEased) else { return .waiting }
        guard !depthWriteInFlight else { return .writerBusy }
        let pose = frame.camera.transform
        if let lastDepthPose, !Self.movedEnough(from: lastDepthPose, to: pose, distance: Self.depthOnlyMinDistanceM, turnDeg: Self.depthOnlyMinTurnDeg) { return .notMoved }
        guard let meshDepth = Self.meshDepth(frame) else { return .noDepth }
        lastDepthPose = pose
        lastDepthAt = now
        depthIndex += 1
        let resolution = frame.camera.imageResolution
        let intrinsics = frame.camera.intrinsics
        let record = LidarDepthFrame(
            index: depthIndex,
            imageWidth: Int(resolution.width),
            imageHeight: Int(resolution.height),
            depthData: meshDepth.data,
            smoothed: meshDepth.smoothed,
            transform: Self.flatten(pose),
            intrinsics: [intrinsics[0][0], intrinsics[1][1], intrinsics[2][0], intrinsics[2][1]],
            timestamp: now
        )
        let smoothed = meshDepth.smoothed
        depthWriteInFlight = true
        let writer = self.writer
        Task { [weak self] in
            let result = await writer.writeDepthFrame(record, to: directory.appendingPathComponent(Self.depthFramesFolder, isDirectory: true))
            self?.depthWriteFinished(result, smoothed: smoothed, mark: mark)
        }
        return nil
    }

    private func depthWriteFinished(_ result: Result<Int64, Error>, smoothed: Bool, mark: GapMark) {
        depthWriteInFlight = false
        switch result {
        case .success(let bytes):
            if var stats = manifest?.stats {
                stats.depthOnlyFrames = (stats.depthOnlyFrames ?? 0) + 1
                stats.depthOnlyBytes = (stats.depthOnlyBytes ?? 0) + bytes
                if smoothed { stats.smoothedDepthOnlyFrames = (stats.smoothedDepthOnlyFrames ?? 0) + 1 }
                manifest?.stats = stats
            }
            frameSaved(mark)
        case .failure(let error):
            guard !captureFolderGone() else { return }
            manifest?.stats.writeFailures += 1
            gaps.skipped(.writeFailed)
            DiagnosticsLog.shared.record("LiDAR depth frame write failed: \(error.localizedDescription)", category: .error)
        }
    }

    private func frameWriteFinished(_ result: Result<LidarKeyframeWrite, Error>, mark: GapMark) {
        frameWriteInFlight = false
        switch result {
        case .success(let write):
            manifest?.stats.frames += 1
            if write.hadDepth { manifest?.stats.depthFrames += 1 }
            manifest?.stats.frameBytes += write.bytes
            if pollTask == nil || (manifest?.stats.frames ?? 0) % 25 == 0 { persistManifest() }
            frameSaved(mark)
        case .failure(let error):
            guard !captureFolderGone() else { return }
            manifest?.stats.writeFailures += 1
            gaps.skipped(.writeFailed)
            DiagnosticsLog.shared.record("LiDAR keyframe write failed: \(error.localizedDescription)", category: .error)
        }
    }

    private func snapshotMesh(_ anchors: [ARMeshAnchor], at timestamp: TimeInterval) {
        guard let directory, !meshWriteInFlight else { return }
        let workStarted = LidarWorkMeter.threadSeconds()
        defer { LidarWorkMeter.shared.add(.meshCopy, since: workStarted) }
        let current = anchors.compactMap(Self.copyMesh)
        guard !current.isEmpty else { return }
        let faces = meshKeep.update(current)
        if !meshShrinkLogged, LidarMeshKeep.shrank(kept: faces.kept, current: faces.current) {
            meshShrinkLogged = true
            DiagnosticsLog.shared.record("LiDAR mesh: RoomPlan now holds \(faces.current) of the \(faces.kept) triangles seen in this capture, the earlier pieces stay in the capture", category: .state)
        }
        let copies = meshKeep.all
        meshWriteInFlight = true
        let writer = self.writer
        Task { [weak self] in
            let result = await writer.writeMesh(copies, to: directory, folder: Self.meshFolder)
            self?.meshWriteFinished(result, copies: copies)
        }
    }

    private func meshWriteFinished(_ result: Result<Int64, Error>, copies: [LidarMeshAnchorCopy]) {
        meshWriteInFlight = false
        defer {
            if let pending = finalMeshPending {
                finalMeshPending = nil
                snapshotMesh(pending, at: Date().timeIntervalSince1970)
            }
        }
        switch result {
        case .success(let bytes):
            manifest?.stats.meshBytes = bytes
            manifest?.stats.meshAnchors = copies.count
            manifest?.stats.meshVertices = copies.reduce(0) { $0 + $1.vertexCount }
            manifest?.stats.meshFaces = copies.reduce(0) { $0 + $1.faceCount }
            persistManifest()
        case .failure(let error):
            guard !captureFolderGone() else { return }
            manifest?.stats.writeFailures += 1
            DiagnosticsLog.shared.record("LiDAR mesh write failed: \(error.localizedDescription)", category: .error)
        }
    }

    private func sampleHealth() {
        let now = Date()
        guard now.timeIntervalSince(lastHealthAt) >= Self.healthSampleIntervalS else { return }
        let step = lastHealthAt == .distantPast ? 0 : min(now.timeIntervalSince(lastHealthAt), 5)
        lastHealthAt = now
        let thermalState = ProcessInfo.processInfo.thermalState
        let thermal = thermalState.rawValue
        sampleHeat(thermalState, step: step, now: now)
        if thermal > (manifest?.stats.worstThermalState ?? 0) { manifest?.stats.worstThermalState = thermal }
        let heat = LidarRecordingStatus.heatNote(thermalState)
        if heat != nil, status.heatNote == nil {
            recordAppEvent("phone hot, thermal state \(thermal)")
        }
        status.setHeatNote(heat)
        let freeMB = Int(os_proc_available_memory() / 1_048_576)
        if let lowest = manifest?.stats.lowestFreeMemoryMB, freeMB > 0, freeMB < lowest || lowest == 0 {
            manifest?.stats.lowestFreeMemoryMB = freeMB
        }
        sampleStorage(now)
    }

    private func setSmoothedDepthForHeat(dropped: Bool) {
        let uptime = ProcessInfo.processInfo.systemUptime
        guard dropped != smoothedDepthDropped, roomConfigPrepared, augmentDueAt == nil,
              dropped || uptime - smoothedSwitchedAt >= LidarHeatPlan.smoothedBackAfterS,
              ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth),
              manifest?.roomPlanConfig?.smoothedSceneDepth != true,
              let session, let current = session.configuration as? ARWorldTrackingConfiguration,
              let updated = current.copy() as? ARWorldTrackingConfiguration else { return }
        smoothedDepthDropped = dropped
        smoothedSwitchedAt = uptime
        if dropped {
            updated.frameSemantics.remove(.smoothedSceneDepth)
        } else {
            updated.frameSemantics.insert(.smoothedSceneDepth)
        }
        guard updated.frameSemantics != current.frameSemantics else { return }
        session.run(updated)
        recordAppEvent(dropped ? "smoothed depth turned off for heat, depth frames use the raw depth" : "smoothed depth turned back on, the phone is cooler")
    }

    private func sampleHeat(_ state: ProcessInfo.ThermalState, step: TimeInterval, now: Date) {
        let thermal = state.rawValue
        roomWorstThermal = max(roomWorstThermal, thermal)
        if LidarHeatPlan.isWarm(state) { roomSecondsWarm += step }
        if LidarHeatPlan.isHot(state) { roomSecondsHot += step }
        if heatEased { roomSecondsEased += step }
        if smoothedDepthDropped { roomSecondsSmoothedDropped += step }
        let clockNow = clock()
        var cpu: Double?
        if let lastCpuClock, let lastCpuAt, clockNow >= lastCpuClock {
            let cpuSeconds = Double(clockNow - lastCpuClock) / Double(CLOCKS_PER_SEC)
            cpu = LidarHeatPlan.cpuPercent(cpuSeconds: cpuSeconds, wallSeconds: now.timeIntervalSince(lastCpuAt))
            if cpu != nil { roomCpuSeconds += cpuSeconds }
        }
        lastCpuClock = clockNow
        lastCpuAt = now
        if let cpu {
            roomCpuSum += cpu
            roomCpuSamples += 1
            roomCpuPeak = max(roomCpuPeak, cpu)
        }
        let eased = LidarHeatPlan.isHot(state)
        let easedChanged = eased != heatEased
        heatEased = eased
        heatWarm = LidarHeatPlan.isWarm(state)
        if eased != smoothedDepthDropped { setSmoothedDepthForHeat(dropped: eased) }
        status.setTooHot(LidarHeatPlan.endsRoom(state))
        guard thermal != lastThermalState || easedChanged else { return }
        let first = lastThermalState == nil
        lastThermalState = thermal
        if first && !LidarHeatPlan.isWarm(state) { return }
        let device = UIDevice.current
        let battery = device.batteryLevel >= 0 ? Int((device.batteryLevel * 100).rounded()) : nil
        let charging: Bool? = device.batteryState == .unknown ? nil : (device.batteryState == .charging || device.batteryState == .full)
        let event = LidarThermalEvent(
            atS: (startedAt.map { now.timeIntervalSince($0) } ?? 0).rounded(),
            state: thermal,
            cpuPercent: cpu.map { $0.rounded() },
            batteryPercent: battery,
            charging: charging,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            keyframes: frameIndex,
            depthOnlyFrames: depthIndex,
            highResFrames: manifest?.stats.highResFrames ?? 0,
            eased: eased
        )
        var events = manifest?.stats.thermalEvents ?? []
        events.append(event)
        manifest?.stats.thermalEvents = events
        DiagnosticsLog.shared.record("LiDAR heat \(LidarHeatPlan.name(thermal)) at \(Int(event.atS)) s: CPU \(cpu.map { "\(Int($0))%" } ?? "not known"), battery \(battery.map { "\($0)%" } ?? "not known"), charging \(charging.map { $0 ? "yes" : "no" } ?? "not known"), Low Power Mode \(event.lowPowerMode ? "on" : "off"), \(frameIndex) photos, \(depthIndex) depth frames, \(event.highResFrames) high resolution\(heatWarm ? ", photos every \(LidarHeatPlan.warmKeyframeIntervalS) s, coverage map every \(LidarHeatPlan.warmCoverageIntervalS) s" : "")\(easedChanged ? (eased ? ", less work for heat on: depth every \(LidarHeatPlan.hotDepthOnlyIntervalS) s, mesh every \(Int(LidarHeatPlan.hotMeshIntervalS)) s, coverage map every \(Int(LidarHeatPlan.hotCoverageIntervalS)) s, live mesh \(LidarHeatPlan.hotLiveMeshFps) fps\(smoothedDepthDropped ? ", no smoothed depth" : ""), no high resolution photos" : ", less work for heat off") : "")\(LidarHeatPlan.endsRoom(state) ? ", the room is finished for heat" : "")", category: .state)
    }

    private func sampleStorage(_ now: Date) {
        guard let directory, now.timeIntervalSince(lastStorageAt) >= LidarStorageBudget.checkIntervalS else { return }
        lastStorageAt = now
        switch LidarStorageBudget.freeMB(at: directory) {
        case .success(let freeMB):
            storageReadFailed = false
            if (manifest?.stats.lowestFreeDiskMB).map({ freeMB < $0 }) ?? true {
                manifest?.stats.lowestFreeDiskMB = freeMB
            }
            let level = LidarStorageBudget.level(freeMB: freeMB)
            if level != storageLevel {
                DiagnosticsLog.shared.record("LiDAR storage: \(freeMB) MB free, level \(level)", category: level == .ok ? .state : .error)
            }
            storageLevel = level
            switch level {
            case .ok: status.setStorageNote(nil)
            case .low: status.setStorageNote(LidarStorageBudget.lowNote(freeMB: freeMB, mbPerMinute: currentMBPerMinute(now)))
            case .full: status.setStorageNote(LidarRecordingStatus.message(.lowStorage))
            }
        case .failure(let error):
            if !storageReadFailed {
                storageReadFailed = true
                DiagnosticsLog.shared.record("LiDAR storage check failed: \(error.localizedDescription)", category: .error)
            }
        }
    }

    private func currentMBPerMinute(_ now: Date) -> Double? {
        guard let bytes = manifest?.stats.totalBytes, let startedAt else { return nil }
        return LidarStorageBudget.measuredRate(bytes: bytes, durationS: now.timeIntervalSince(startedAt))
    }

    func link(sessionId: String) {
        guard manifest != nil, manifest?.sessionId != sessionId else { return }
        manifest?.sessionId = sessionId
        persistManifest(touch: false)
        DiagnosticsLog.shared.record("LiDAR capture linked to scan \(sessionId)", category: .state)
    }

    @discardableResult
    private func captureFolderGone() -> Bool {
        guard let directory, LidarCaptureWriter.folderGone(directory) else { return false }
        if !folderGoneLogged {
            folderGoneLogged = true
            DiagnosticsLog.shared.record("LiDAR capture folder was removed while the recorder was open (the scan was discarded or deleted), nothing more is written to it", category: .state)
        }
        return true
    }

    private func persistManifest(touch: Bool = true) -> Bool {
        guard let directory, var manifest else { return false }
        if touch {
            manifest.updatedAt = ISO8601DateFormatter().string(from: Date())
            if let startedAt { manifest.durationS = Date().timeIntervalSince(startedAt) }
        }
        self.manifest = manifest
        guard !captureFolderGone() else { return false }
        let url = directory.appendingPathComponent(LidarCaptureLibrary.manifestName)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: url, options: .atomic)
            return true
        } catch {
            DiagnosticsLog.shared.record("LiDAR manifest write failed: \(error.localizedDescription)", category: .error)
            return false
        }
    }

    static func report(_ configuration: ARWorldTrackingConfiguration) -> LidarSessionConfigReport {
        let reconstruction: String
        let options = configuration.sceneReconstruction
        if options.contains(.meshWithClassification) {
            reconstruction = "mesh_with_classification"
        } else if options.contains(.mesh) {
            reconstruction = "mesh"
        } else {
            reconstruction = options.isEmpty ? "none" : "other"
        }
        let format = configuration.videoFormat
        return LidarSessionConfigReport(
            sceneDepth: configuration.frameSemantics.contains(.sceneDepth),
            smoothedSceneDepth: configuration.frameSemantics.contains(.smoothedSceneDepth),
            sceneReconstruction: reconstruction,
            videoWidth: Int(format.imageResolution.width),
            videoHeight: Int(format.imageResolution.height),
            videoFps: format.framesPerSecond,
            fourKAvailable: ARWorldTrackingConfiguration.recommendedVideoFormatFor4KResolution != nil,
            highResRecommended: format.isRecommendedForHighResolutionFrameCapturing
        )
    }

    static func movedEnough(from last: simd_float4x4, to current: simd_float4x4, distance: Float, turnDeg: Float) -> Bool {
        let a = SIMD3<Float>(last.columns.3.x, last.columns.3.y, last.columns.3.z)
        let b = SIMD3<Float>(current.columns.3.x, current.columns.3.y, current.columns.3.z)
        if simd_distance(a, b) >= distance { return true }
        let fa = simd_normalize(-SIMD3<Float>(last.columns.2.x, last.columns.2.y, last.columns.2.z))
        let fb = simd_normalize(-SIMD3<Float>(current.columns.2.x, current.columns.2.y, current.columns.2.z))
        let cosine = max(-1, min(1, simd_dot(fa, fb)))
        return acos(cosine) * 180 / .pi >= turnDeg
    }

    static func flatten(_ m: simd_float4x4) -> [Float] {
        [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }

    static func usableDepth(_ frame: ARFrame) -> ARDepthData? {
        guard let depthData = frame.sceneDepth ?? frame.smoothedSceneDepth, readable(depthData) else { return nil }
        return depthData
    }

    static func meshDepth(_ frame: ARFrame) -> (data: ARDepthData, smoothed: Bool)? {
        if let smoothed = frame.smoothedSceneDepth, readable(smoothed) { return (smoothed, true) }
        guard let raw = usableDepth(frame) else { return nil }
        return (raw, false)
    }

    private static func readable(_ depthData: ARDepthData) -> Bool {
        let depthMap = depthData.depthMap
        return CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32
            && CVPixelBufferGetWidth(depthMap) > 0
            && CVPixelBufferGetHeight(depthMap) > 0
    }

    nonisolated static func centerDepthM(_ depthMap: CVPixelBuffer) -> Float? {
        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0 else { return nil }
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let row = base.advanced(by: (height / 2) * CVPixelBufferGetBytesPerRow(depthMap)).assumingMemoryBound(to: Float32.self)
        let meters = row[width / 2]
        return meters.isFinite && meters > 0 ? meters : nil
    }

    nonisolated static func copyDepth(_ depthData: ARDepthData) -> LidarDepthCopy? {
        let depthMap = depthData.depthMap
        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0 else { return nil }
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(depthMap)
        var millimeters = Data(count: width * height * MemoryLayout<UInt16>.size)
        millimeters.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let output = raw.bindMemory(to: UInt16.self).baseAddress else { return }
            for y in 0..<height {
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float32.self)
                for x in 0..<width {
                    let meters = row[x]
                    let value: UInt16 = meters.isFinite && meters > 0 && meters < 65.5 ? UInt16(meters * 1000) : 0
                    output[y * width + x] = value.littleEndian
                }
            }
        }
        var confidence: Data?
        if let confidenceMap = depthData.confidenceMap,
           CVPixelBufferGetPixelFormatType(confidenceMap) == kCVPixelFormatType_OneComponent8,
           CVPixelBufferGetWidth(confidenceMap) == width,
           CVPixelBufferGetHeight(confidenceMap) == height {
            CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly) }
            if let confBase = CVPixelBufferGetBaseAddress(confidenceMap) {
                let confStride = CVPixelBufferGetBytesPerRow(confidenceMap)
                var bytes = Data(count: width * height)
                bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                    guard let output = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                    for y in 0..<height {
                        let row = confBase.advanced(by: y * confStride).assumingMemoryBound(to: UInt8.self)
                        for x in 0..<width {
                            output[y * width + x] = row[x]
                        }
                    }
                }
                confidence = bytes
            }
        }
        return LidarDepthCopy(width: width, height: height, millimeters: millimeters, confidence: confidence)
    }

    static func copyMesh(_ anchor: ARMeshAnchor) -> LidarMeshAnchorCopy? {
        let geometry = anchor.geometry
        let vertexSource = geometry.vertices
        let faceElement = geometry.faces
        guard vertexSource.count > 0, faceElement.count > 0, faceElement.indexCountPerPrimitive == 3 else { return nil }
        guard let vertices = copyVectors(vertexSource, components: 3) else { return nil }
        let normals = copyVectors(geometry.normals, components: 3)
        guard let faces = copyFaces(faceElement) else { return nil }
        var classification: Data?
        if let source = geometry.classification, source.count == faceElement.count {
            classification = copyBytes(source)
        }
        return LidarMeshAnchorCopy(
            identifier: anchor.identifier.uuidString,
            transform: flatten(anchor.transform),
            vertexCount: vertexSource.count,
            faceCount: faceElement.count,
            vertices: vertices,
            normals: normals,
            faces: faces,
            classification: classification
        )
    }

    private static func copyVectors(_ source: ARGeometrySource, components: Int) -> Data? {
        guard source.componentsPerVector == components, source.format == .float3 else { return nil }
        let rowBytes = components * MemoryLayout<Float>.size
        let base = source.buffer.contents().advanced(by: source.offset)
        guard source.offset + (source.count - 1) * source.stride + rowBytes <= source.buffer.length else { return nil }
        var data = Data(count: source.count * rowBytes)
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let output = raw.baseAddress else { return }
            for i in 0..<source.count {
                output.advanced(by: i * rowBytes).copyMemory(from: base.advanced(by: i * source.stride), byteCount: rowBytes)
            }
        }
        return data
    }

    private static func copyFaces(_ element: ARGeometryElement) -> Data? {
        let indexCount = element.count * element.indexCountPerPrimitive
        guard indexCount * element.bytesPerIndex <= element.buffer.length else { return nil }
        let base = element.buffer.contents()
        var data = Data(count: indexCount * MemoryLayout<UInt32>.size)
        var valid = true
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let output = raw.bindMemory(to: UInt32.self).baseAddress else {
                valid = false
                return
            }
            switch element.bytesPerIndex {
            case 4:
                let input = base.assumingMemoryBound(to: UInt32.self)
                for i in 0..<indexCount { output[i] = input[i].littleEndian }
            case 2:
                let input = base.assumingMemoryBound(to: UInt16.self)
                for i in 0..<indexCount { output[i] = UInt32(input[i]).littleEndian }
            default:
                valid = false
            }
        }
        return valid ? data : nil
    }

    private static func copyBytes(_ source: ARGeometrySource) -> Data? {
        guard source.format == .uchar, source.componentsPerVector == 1 else { return nil }
        guard source.offset + (source.count - 1) * source.stride + 1 <= source.buffer.length else { return nil }
        let base = source.buffer.contents().advanced(by: source.offset).assumingMemoryBound(to: UInt8.self)
        var data = Data(count: source.count)
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let output = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0..<source.count { output[i] = base[i * source.stride] }
        }
        return data
    }

    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        let mirror = Mirror(reflecting: info.machine)
        let model = mirror.children.compactMap { $0.value as? Int8 }.prefix { $0 != 0 }.map { Character(UnicodeScalar(UInt8(bitPattern: $0))) }
        return String(model)
    }
}

actor LidarCaptureWriter {
    private let ciContext = CIContext()

    static func folderGone(_ url: URL) -> Bool {
        !FileManager.default.fileExists(atPath: url.path)
    }
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    func writeDepthFrame(_ record: LidarDepthFrame, to folder: URL) -> Result<Int64, Error> {
        let workStarted = LidarWorkMeter.threadSeconds()
        defer { LidarWorkMeter.shared.add(.depth, since: workStarted) }
        let stem = String(format: "%06d", record.index)
        guard !Self.folderGone(folder.deletingLastPathComponent()) else {
            return .failure(PlainError(message: "The capture folder was removed, depth frame \(stem) was not written"))
        }
        guard let depth = LidarCaptureRecorder.copyDepth(record.depthData) else {
            return .failure(PlainError(message: "Could not read depth frame \(stem)"))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var bytes = Int64(depth.millimeters.count)
            try depth.millimeters.write(to: folder.appendingPathComponent("\(stem).depth"), options: .atomic)
            var meta: [String: Any] = [
                "index": record.index,
                "timestamp": record.timestamp,
                "image_width": record.imageWidth,
                "image_height": record.imageHeight,
                "image_orientation": "sensor_landscape",
                "camera_transform": record.transform.map(Double.init),
                "intrinsics_fx_fy_cx_cy": record.intrinsics.map(Double.init),
                "tracking": "normal",
                "depth": "\(stem).depth",
                "depth_format": "uint16_le_millimeters",
                "depth_kind": record.smoothed ? "smoothed" : "raw",
                "depth_width": depth.width,
                "depth_height": depth.height
            ]
            if let confidence = depth.confidence {
                try confidence.write(to: folder.appendingPathComponent("\(stem).conf"), options: .atomic)
                bytes += Int64(confidence.count)
                meta["confidence"] = "\(stem).conf"
                meta["confidence_format"] = "uint8_arconfidence_0_low_1_medium_2_high"
            }
            let json = try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])
            try json.write(to: folder.appendingPathComponent("\(stem).json"), options: .atomic)
            return .success(bytes + Int64(json.count))
        } catch {
            return .failure(error)
        }
    }

    func writeKeyframe(_ keyframe: LidarKeyframe, to framesDirectory: URL) -> Result<LidarKeyframeWrite, Error> {
        let workStarted = LidarWorkMeter.threadSeconds()
        defer { LidarWorkMeter.shared.add(.photos, since: workStarted) }
        let stem = String(format: "%06d", keyframe.index)
        let options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.8
        ]
        guard let jpeg = ciContext.jpegRepresentation(of: keyframe.image, colorSpace: colorSpace, options: options) else {
            return .failure(PlainError(message: "Could not encode keyframe \(stem) as JPEG"))
        }
        do {
            var bytes = Int64(jpeg.count)
            try jpeg.write(to: framesDirectory.appendingPathComponent("\(stem).jpg"), options: .atomic)
            var meta: [String: Any] = [
                "index": keyframe.index,
                "timestamp": keyframe.timestamp,
                "image": "\(stem).jpg",
                "image_width": keyframe.imageWidth,
                "image_height": keyframe.imageHeight,
                "image_orientation": "sensor_landscape",
                "camera_transform": keyframe.transform.map(Double.init),
                "intrinsics_fx_fy_cx_cy": keyframe.intrinsics.map(Double.init),
                "tracking": keyframe.tracking,
                "motion_deg_per_s": Double(keyframe.motionDegPerS),
                "motion_m_per_s": Double(keyframe.linearMPerS),
                "exposure_s": keyframe.exposureS,
                "blur_px_estimate": Double(keyframe.blurPx),
                "from_held": keyframe.fromHeld
            ]
            if keyframe.highRes { meta["high_res"] = true }
            if let lightLumens = keyframe.lightLumens { meta["light_lumens"] = Double(lightLumens) }
            if let subjectDistanceM = keyframe.subjectDistanceM { meta["subject_distance_m"] = Double(subjectDistanceM) }
            if let holdEnd = keyframe.holdEnd { meta["hold_end"] = holdEnd }
            if let heldS = keyframe.heldS { meta["held_s"] = heldS }
            let depth = keyframe.depthData.flatMap(LidarCaptureRecorder.copyDepth)
            if let depth {
                try depth.millimeters.write(to: framesDirectory.appendingPathComponent("\(stem).depth"), options: .atomic)
                bytes += Int64(depth.millimeters.count)
                meta["depth"] = "\(stem).depth"
                meta["depth_format"] = "uint16_le_millimeters"
                meta["depth_width"] = depth.width
                meta["depth_height"] = depth.height
                if let confidence = depth.confidence {
                    try confidence.write(to: framesDirectory.appendingPathComponent("\(stem).conf"), options: .atomic)
                    bytes += Int64(confidence.count)
                    meta["confidence"] = "\(stem).conf"
                    meta["confidence_format"] = "uint8_arconfidence_0_low_1_medium_2_high"
                }
            }
            let json = try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])
            try json.write(to: framesDirectory.appendingPathComponent("\(stem).json"), options: .atomic)
            bytes += Int64(json.count)
            return .success(LidarKeyframeWrite(bytes: bytes, hadDepth: depth != nil))
        } catch {
            return .failure(error)
        }
    }

    func writeMesh(_ anchors: [LidarMeshAnchorCopy], to captureDirectory: URL, folder: String) -> Result<Int64, Error> {
        let workStarted = LidarWorkMeter.threadSeconds()
        defer { LidarWorkMeter.shared.add(.meshSave, since: workStarted) }
        guard !Self.folderGone(captureDirectory) else {
            return .failure(PlainError(message: "The capture folder was removed, the mesh was not written"))
        }
        let fileManager = FileManager.default
        let target = captureDirectory.appendingPathComponent(folder, isDirectory: true)
        let staging = captureDirectory.appendingPathComponent(folder + ".tmp", isDirectory: true)
        do {
            if fileManager.fileExists(atPath: staging.path) {
                try fileManager.removeItem(at: staging)
            }
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            var bytes: Int64 = 0
            var index: [[String: Any]] = []
            for (i, anchor) in anchors.enumerated() {
                let stem = String(format: "anchor_%04d", i)
                try anchor.vertices.write(to: staging.appendingPathComponent("\(stem).vertices"))
                try anchor.faces.write(to: staging.appendingPathComponent("\(stem).faces"))
                bytes += Int64(anchor.vertices.count + anchor.faces.count)
                var entry: [String: Any] = [
                    "identifier": anchor.identifier,
                    "file_stem": stem,
                    "transform": anchor.transform.map(Double.init),
                    "vertex_count": anchor.vertexCount,
                    "face_count": anchor.faceCount,
                    "vertices_format": "float32_le_xyz",
                    "faces_format": "uint32_le_triangles"
                ]
                if let normals = anchor.normals {
                    try normals.write(to: staging.appendingPathComponent("\(stem).normals"))
                    bytes += Int64(normals.count)
                    entry["normals_format"] = "float32_le_xyz"
                }
                if let classification = anchor.classification {
                    try classification.write(to: staging.appendingPathComponent("\(stem).classes"))
                    bytes += Int64(classification.count)
                    entry["classes_format"] = "uint8_per_face_armeshclassification"
                }
                index.append(entry)
            }
            let json = try JSONSerialization.data(withJSONObject: ["anchors": index], options: [.prettyPrinted, .sortedKeys])
            try json.write(to: staging.appendingPathComponent("anchors.json"))
            bytes += Int64(json.count)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
            try fileManager.moveItem(at: staging, to: target)
            return .success(bytes)
        } catch {
            return .failure(error)
        }
    }
}

final class LidarAppObservers {
    var tokens: [NSObjectProtocol] = []

    func removeAll() {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
        tokens = []
    }

    deinit {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }
}
