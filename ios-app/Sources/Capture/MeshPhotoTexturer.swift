import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import os
import simd

enum MeshPhotoTexturer {
    struct PartInput {
        let vertices: Data
        let vertexCount: Int
        let faces: Data
        let faceCount: Int
        let classes: Data?
        let transform: simd_float4x4
    }

    struct Group: Equatable {
        let slot: Int
        let classId: UInt8
        let start: Int
        let count: Int
        var colourFill = false
    }

    struct PartOutput {
        let positions: Data
        let uvs: Data
        let colors: Data
        let vertexCount: Int
        let groups: [Group]
    }

    struct PhotoSource {
        let url: URL
        let gain: Float
    }

    struct Output {
        let parts: [PartOutput]
        let images: [CGImage?]
        var photoSources: [PhotoSource?] = []
        let photosUnreadable: Int
        let facesInPhoto: Int
        let facesFilled: Int
        let totalFaces: Int
        let photosUsed: Int
        let gains: [Float]
        var photosLinedUp = 0
        var photosChecked = 0
        var photoLimit = 0
        var photosInTexture = 0
        var photoLongSide = 0
        var photosNudged = 0
        var holeFix = PhotoHoleFix.neighbourThin
        var facesLoose = 0
        var facesColoured = 0
        var facesThin = 0
        var ceilingColour: SIMD3<Float>? = nil
        var atlasPages = 0
        var atlasScale: Float = 0
        var outlierFaces = 0
        var brightenedFaces = 0
        var brightenedPages = 0
        var brightenedMost: Float = 1
        var brightenSeconds: Double = 0
        var restSeconds: Double = 0
        var mainPhotos = 0
        var mainFaces = 0
        var bigRender = false
        var coolWaits = 0
        var coolSeconds: Double = 0
        var heatAtStart = ProcessInfo.ThermalState.nominal
        var heatAtEnd = ProcessInfo.ThermalState.nominal
    }

    struct PartState {
        let valid: [Bool]
        let slots: [Int]
        let uvs: [Float]
        var nearby: [Int32] = []
    }

    struct PartPick {
        var valid: [Bool] = []
        var slots: [Int] = []
        var uvs: [Float] = []
        var best: [Float] = []
        var outliers: [[Int32]] = []
        var nearby: [Int32] = []
    }

    struct Camera {
        let view: simd_float4x4
        let position: SIMD3<Float>
        let width: Float
        let height: Float
        let fx: Float
        let fy: Float
        let cx: Float
        let cy: Float
        let depth: [UInt16]?
        let depthWidth: Int
        let depthHeight: Int
        var blurPenalty: Float = 1
        var confidence: [UInt8]? = nil
        var brightness: Luminance? = nil
    }

    final class Monitor: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double = 0
        private var stopped = false
        private var done = 0
        private var stageStartedAt = ProcessInfo.processInfo.systemUptime
        private var finished: [MeshPhotoBuildLog.Stage] = []
        private var coolers = 0
        private var coolStartedAt: TimeInterval = 0
        private var coolTotal: TimeInterval = 0
        private var coolCount = 0

        var coolingFor: TimeInterval? {
            lock.lock()
            defer { lock.unlock() }
            return coolers > 0 ? ProcessInfo.processInfo.systemUptime - coolStartedAt : nil
        }

        var coolWaits: Int {
            lock.lock()
            defer { lock.unlock() }
            return coolCount
        }

        var coolSeconds: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return coolTotal + (coolers > 0 ? ProcessInfo.processInfo.systemUptime - coolStartedAt : 0)
        }

        func startCooling() {
            lock.lock()
            if coolers == 0 {
                coolStartedAt = ProcessInfo.processInfo.systemUptime
                coolCount += 1
            }
            coolers += 1
            lock.unlock()
        }

        func stopCooling() {
            lock.lock()
            if coolers > 0 {
                coolers -= 1
                if coolers == 0 {
                    coolTotal += ProcessInfo.processInfo.systemUptime - coolStartedAt
                }
            }
            lock.unlock()
        }

        var stages: [MeshPhotoBuildLog.Stage] {
            lock.lock()
            defer { lock.unlock() }
            return finished
        }

        func endStage(_ name: String) {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            let seconds = now - stageStartedAt
            finished.append(MeshPhotoBuildLog.Stage(name: name, seconds: seconds))
            stageStartedAt = now
            lock.unlock()
            DiagnosticsLog.shared.record(String(format: "Photo model step %@ done in %.1f s, %@", name, seconds, MemoryProbe.read().text), category: .state, flush: true)
        }

        var fraction: Double {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        func cancel() {
            lock.lock()
            stopped = true
            lock.unlock()
        }

        func report(_ fraction: Double) {
            lock.lock()
            value = max(value, min(max(fraction, 0), 1))
            lock.unlock()
        }

        func beginStage() {
            lock.lock()
            done = 0
            lock.unlock()
        }

        func tick(of total: Int, from start: Double, to end: Double) {
            lock.lock()
            done += 1
            let next = start + (end - start) * Double(done) / Double(max(total, 1))
            value = max(value, min(next, 1))
            lock.unlock()
        }
    }

    static let maxCandidates = 240
    static let minAvailableMemoryBytes = 200 * 1_048_576
    static let maxTextures = 160
    static let cornerInset: Float = 0.25
    static let minBestFaces = 150
    static let textureSize = 2048
    static let gainSampleSize = 160
    static let maxGain: Float = 1.6
    static let chunkFaces = 4096
    static let minDistance: Float = 0.1
    static let maxDistance: Float = 6
    static let minFacing: Float = 0.2
    static let relaxedMinFacing: Float = 0.05
    static let fillRings = 12
    static let looseFillRings = 24
    static let unfilledGrey: Float = 0.6
    static let sliverMinLongEdge: Float = 0.35
    static let sliverMaxThinness: Float = 0.05
    static let smoothRounds = 16
    static let hintCellM: Float = 0.1
    static let hintWeight = 3
    static let hintCellLimit: Float = 1e8
    static let photoSwitchCost: Float = 0.6
    static let mainPhotoLimit = 50
    static let mainCoverShare: Float = 0.97
    static let holePhotoPenalty: Float = 4
    static let seamRounds = 200
    static let seamSolveTolerance: Float = 1e-4
    static let seamBlendLimit: Float = 0.6
    static let outlierCandidates = 5
    static let outlierDistance: Float = 0.15
    static let outlierPenalty: Float = 6
    static let seamBlendScreen: Float = 0.002
    static let seamDarkLevel: Float = 0.03
    static let seamSoftRadius = 0
    static let liftPercentile: Float = 0.995
    static let liftCeiling: Float = 0.98
    static let minFloorFacesForMedian = 20
    static let floorClass: UInt8 = 2
    static let ceilingClass: UInt8 = 3
    static let ceilingColourSamples = 2000
    static let hiddenClasses: Set<UInt8> = [3, 9]
    static let blownOutLevel: UInt8 = 250
    static let tooDarkLevel: UInt8 = 6
    static let badExposurePenalty: Float = 4
    static let edgePenalty: Float = 8
    static let edgeReachPx: Float = 2
    static let edgeJumpM: Float = 0.1
    static let edgeJumpShare: Float = 0.03
    static let depthFitM: Float = 0.02
    static let depthFitShare: Float = 0.01
    static let depthFitMax: Float = 64
    static let gainSampleCeiling: Float = 0.96
    static let invalidPoint = SIMD3<Float>(repeating: 1e9)

    static func texture(parts: [PartInput], frames: [MeshFrame], monitor: Monitor = Monitor(), streaming: Bool = false, holeFix: PhotoHoleFix = PhotoHoleFixSettings.current, load: MeshPhotoLoad = .full) -> Result<Output, Error> {
        func stopped() -> Bool { monitor.isCancelled || Task.isCancelled }
        var restSeconds: TimeInterval = 0
        let heatAtStart = ProcessInfo.processInfo.thermalState
        let usable = frames.filter { $0.imageURL != nil }
        let big = MeshPhotoPacing.isBig(faces: parts.reduce(0) { $0 + $1.faceCount }, photos: usable.count)
        func pace() -> TimeInterval {
            MeshPhotoPacing.rest(isCancelled: stopped, big: big, monitor: monitor)
        }
        guard !usable.isEmpty else {
            return .failure(PlainError(message: "This capture has no frame photos."))
        }
        let step = max(1, (usable.count + load.candidates - 1) / load.candidates)
        let candidates = stride(from: 0, to: usable.count, by: step).map { usable[$0] }
        var cameras: [Camera] = []
        cameras.reserveCapacity(candidates.count)
        let meshGrid = PoseResetRealigner.Grid(points: PoseResetRealigner.meshPoints(parts), cell: PoseResetRealigner.cellM)
        var nudged = 0
        monitor.beginStage()
        for frame in candidates {
            if stopped() { return .failure(CancellationError()) }
            restSeconds += pace()
            var built: Camera
            if let corrected = PoseResetRealigner.correctDrift(frame, grid: meshGrid) {
                built = camera(corrected)
                nudged += 1
            } else {
                built = camera(frame)
            }
            if let url = frame.imageURL, let sample = loadLuminance(url) {
                built.brightness = sample
            }
            cameras.append(built)
            monitor.tick(of: candidates.count, from: 0, to: 0.15)
        }
        monitor.endStage("photo depth")
        let world = parts.map(worldVertices)
        let totalFaces = parts.reduce(0) { $0 + $1.faceCount }
        guard totalFaces > 0 else {
            return .failure(PlainError(message: "The mesh has no triangles to texture."))
        }

        var corners: [SIMD3<Float>] = []
        corners.reserveCapacity(totalFaces * 3)
        var partStart: [Int] = []
        for (part, input) in parts.enumerated() {
            partStart.append(corners.count / 3)
            forEachFace(input, world: world[part]) { _, a, b, c in
                corners.append(a)
                corners.append(b)
                corners.append(c)
            }
        }
        let faceTotal = corners.count / 3
        let words = (faceTotal + 63) / 64
        var (visible, bestCamera) = visibility(corners: corners, faceTotal: faceTotal, words: words, cameras: cameras, monitor: monitor, big: big)
        monitor.endStage("visibility")
        if stopped() { return .failure(CancellationError()) }
        let limit = load.photos
        let kept = choosePhotos(visible: visible, cameras: cameras.count, words: words, limit: limit, steadiness: candidates.map { steadiness(motionDegPerS: $0.motionDegPerS, blurPx: $0.blurPx) }, bestCamera: bestCamera, minBest: max(minBestFaces, faceTotal / 2000))
        bestCamera = []
        guard !kept.isEmpty else {
            return .failure(PlainError(message: "No triangle of the mesh is seen clearly in a photo."))
        }
        let mainSet = Set(mainPhotos(visible: visible, cameras: cameras.count, words: words, steadiness: candidates.map { steadiness(motionDegPerS: $0.motionDegPerS, blurPx: $0.blurPx) }))
        let mainSlots = kept.map { mainSet.contains($0) }
        let tier: (Int) -> Float = { slot in slot >= 0 && slot < mainSlots.count && mainSlots[slot] ? 1 : holePhotoPenalty }
        var mainFaces = 0

        var states: [PartState] = []
        var inPhoto = 0
        var filled = 0
        var looseTotal = 0
        var slivers = 0
        var colouredTotal = 0
        var outlierFaces = 0
        let keptCameras = kept.map { cameras[$0] }
        monitor.beginStage()
        var picks: [PartPick] = []
        picks.reserveCapacity(parts.count)
        for (part, input) in parts.enumerated() {
            restSeconds += pace()
            if stopped() { return .failure(CancellationError()) }
            let base = partStart[part]
            let points = world[part]
            var slots = [Int](repeating: -1, count: input.faceCount)
            var faceUVs = [Float](repeating: 0, count: input.faceCount * 6)
            var valid = [Bool](repeating: false, count: input.faceCount)
            var best = [Float](repeating: .greatestFiniteMagnitude, count: input.faceCount)
            var outliers = [[Int32]](repeating: [], count: input.faceCount)
            var nearby = [Int32](repeating: -1, count: load.levelsByViews ? input.faceCount * outlierCandidates : 0)
            var cancelledHere = false
            forEachFace(input, world: points) { face, a, b, c in
                guard a != invalidPoint else { return }
                if holeFix.removesSlivers, isSliver(a, b, c) {
                    slivers += 1
                    return
                }
                valid[face] = true
                if face % 256 == 0, monitor.isCancelled { cancelledHere = true }
                if cancelledHere { return }
                let global = base + face
                var top: [(slot: Int, value: Float)] = []
                for (mapped, index) in kept.enumerated() where isVisible(visible, camera: index, face: global, words: words) {
                    guard let raw = score(a, b, c, cameras[index]) else { continue }
                    let value = raw * tier(mapped)
                    if top.count < outlierCandidates {
                        top.append((mapped, value))
                    } else if let worst = top.indices.max(by: { top[$0].value < top[$1].value }), value < top[worst].value {
                        top[worst] = (mapped, value)
                    }
                }
                guard !top.isEmpty else { return }
                if load.levelsByViews {
                    for (rank, candidate) in top.enumerated() {
                        nearby[face * outlierCandidates + rank] = Int32(candidate.slot)
                    }
                }
                let centre = (a + b + c) / 3
                let flags = outlierFlags(top.map { candidate in keptCameras[candidate.slot].brightness.flatMap { colour(centre, keptCameras[candidate.slot], $0) } })
                if flags.contains(true) {
                    outlierFaces += 1
                    outliers[face] = top.indices.filter { flags[$0] }.map { Int32(top[$0].slot) }
                }
                let ranked = top.indices.map { (slot: top[$0].slot, value: flags[$0] ? top[$0].value * outlierPenalty : top[$0].value) }.sorted { $0.value < $1.value }
                for candidate in ranked {
                    guard let coords = clampedUVs(a, b, c, keptCameras[candidate.slot]) else { continue }
                    best[face] = candidate.value
                    slots[face] = candidate.slot
                    faceUVs.replaceSubrange((face * 6)..<(face * 6 + 6), with: coords)
                    break
                }
            }
            if stopped() { return .failure(CancellationError()) }
            picks.append(PartPick(valid: valid, slots: slots, uvs: faceUVs, best: best, outliers: outliers, nearby: nearby))
            monitor.tick(of: parts.count * 2, from: 0.7, to: 0.85)
        }
        let hints = dominantSlots(parts: parts, world: world, valid: picks.map(\.valid), slots: picks.map(\.slots))
        for (part, input) in parts.enumerated() {
            restSeconds += pace()
            if stopped() { return .failure(CancellationError()) }
            let base = partStart[part]
            let points = world[part]
            let valid = picks[part].valid
            let best = picks[part].best
            let outliers = picks[part].outliers
            let nearby = picks[part].nearby
            var slots = picks[part].slots
            var faceUVs = picks[part].uvs
            picks[part] = PartPick()
            let partHints = hints[part]
            let facesOf = facesByVertex(input, vertexCount: points.count, valid: valid)
            smoothChoices(input, world: points, facesOf: facesOf, valid: valid, best: best, slots: &slots, uvs: &faceUVs, cameras: keptCameras, isVisible: { slot, face in
                isVisible(visible, camera: kept[slot], face: base + face, words: words)
            }, penalty: { slot, face in
                (outliers[face].contains(Int32(slot)) ? outlierPenalty : 1) * tier(slot)
            }, hint: { face in Int(partHints[face]) }, isCancelled: stopped)
            for face in 0..<input.faceCount where valid[face] {
                if slots[face] >= 0 {
                    inPhoto += 1
                    continue
                }
                if face % 256 == 0, stopped() { break }
                let (a, b, c) = facePoints(input, world: points, face: face)
                var bestRelaxed = Float.greatestFiniteMagnitude
                for (mapped, camera) in keptCameras.enumerated() {
                    guard let raw = score(a, b, c, camera, relaxed: true) else { continue }
                    let value = raw * tier(mapped)
                    guard value < bestRelaxed, let coords = clampedUVs(a, b, c, camera) else { continue }
                    bestRelaxed = value
                    slots[face] = mapped
                    faceUVs.replaceSubrange((face * 6)..<(face * 6 + 6), with: coords)
                }
                if slots[face] >= 0 { filled += 1 }
            }
            if stopped() { return .failure(CancellationError()) }
            filled += fillFromNeighbours(input, world: points, valid: valid, slots: &slots, uvs: &faceUVs, cameras: keptCameras, facesOf: facesOf, isCancelled: stopped)
            let looseFilled = holeFix.fillsFromNeighbours
                ? fillFromNeighbours(input, world: points, valid: valid, slots: &slots, uvs: &faceUVs, cameras: keptCameras, facesOf: facesOf, requireSight: false, isCancelled: stopped)
                : 0
            filled += looseFilled
            looseTotal += looseFilled
            mainFaces += slots.filter { $0 >= 0 && $0 < mainSlots.count && mainSlots[$0] }.count
            states.append(PartState(valid: valid, slots: slots, uvs: faceUVs, nearby: nearby))
            monitor.tick(of: parts.count * 2, from: 0.7, to: 0.85)
        }
        monitor.endStage("picking photos")
        DiagnosticsLog.shared.record("Photo hole fix \(holeFix.title): \(looseTotal) faces took the photo of a neighbour without a clear view, \(slivers) thin stretched triangles left out", category: .state)
        DiagnosticsLog.shared.record("Photo model: \(outlierFaces) faces had a photo whose colour did not match the other photos, such as a person or something that moved, and used another photo", category: .state)

        if stopped() { return .failure(CancellationError()) }
        var centroids: [SIMD3<Float>] = []
        centroids.reserveCapacity(faceTotal)
        for face in 0..<faceTotal {
            centroids.append((corners[face * 3] + corners[face * 3 + 1] + corners[face * 3 + 2]) / 3)
        }
        let samples = kept.map { index -> Luminance? in
            restSeconds += pace()
            return candidates[index].imageURL.flatMap(loadLuminance)
        }
        var gains = [Float](repeating: 1, count: kept.count)
        if !load.levelsByViews {
            let pairs = gainPairs(kept: kept, visible: visible, words: words, centroids: centroids, cameras: cameras, samples: samples)
            if stopped() { return .failure(CancellationError()) }
            gains = levelGains(pairs: pairs, count: kept.count)
        }
        let ceilingColour = ceilingMedian(parts: parts, world: world, states: states, cameras: keptCameras, samples: samples, gains: gains)
        if let ceilingColour {
            DiagnosticsLog.shared.record(String(format: "Photo model: ceiling colour for the web ceiling cap %.2f %.2f %.2f", ceilingColour.x, ceilingColour.y, ceilingColour.z), category: .state)
        } else {
            DiagnosticsLog.shared.record("Photo model: no ceiling seen in a photo, the web ceiling cap keeps its plain colour", category: .state)
        }
        monitor.report(0.9)
        monitor.endStage("brightness")
        corners = []
        centroids = []
        visible = []

        var outputs: [PartOutput] = []
        monitor.beginStage()
        var partTints: [[SIMD3<Float>]] = []
        for (part, input) in parts.enumerated() {
            restSeconds += pace()
            if stopped() { return .failure(CancellationError()) }
            if load.levelsByViews {
                partTints.append(viewTints(input, world: world[part], valid: states[part].valid, slots: states[part].slots, nearby: states[part].nearby, cameras: keptCameras, samples: samples, isCancelled: stopped))
            } else {
                partTints.append(seamTints(input, world: world[part], valid: states[part].valid, slots: states[part].slots, cameras: keptCameras, samples: samples, gains: gains, isCancelled: stopped))
            }
            states[part].nearby = []
        }
        DiagnosticsLog.shared.record(load.levelsByViews ? "Photo model colours: each spot evened to the middle colour of the photos that see it" : "Photo model colours: one level per photo and seams evened, the light build for a hot phone", category: .state)
        let headroom = kept.indices.map { liftHeadroom(samples[$0], gain: gains[$0]) }
        var wantedTints = partTints
        let lift = foldLift(tints: &partTints, slots: states.map(\.slots), headroom: headroom)
        var partBoosts = MeshPhotoBoost.localBoost(wanted: wantedTints, slots: states.map(\.slots), lift: lift, cap: exp(seamBlendLimit))
        wantedTints = []
        for slot in gains.indices where slot < lift.count {
            gains[slot] *= lift[slot]
        }
        let lifted = lift.filter { $0 > 1.01 }.count
        let heldBack = lift.indices.filter { lift[$0] > 1.01 && lift[$0] >= headroom[$0] - 0.001 && headroom[$0] < exp(seamBlendLimit) - 0.001 }.count
        DiagnosticsLog.shared.record(String(format: "Photo model colours: seams meet in the middle, %ld of %ld photos brightened where they meet a brighter photo (most %.2fx), %ld held back so their bright parts do not burn", lifted, lift.count, lift.max() ?? 1, heldBack), category: .state)
        let photoSizes = keptCameras.map { sizeAfterLimit(width: Int($0.width), height: Int($0.height)) }
        var rects: [MeshPhotoAtlas.Rect] = []
        var chartOf: [[Int32]] = []
        for (part, input) in parts.enumerated() {
            restSeconds += pace()
            if stopped() { return .failure(CancellationError()) }
            let state = states[part]
            var map = [Int32](repeating: -1, count: input.faceCount)
            let usedSlots = state.slots.indices.map { state.valid[$0] ? state.slots[$0] : -1 }
            for chart in MeshPhotoAtlas.charts(faceCount: input.faceCount, corner: { faceIndex(input, $0, $1) }, slots: usedSlots) {
                guard let first = chart.first, photoSizes.indices.contains(state.slots[first]) else { continue }
                let slot = state.slots[first]
                var worldArea: Float = 0
                for face in chart {
                    map[face] = Int32(rects.count)
                    let (a, b, c) = facePoints(input, world: world[part], face: face)
                    worldArea += simd_length(simd_cross(b - a, c - a)) / 2
                }
                rects.append(MeshPhotoAtlas.rect(slot: slot, faces: chart, uvs: state.uvs, width: photoSizes[slot].width, height: photoSizes[slot].height, worldArea: worldArea))
            }
            chartOf.append(map)
        }
        let pageLimit = MeshPhotoAtlas.pageLimit(available: Int(os_proc_available_memory()), reserve: 2 * minAvailableMemoryBytes)
        guard let atlas = MeshPhotoAtlas.plan(rects, pages: pageLimit) else {
            return .failure(PlainError(message: "The photo parts do not fit in the texture pages."))
        }
        let fullParts = atlas.placements.indices.filter { atlas.placements[$0].width >= rects[$0].width && atlas.placements[$0].height >= rects[$0].height }.count
        DiagnosticsLog.shared.record("Photo model atlas: \(rects.count) photo parts from \(Set(rects.map(\.slot)).count) photos on \(atlas.pageCount) of up to \(pageLimit) pages at \(Int((atlas.scale * 100).rounded()))% size, \(fullParts) parts at full size", category: .state)
        var floorTotal = 0
        var boostTriangles = [[MeshPhotoBoost.Triangle]](repeating: [], count: atlas.pageCount)
        for (part, input) in parts.enumerated() {
            restSeconds += pace()
            if stopped() { return .failure(CancellationError()) }
            let state = states[part]
            var tints = partTints[part]
            partTints[part] = []
            let boosts = part < partBoosts.count ? partBoosts[part] : []
            if part < partBoosts.count { partBoosts[part] = [] }
            var boostedCharts = Set<Int>()
            for face in 0..<input.faceCount where state.valid[face] && face * 3 + 2 < boosts.count && chartOf[part][face] >= 0 {
                if max(boosts[face * 3].max(), boosts[face * 3 + 1].max(), boosts[face * 3 + 2].max()) > MeshPhotoBoost.minBoost {
                    boostedCharts.insert(Int(chartOf[part][face]))
                }
            }
            if holeFix.fillsColour {
                colouredTotal += fillColours(input, world: world[part], valid: state.valid, slots: state.slots, cameras: keptCameras, samples: samples, tints: &tints, isCancelled: stopped, floorFilled: { floorTotal += $0 })
            }
            let local = localFloats(input)
            var positionsBy: [Int: [Float]] = [:]
            var uvsBy: [Int: [Float]] = [:]
            var colorsBy: [Int: [Float]] = [:]
            for face in 0..<input.faceCount where state.valid[face] {
                var page = -1
                var faceUVs = [Float](repeating: 0, count: 6)
                let chart = Int(chartOf[part][face])
                if state.slots[face] >= 0, chart >= 0, chart < atlas.placements.count {
                    let rect = atlas.rects[chart]
                    let place = atlas.placements[chart]
                    page = place.page
                    for corner in 0..<3 {
                        let mapped = MeshPhotoAtlas.remap(u: state.uvs[face * 6 + corner * 2], v: state.uvs[face * 6 + corner * 2 + 1], rect: rect, placement: place, width: photoSizes[rect.slot].width, height: photoSizes[rect.slot].height, pageHeight: atlas.heights[place.page])
                        faceUVs[corner * 2] = mapped.u
                        faceUVs[corner * 2 + 1] = mapped.v
                    }
                    if face * 3 + 2 < boosts.count, page < boostTriangles.count, boostedCharts.contains(chart) {
                        boostTriangles[page].append(MeshPhotoBoost.Triangle(
                            a: SIMD2<Float>(faceUVs[0], faceUVs[1]),
                            b: SIMD2<Float>(faceUVs[2], faceUVs[3]),
                            c: SIMD2<Float>(faceUVs[4], faceUVs[5]),
                            boostA: boosts[face * 3],
                            boostB: boosts[face * 3 + 1],
                            boostC: boosts[face * 3 + 2]
                        ))
                    }
                }
                let key = (page + 1) * 256 + Int(faceClass(input, face))
                let slot = state.slots[face]
                let order = slot >= 0 && slot < keptCameras.count && facesAway(facePoints(input, world: world[part], face: face), from: keptCameras[slot].position) ? [0, 2, 1] : [0, 1, 2]
                for corner in order {
                    let index = Int(faceIndex(input, face, corner))
                    positionsBy[key, default: []].append(contentsOf: local[(index * 3)..<(index * 3 + 3)])
                    let tint = tints[face * 3 + corner]
                    colorsBy[key, default: []].append(contentsOf: [tint.x, tint.y, tint.z])
                    uvsBy[key, default: []].append(contentsOf: [faceUVs[corner * 2], faceUVs[corner * 2 + 1]])
                }
            }
            var positions: [Float] = []
            var uvs: [Float] = []
            var colors: [Float] = []
            var groups: [Group] = []
            for key in positionsBy.keys.sorted() {
                guard let bucketPositions = positionsBy[key], let bucketUVs = uvsBy[key], let bucketColors = colorsBy[key] else { continue }
                let start = positions.count / 3
                positions.append(contentsOf: bucketPositions)
                uvs.append(contentsOf: bucketUVs)
                colors.append(contentsOf: bucketColors)
                groups.append(Group(slot: key / 256 - 1, classId: UInt8(key % 256), start: start, count: bucketPositions.count / 3, colourFill: holeFix.fillsColour && key / 256 - 1 < 0))
            }
            outputs.append(PartOutput(
                positions: positions.withUnsafeBufferPointer { Data(buffer: $0) },
                uvs: uvs.withUnsafeBufferPointer { Data(buffer: $0) },
                colors: colors.withUnsafeBufferPointer { Data(buffer: $0) },
                vertexCount: positions.count / 3,
                groups: groups
            ))
            monitor.tick(of: parts.count, from: 0.9, to: 0.92)
        }
        states = []
        partTints = []
        if holeFix.fillsColour {
            DiagnosticsLog.shared.record("Photo model: \(floorTotal) floor faces with no photo took the colour of the seen floor", category: .state)
        }
        monitor.endStage("seams")

        chartOf = []
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        let photosWithParts = Set(atlas.rects.map(\.slot)).count

        var unreadable = 0
        var boostReport = MeshPhotoBoost.Report()
        var boostSeconds: Double = 0
        var boostFailed = 0
        monitor.beginStage()
        let drawn = MeshPhotoAtlas.draw(plan: atlas, sizes: photoSizes, load: { slot in
            restSeconds += pace()
            monitor.tick(of: max(1, photosWithParts), from: 0.92, to: 0.98)
            guard let url = candidates[kept[slot]].imageURL, let image = loadImage(url) else {
                unreadable += 1
                return nil
            }
            return applyGain(gains[slot], to: image, context: context)
        }, isCancelled: stopped, lowMemory: { lowMemory(available: Int(os_proc_available_memory())) }, finish: { page, context in
            guard page < boostTriangles.count, !boostTriangles[page].isEmpty else { return }
            restSeconds += pace()
            let boostStarted = Date()
            if MeshPhotoBoost.apply(context: context, triangles: boostTriangles[page]) {
                boostReport.pagesChanged += 1
                boostReport.triangles += boostTriangles[page].count
                for triangle in boostTriangles[page] {
                    boostReport.maxBoost = max(boostReport.maxBoost, triangle.maxBoost)
                }
            } else {
                boostFailed += 1
            }
            boostTriangles[page] = []
            boostSeconds += Date().timeIntervalSince(boostStarted)
        })
        boostTriangles = []
        let pages: [CGImage]
        let inTexture: Int
        switch drawn {
        case .success(let value):
            pages = value.pages
            inTexture = value.photosDrawn
        case .failure(let error):
            return .failure(error)
        }
        monitor.endStage("photo pages")
        if boostReport.triangles > 0 {
            DiagnosticsLog.shared.record(String(format: "Photo model colours: %ld faces on %ld pages in brightened photo parts, lit up in place where their photo was held back (most %.2fx), took %.1f s%@", boostReport.triangles, boostReport.pagesChanged, boostReport.maxBoost, boostSeconds, boostFailed > 0 ? ", \(boostFailed) pages could not be changed" : ""), category: .state)
        } else {
            DiagnosticsLog.shared.record("Photo model colours: no face needed brightening in place", category: .state)
        }
        DiagnosticsLog.shared.record(String(format: "Photo model pacing: rested %.1f s so a warm phone is not pushed harder, %@, waited %d times for %.0f s for a hot phone to cool down", restSeconds, big ? "big render paced from the start" : "normal render", monitor.coolWaits, monitor.coolSeconds), category: .state)
        DiagnosticsLog.shared.record("Photo model photos: \(mainSlots.filter { $0 }.count) main photos cover most of the room, \(kept.count - mainSlots.filter { $0 }.count) more only where they see much more, \(mainFaces) triangles coloured from a main photo", category: .state)
        var sources: [PhotoSource?] = []
        switch MeshPhotoAtlas.write(pages, quality: LidarModelGlb.jpegQuality) {
        case .success(let urls):
            sources = urls.map { PhotoSource(url: $0, gain: 1) }
        case .failure(let error):
            if streaming { return .failure(error) }
            DiagnosticsLog.shared.record("Photo model: \(error.localizedDescription) The web model is built from the pages in memory instead.", category: .error)
        }
        monitor.report(1)
        var output = Output(parts: outputs, images: streaming ? [] : pages.map { Optional($0) }, photoSources: sources, photosUnreadable: unreadable, facesInPhoto: inPhoto, facesFilled: filled, totalFaces: totalFaces, photosUsed: kept.count, gains: gains, photosLinedUp: usable.count, photosChecked: candidates.count, photoLimit: limit, photosInTexture: inTexture, photoLongSide: MeshPhotoAtlas.pageSize, photosNudged: nudged, holeFix: holeFix, facesLoose: looseTotal, facesColoured: colouredTotal, facesThin: slivers, ceilingColour: ceilingColour)
        output.atlasPages = atlas.pageCount
        output.atlasScale = atlas.scale
        output.brightenedFaces = boostReport.triangles
        output.brightenedPages = boostReport.pagesChanged
        output.brightenedMost = boostReport.maxBoost
        output.brightenSeconds = boostSeconds
        output.restSeconds = restSeconds
        output.bigRender = big
        output.coolWaits = monitor.coolWaits
        output.coolSeconds = monitor.coolSeconds
        output.mainPhotos = mainSlots.filter { $0 }.count
        output.mainFaces = mainFaces
        output.heatAtStart = heatAtStart
        output.heatAtEnd = ProcessInfo.processInfo.thermalState
        output.outlierFaces = outlierFaces
        return .success(output)
    }

    static func decodePhoto(_ source: PhotoSource, context: CIContext) -> CGImage? {
        guard let image = loadImage(source.url) else { return nil }
        return applyGain(source.gain, to: image, context: context)
    }

    static func photoSize(_ source: PhotoSource) -> (width: Int, height: Int)? {
        guard let reader = CGImageSourceCreateWithURL(source.url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        return sizeAfterLimit(width: width, height: height)
    }

    static func sizeAfterLimit(width: Int, height: Int) -> (width: Int, height: Int) {
        let longSide = max(width, height)
        guard longSide > textureSize else { return (width, height) }
        let scale = Double(textureSize) / Double(longSide)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    static func pixelsAfterLimit(width: Int, height: Int) -> Int {
        let size = sizeAfterLimit(width: width, height: height)
        return size.width * size.height
    }

    static func choosePhotos(visible: [UInt64], cameras: Int, words: Int, limit: Int, steadiness: [Float] = [], bestCamera: [Int32], minBest: Int) -> [Int] {
        let covering = coverCameras(visible: visible, cameras: cameras, words: words, limit: limit, steadiness: steadiness)
        guard !covering.isEmpty, covering.count < limit else { return covering }
        var counts = [Int](repeating: 0, count: cameras)
        for camera in bestCamera where camera >= 0 && Int(camera) < cameras {
            counts[Int(camera)] += 1
        }
        let chosen = Set(covering)
        let extra = (0..<cameras)
            .filter { !chosen.contains($0) && counts[$0] >= minBest }
            .sorted { counts[$0] > counts[$1] || (counts[$0] == counts[$1] && $0 < $1) }
            .prefix(limit - covering.count)
        return (covering + extra).sorted()
    }

    static func lowMemory(available: Int) -> Bool {
        available > 0 && available < minAvailableMemoryBytes
    }

    static func steadiness(motionDegPerS: Float, blurPx: Float? = nil) -> Float {
        if let blurPx, blurPx.isFinite { return 1 / (1 + max(0, blurPx) / LidarMotionSpeed.holdBlurPx) }
        return 1 / (1 + max(0, motionDegPerS) / LidarMotionSpeed.steadyAngularDegPerS)
    }

    static func coverCameras(visible: [UInt64], cameras: Int, words: Int, limit: Int, steadiness: [Float] = []) -> [Int] {
        coverOrder(visible: visible, cameras: cameras, words: words, limit: limit, steadiness: steadiness).sorted()
    }

    static func mainPhotos(visible: [UInt64], cameras: Int, words: Int, limit: Int = mainPhotoLimit, share: Float = mainCoverShare, steadiness: [Float] = []) -> [Int] {
        guard words > 0, visible.count >= cameras * words else { return [] }
        var union = [UInt64](repeating: 0, count: words)
        for camera in 0..<cameras {
            let base = camera * words
            for word in 0..<words {
                union[word] |= visible[base + word]
            }
        }
        let total = union.reduce(0) { $0 + $1.nonzeroBitCount }
        guard total > 0 else { return [] }
        let target = Int((Float(total) * share).rounded(.up))
        return coverOrder(visible: visible, cameras: cameras, words: words, limit: limit, steadiness: steadiness, stopAt: target).sorted()
    }

    static func coverOrder(visible: [UInt64], cameras: Int, words: Int, limit: Int, steadiness: [Float] = [], stopAt: Int = .max) -> [Int] {
        guard words > 0, visible.count >= cameras * words else { return [] }
        var cover = [UInt64](repeating: 0, count: words)
        var covered = 0
        var chosen: [Int] = []
        var used = Set<Int>()
        while chosen.count < limit && covered < stopAt {
            var best = -1
            var bestGain: Float = 0
            for camera in 0..<cameras where !used.contains(camera) {
                let base = camera * words
                var gain = 0
                for word in 0..<words {
                    gain += (visible[base + word] & ~cover[word]).nonzeroBitCount
                }
                let weighted = Float(gain) * (camera < steadiness.count ? steadiness[camera] : 1)
                if weighted > bestGain {
                    bestGain = weighted
                    best = camera
                }
            }
            guard best >= 0 else { break }
            chosen.append(best)
            used.insert(best)
            let base = best * words
            for word in 0..<words {
                covered += (visible[base + word] & ~cover[word]).nonzeroBitCount
                cover[word] |= visible[base + word]
            }
        }
        return chosen
    }

    static func levelGains(pairs: [(Int, Int, Float)], count: Int) -> [Float] {
        guard count > 0 else { return [] }
        var logs = [Float](repeating: 0, count: count)
        guard !pairs.isEmpty else { return logs.map { _ in 1 } }
        var linked = [Bool](repeating: false, count: count)
        for (a, b, _) in pairs {
            linked[a] = true
            linked[b] = true
        }
        let linkedCount = Float(linked.filter { $0 }.count)
        for _ in 0..<100 {
            var sum = [Float](repeating: 0, count: count)
            var seen = [Int](repeating: 0, count: count)
            for (a, b, ratio) in pairs {
                sum[a] += logs[b] + ratio
                seen[a] += 1
                sum[b] += logs[a] - ratio
                seen[b] += 1
            }
            var next = logs
            for index in 0..<count where seen[index] > 0 {
                next[index] = (logs[index] + sum[index] / Float(seen[index])) / 2
            }
            let mean = next.indices.reduce(Float(0)) { linked[$1] ? $0 + next[$1] : $0 } / linkedCount
            logs = next.indices.map { linked[$0] ? next[$0] - mean : 0 }
        }
        let limit = log(maxGain)
        return logs.map { exp(min(max($0, -limit), limit)) }
    }

    static func project(_ point: SIMD3<Float>, _ camera: Camera) -> SIMD2<Float>? {
        let local = camera.view * SIMD4<Float>(point, 1)
        let distance = -local.z
        guard distance >= minDistance, distance <= maxDistance else { return nil }
        let u = camera.fx * local.x / distance + camera.cx
        let v = -camera.fy * local.y / distance + camera.cy
        guard u >= 0, v >= 0, u < camera.width, v < camera.height else { return nil }
        return SIMD2<Float>(u, v)
    }

    static func projectInFront(_ point: SIMD3<Float>, _ camera: Camera) -> SIMD2<Float>? {
        let local = camera.view * SIMD4<Float>(point, 1)
        let distance = -local.z
        guard distance >= minDistance else { return nil }
        return SIMD2<Float>(camera.fx * local.x / distance + camera.cx, -camera.fy * local.y / distance + camera.cy)
    }

    static func clampedUVs(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ camera: Camera) -> [Float]? {
        var coords: [Float] = []
        coords.reserveCapacity(6)
        for point in [a, b, c] {
            guard let pixel = projectInFront(point, camera) else { return nil }
            coords.append(min(max(pixel.x / camera.width, 0), 1))
            coords.append(min(max(pixel.y / camera.height, 0), 1))
        }
        return coords
    }

    static func score(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ camera: Camera, relaxed: Bool = false) -> Float? {
        let centroid = (a + b + c) / 3
        guard let center = project(centroid, camera) else { return nil }
        if relaxed {
            guard projectInFront(a, camera) != nil, projectInFront(b, camera) != nil, projectInFront(c, camera) != nil else { return nil }
        } else {
            guard project(a, camera) != nil, project(b, camera) != nil, project(c, camera) != nil else { return nil }
        }
        let toCamera = camera.position - centroid
        let distance = simd_length(toCamera)
        guard distance > 0 else { return nil }
        let cross = simd_cross(b - a, c - a)
        let area = simd_length(cross)
        let facing = area > 0 ? abs(simd_dot(cross / area, toCamera / distance)) : 1
        guard facing >= (relaxed ? relaxedMinFacing : minFacing) else { return nil }
        switch depthAgrees(centroid, at: center, camera, relaxed: relaxed) {
        case .some(false):
            return nil
        case .none:
            if relaxed { return nil }
        case .some(true):
            break
        }
        if cornersHidden(a, b, c, camera, relaxed: relaxed) { return nil }
        let halfWidth = camera.width / 2
        let halfHeight = camera.height / 2
        let offCenter = max(abs(center.x - halfWidth) / halfWidth, abs(center.y - halfHeight) / halfHeight)
        let pixelsPerSquareMeter = camera.fx * camera.fy * facing * facing / (distance * distance)
        guard pixelsPerSquareMeter > 0 else { return nil }
        let along = -(camera.view * SIMD4<Float>(centroid, 1)).z
        return 1_000_000 * (1 + offCenter) * camera.blurPenalty * exposurePenalty(center, camera) * depthEdgePenalty(center, along: along, camera) * depthFitPenalty(a, b, c, camera) / pixelsPerSquareMeter
    }

    static func depthEdgePenalty(_ pixel: SIMD2<Float>, along: Float, _ camera: Camera) -> Float {
        guard camera.depthWidth > 0, camera.depthHeight > 0 else { return 1 }
        let stepX = edgeReachPx * camera.width / Float(camera.depthWidth)
        let stepY = edgeReachPx * camera.height / Float(camera.depthHeight)
        var high = -Float.greatestFiniteMagnitude
        var low = Float.greatestFiniteMagnitude
        var count = 0
        for step in 0..<5 {
            let offset: SIMD2<Float>
            switch step {
            case 1: offset = SIMD2<Float>(stepX, 0)
            case 2: offset = SIMD2<Float>(-stepX, 0)
            case 3: offset = SIMD2<Float>(0, stepY)
            case 4: offset = SIMD2<Float>(0, -stepY)
            default: offset = .zero
            }
            guard let measured = depthAt(pixel + offset, camera, trustedOnly: false), measured > 0 else { continue }
            high = max(high, measured)
            low = min(low, measured)
            count += 1
        }
        guard count >= 2 else { return 1 }
        return high - low > edgeJumpM + edgeJumpShare * along ? edgePenalty : 1
    }

    static func depthFitPenalty(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ camera: Camera) -> Float {
        let centroid = (a + b + c) / 3
        var misfit: Float = 0
        for step in 0..<4 {
            let corner: SIMD3<Float>
            switch step {
            case 1: corner = a
            case 2: corner = b
            case 3: corner = c
            default: corner = centroid
            }
            let point = corner + (centroid - corner) * cornerInset
            guard let pixel = project(point, camera), let measured = depthAt(pixel, camera, trustedOnly: false) else { continue }
            misfit = max(misfit, abs(measured + (camera.view * SIMD4<Float>(point, 1)).z))
        }
        let along = -(camera.view * SIMD4<Float>(centroid, 1)).z
        let scale = depthFitM + depthFitShare * max(along, 0)
        let ratio = misfit / scale
        return min(depthFitMax, 1 + ratio * ratio)
    }

    static func exposurePenalty(_ pixel: SIMD2<Float>, _ camera: Camera) -> Float {
        guard let sample = camera.brightness, sample.width > 0, sample.height > 0, sample.values.count >= sample.width * sample.height, camera.width > 0, camera.height > 0 else { return 1 }
        let x = min(max(Int(pixel.x * Float(sample.width) / camera.width), 0), sample.width - 1)
        let y = min(max(Int(pixel.y * Float(sample.height) / camera.height), 0), sample.height - 1)
        let value = sample.values[y * sample.width + x]
        return value >= blownOutLevel || value <= tooDarkLevel ? badExposurePenalty : 1
    }

    static func depthAt(_ pixel: SIMD2<Float>, _ camera: Camera, trustedOnly: Bool) -> Float? {
        guard let depth = camera.depth, camera.depthWidth > 0, camera.depthHeight > 0, depth.count >= camera.depthWidth * camera.depthHeight else { return nil }
        let du = min(max(Int(pixel.x * Float(camera.depthWidth) / camera.width), 0), camera.depthWidth - 1)
        let dv = min(max(Int(pixel.y * Float(camera.depthHeight) / camera.height), 0), camera.depthHeight - 1)
        let index = dv * camera.depthWidth + du
        if trustedOnly, let confidence = camera.confidence, confidence.count == depth.count, confidence[index] == 0 { return nil }
        let millimeters = depth[index]
        guard millimeters > 0 else { return nil }
        return Float(millimeters) / 1000
    }

    static func depthTolerance(_ along: Float, relaxed: Bool) -> Float {
        relaxed ? 0.2 + 0.06 * along : 0.08 + 0.03 * along
    }

    static func depthAgrees(_ point: SIMD3<Float>, at pixel: SIMD2<Float>, _ camera: Camera, relaxed: Bool) -> Bool? {
        guard let measured = depthAt(pixel, camera, trustedOnly: relaxed) else { return nil }
        let along = -(camera.view * SIMD4<Float>(point, 1)).z
        return abs(measured - along) <= depthTolerance(along, relaxed: relaxed)
    }

    static func cornersHidden(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ camera: Camera, relaxed: Bool) -> Bool {
        let centroid = (a + b + c) / 3
        for corner in [a, b, c] {
            let point = corner + (centroid - corner) * cornerInset
            guard let pixel = project(point, camera), let measured = depthAt(pixel, camera, trustedOnly: relaxed) else { continue }
            let along = -(camera.view * SIMD4<Float>(point, 1)).z
            if along - measured > depthTolerance(along, relaxed: relaxed) { return true }
        }
        return false
    }

    static func seesSpot(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ camera: Camera) -> Bool {
        let centroid = (a + b + c) / 3
        guard let center = project(centroid, camera) else { return false }
        return depthAgrees(centroid, at: center, camera, relaxed: true) == true && !cornersHidden(a, b, c, camera, relaxed: true)
    }

    static func confidenceValues(_ data: Data?, count: Int) -> [UInt8]? {
        guard let data, count > 0, data.count >= count else { return nil }
        return [UInt8](data.prefix(count))
    }

    static func blurPenalty(_ blurPx: Float?) -> Float {
        guard let blurPx, blurPx.isFinite else { return 1 }
        let ratio = max(0, blurPx) / LidarMotionSpeed.holdBlurPx
        let single = 1 + ratio * ratio
        let squared = single * single
        return squared * squared
    }

    static func facesByVertex(_ input: PartInput, vertexCount: Int, valid: [Bool]) -> [[Int32]] {
        var facesOf = [[Int32]](repeating: [], count: vertexCount)
        for face in 0..<input.faceCount where valid[face] {
            for corner in 0..<3 {
                facesOf[Int(faceIndex(input, face, corner))].append(Int32(face))
            }
        }
        return facesOf
    }

    static func isSliver(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Bool {
        let lengths = [simd_distance(a, b), simd_distance(b, c), simd_distance(c, a)]
        guard let longest = lengths.max(), longest.isFinite, longest >= sliverMinLongEdge else { return false }
        let area = simd_length(simd_cross(b - a, c - a)) / 2
        return area.isFinite && 2 * area / longest < sliverMaxThinness * longest
    }

    static func facePoints(_ input: PartInput, world: [SIMD3<Float>], face: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        (world[Int(faceIndex(input, face, 0))], world[Int(faceIndex(input, face, 1))], world[Int(faceIndex(input, face, 2))])
    }

    static func edgeNeighbours(_ input: PartInput, facesOf: [[Int32]], face: Int) -> [Int] {
        var shared: [Int32: Int] = [:]
        for corner in 0..<3 {
            let vertex = Int(faceIndex(input, face, corner))
            guard facesOf.indices.contains(vertex) else { continue }
            for other in facesOf[vertex] where Int(other) != face {
                shared[other, default: 0] += 1
            }
        }
        return shared.filter { $0.value >= 2 }.map { Int($0.key) }.sorted()
    }

    static func choiceCost(_ value: Float?, best: Float, slot: Int, around: [Int]) -> Float? {
        guard let value, value > 0, best > 0 else { return nil }
        let differ = around.filter { $0 != slot }.count
        return log(max(value / best, 1)) + photoSwitchCost * Float(differ)
    }

    @discardableResult
    static func smoothChoices(_ input: PartInput, world: [SIMD3<Float>], facesOf: [[Int32]], valid: [Bool], best: [Float], slots: inout [Int], uvs: inout [Float], cameras: [Camera], isVisible: (Int, Int) -> Bool, penalty: (Int, Int) -> Float = { _, _ in 1 }, hint: (Int) -> Int = { _ in -1 }, isCancelled: () -> Bool = { false }) -> Int {
        var neighbours = [[Int]](repeating: [], count: input.faceCount)
        for face in 0..<input.faceCount where valid[face] && slots[face] >= 0 {
            neighbours[face] = edgeNeighbours(input, facesOf: facesOf, face: face)
        }
        var total = 0
        for _ in 0..<smoothRounds {
            if isCancelled() { break }
            var changed = 0
            for face in 0..<input.faceCount where valid[face] && slots[face] >= 0 && !neighbours[face].isEmpty && best[face] < .greatestFiniteMagnitude {
                if face % 4096 == 0, isCancelled() { break }
                var around = neighbours[face].map { slots[$0] }
                let suggested = hint(face)
                if suggested >= 0 {
                    around.append(contentsOf: repeatElement(suggested, count: hintWeight))
                }
                let current = slots[face]
                guard current < cameras.count else { continue }
                let (a, b, c) = facePoints(input, world: world, face: face)
                guard let own = choiceCost(score(a, b, c, cameras[current]).map { $0 * penalty(current, face) }, best: best[face], slot: current, around: around) else { continue }
                var pick: (slot: Int, cost: Float, coords: [Float])?
                for slot in Set(around).sorted() where slot >= 0 && slot != current && slot < cameras.count && isVisible(slot, face) {
                    guard let cost = choiceCost(score(a, b, c, cameras[slot]).map { $0 * penalty(slot, face) }, best: best[face], slot: slot, around: around), cost < (pick?.cost ?? own), let coords = clampedUVs(a, b, c, cameras[slot]) else { continue }
                    pick = (slot: slot, cost: cost, coords: coords)
                }
                guard let pick else { continue }
                slots[face] = pick.slot
                uvs.replaceSubrange((face * 6)..<(face * 6 + 6), with: pick.coords)
                changed += 1
            }
            total += changed
            if changed == 0 { break }
        }
        return total
    }

    static func facesAway(_ corners: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), from camera: SIMD3<Float>) -> Bool {
        let (a, b, c) = corners
        let normal = simd_cross(b - a, c - a)
        return simd_dot(normal, camera - (a + b + c) / 3) < 0
    }

    static func hintCell(_ point: SIMD3<Float>) -> SIMD3<Int32> {
        let scaled = simd_clamp((point / hintCellM).rounded(.down), SIMD3(repeating: -hintCellLimit), SIMD3(repeating: hintCellLimit))
        return SIMD3<Int32>(Int32(scaled.x), Int32(scaled.y), Int32(scaled.z))
    }

    static func dominantSlots(parts: [PartInput], world: [[SIMD3<Float>]], valid: [[Bool]], slots: [[Int]]) -> [[Int32]] {
        var votes: [SIMD3<Int32>: [Int32: Int]] = [:]
        var cells: [[SIMD3<Int32>]] = []
        cells.reserveCapacity(parts.count)
        for (part, input) in parts.enumerated() {
            var own = [SIMD3<Int32>](repeating: .zero, count: input.faceCount)
            for face in 0..<input.faceCount where face < valid[part].count && valid[part][face] {
                let (a, b, c) = facePoints(input, world: world[part], face: face)
                guard a != invalidPoint, b != invalidPoint, c != invalidPoint else { continue }
                let cell = hintCell((a + b + c) / 3)
                own[face] = cell
                let slot = slots[part][face]
                if slot >= 0 {
                    votes[cell, default: [:]][Int32(slot), default: 0] += 1
                }
            }
            cells.append(own)
        }
        var winner: [SIMD3<Int32>: Int32] = [:]
        winner.reserveCapacity(votes.count)
        for cell in votes.keys {
            var around: [Int32: Int] = [:]
            for dx in -1...1 {
                for dy in -1...1 {
                    for dz in -1...1 {
                        guard let counts = votes[cell &+ SIMD3<Int32>(Int32(dx), Int32(dy), Int32(dz))] else { continue }
                        for (slot, count) in counts {
                            around[slot, default: 0] += count
                        }
                    }
                }
            }
            winner[cell] = around.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
        }
        return parts.indices.map { part in
            (0..<parts[part].faceCount).map { face in
                face < valid[part].count && valid[part][face] ? (winner[cells[part][face]] ?? -1) : -1
            }
        }
    }

    static func fillFromNeighbours(_ input: PartInput, world: [SIMD3<Float>], valid: [Bool], slots: inout [Int], uvs: inout [Float], cameras: [Camera], facesOf known: [[Int32]]? = nil, requireSight: Bool = true, isCancelled: () -> Bool = { false }) -> Int {
        let facesOf = known ?? facesByVertex(input, vertexCount: world.count, valid: valid)
        var open = (0..<input.faceCount).filter { valid[$0] && slots[$0] < 0 }
        var total = 0
        for _ in 0..<(requireSight ? fillRings : looseFillRings) where !open.isEmpty {
            if isCancelled() { break }
            var found: [(face: Int, slot: Int, coords: [Float])] = []
            for face in open {
                let (a, b, c) = facePoints(input, world: world, face: face)
                search: for corner in 0..<3 {
                    for neighbour in facesOf[Int(faceIndex(input, face, corner))] where slots[Int(neighbour)] >= 0 {
                        let slot = slots[Int(neighbour)]
                        guard !requireSight || seesSpot(a, b, c, cameras[slot]), let coords = clampedUVs(a, b, c, cameras[slot]) else { continue }
                        found.append((face: face, slot: slot, coords: coords))
                        break search
                    }
                }
            }
            if found.isEmpty { break }
            for item in found {
                slots[item.face] = item.slot
                uvs.replaceSubrange((item.face * 6)..<(item.face * 6 + 6), with: item.coords)
            }
            total += found.count
            let done = Set(found.map(\.face))
            open.removeAll { done.contains($0) }
        }
        return total
    }

    static func fillColours(_ input: PartInput, world: [SIMD3<Float>], valid: [Bool], slots: [Int], cameras: [Camera], samples: [Luminance?], tints: inout [SIMD3<Float>], isCancelled: () -> Bool = { false }, floorFilled: (Int) -> Void = { _ in }) -> Int {
        guard tints.count >= input.faceCount * 3 else { return 0 }
        let facesOf = facesByVertex(input, vertexCount: world.count, valid: valid)
        var colours = [SIMD3<Float>?](repeating: nil, count: input.faceCount)
        for face in 0..<input.faceCount where valid[face] && slots[face] >= 0 && slots[face] < cameras.count && slots[face] < samples.count {
            guard let sample = samples[slots[face]] else { continue }
            let (a, b, c) = facePoints(input, world: world, face: face)
            colours[face] = colour((a + b + c) / 3, cameras[slots[face]], sample)
        }
        var open = (0..<input.faceCount).filter { valid[$0] && slots[$0] < 0 }
        var total = 0
        let floorSeen = (0..<input.faceCount).compactMap { face -> SIMD3<Float>? in
            rawClass(input, face) == floorClass ? colours[face] : nil
        }
        if let floor = floorMedian(floorSeen) {
            let bare = open.filter { rawClass(input, $0) == floorClass }
            for face in bare { colours[face] = floor }
            total += bare.count
            floorFilled(bare.count)
            let done = Set(bare)
            open.removeAll { done.contains($0) }
        }
        for _ in 0..<looseFillRings where !open.isEmpty {
            if isCancelled() { break }
            var found: [(face: Int, value: SIMD3<Float>)] = []
            for face in open {
                var sum = SIMD3<Float>(repeating: 0)
                var count: Float = 0
                for corner in 0..<3 {
                    for neighbour in facesOf[Int(faceIndex(input, face, corner))] {
                        if let value = colours[Int(neighbour)] {
                            sum += value
                            count += 1
                        }
                    }
                }
                if count > 0 { found.append((face: face, value: sum / count)) }
            }
            if found.isEmpty { break }
            for item in found { colours[item.face] = item.value }
            total += found.count
            let done = Set(found.map(\.face))
            open.removeAll { done.contains($0) }
        }
        for face in 0..<input.faceCount where valid[face] && slots[face] < 0 {
            let value = colours[face] ?? SIMD3<Float>(repeating: unfilledGrey)
            for corner in 0..<3 {
                tints[face * 3 + corner] = value
            }
        }
        return total
    }

    static func seamShades(_ input: PartInput, world: [SIMD3<Float>], valid: [Bool], slots: [Int], cameras: [Camera], samples: [Luminance?], gains: [Float], isCancelled: () -> Bool = { false }) -> [Float] {
        seamTints(input, world: world, valid: valid, slots: slots, cameras: cameras, samples: samples, gains: gains, isCancelled: isCancelled).map { ($0.x + $0.y + $0.z) / 3 }
    }

    static func seamTints(_ input: PartInput, world: [SIMD3<Float>], valid: [Bool], slots: [Int], cameras: [Camera], samples: [Luminance?], gains: [Float], isCancelled: () -> Bool = { false }) -> [SIMD3<Float>] {
        var shades = [SIMD3<Float>](repeating: SIMD3<Float>(repeating: 1), count: input.faceCount * 3)
        let slotSpan = cameras.count + 1
        var nodeOf: [Int: Int] = [:]
        var nodeVertex: [Int] = []
        var nodeSlot: [Int] = []
        var cornerNode = [Int](repeating: -1, count: input.faceCount * 3)
        for face in 0..<input.faceCount where valid[face] && slots[face] >= 0 && slots[face] < cameras.count {
            for corner in 0..<3 {
                let vertex = Int(faceIndex(input, face, corner))
                let key = vertex * slotSpan + slots[face]
                if let node = nodeOf[key] {
                    cornerNode[face * 3 + corner] = node
                } else {
                    nodeOf[key] = nodeVertex.count
                    cornerNode[face * 3 + corner] = nodeVertex.count
                    nodeVertex.append(vertex)
                    nodeSlot.append(slots[face])
                }
            }
        }
        guard !nodeVertex.isEmpty else { return shades }
        var nodesAt: [Int: [Int]] = [:]
        for node in nodeVertex.indices {
            nodesAt[nodeVertex[node], default: []].append(node)
        }
        var value = [SIMD3<Float>](repeating: .zero, count: nodeVertex.count)
        var fixed = [Bool](repeating: false, count: nodeVertex.count)
        let limit = SIMD3<Float>(repeating: seamBlendLimit)
        for (vertex, nodes) in nodesAt where nodes.count > 1 {
            var levels: [(node: Int, level: SIMD3<Float>)] = []
            for node in nodes {
                let slot = nodeSlot[node]
                guard slot < samples.count, let sample = samples[slot], let raw = softColour(world[vertex], cameras[slot], sample) else { continue }
                guard raw.min() > seamDarkLevel, raw.max() < gainSampleCeiling else { continue }
                levels.append((node: node, level: logs(raw * (slot < gains.count ? gains[slot] : 1))))
            }
            guard levels.count > 1 else { continue }
            let target = levels.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.level } / Float(levels.count)
            for item in levels {
                value[item.node] = simd_clamp(target - item.level, -limit, limit)
                fixed[item.node] = true
            }
        }
        guard fixed.contains(true) else { return shades }
        var neighbours = [[Int32]](repeating: [], count: nodeVertex.count)
        for face in 0..<input.faceCount {
            let n0 = cornerNode[face * 3], n1 = cornerNode[face * 3 + 1], n2 = cornerNode[face * 3 + 2]
            guard n0 >= 0, n1 >= 0, n2 >= 0 else { continue }
            neighbours[n0].append(contentsOf: [Int32(n1), Int32(n2)])
            neighbours[n1].append(contentsOf: [Int32(n0), Int32(n2)])
            neighbours[n2].append(contentsOf: [Int32(n0), Int32(n1)])
        }
        spreadSeams(&value, fixed: fixed, neighbours: neighbours, isCancelled: isCancelled)
        for corner in cornerNode.indices where cornerNode[corner] >= 0 {
            shades[corner] = exps(value[cornerNode[corner]])
        }
        return shades
    }

    static func spreadSeams(_ value: inout [SIMD3<Float>], fixed: [Bool], neighbours: [[Int32]], isCancelled: () -> Bool = { false }) {
        let count = value.count
        guard count > 0, fixed.count == count, neighbours.count == count else { return }
        func times(_ p: [SIMD3<Float>]) -> [SIMD3<Float>] {
            var out = [SIMD3<Float>](repeating: .zero, count: count)
            for node in 0..<count where !fixed[node] {
                var sum = SIMD3<Float>(repeating: 0)
                for neighbour in neighbours[node] where !fixed[Int(neighbour)] {
                    sum += p[Int(neighbour)]
                }
                out[node] = (Float(neighbours[node].count) + seamBlendScreen) * p[node] - sum
            }
            return out
        }
        func dot(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> SIMD3<Float> {
            var total = SIMD3<Float>(repeating: 0)
            for index in a.indices {
                total += a[index] * b[index]
            }
            return total
        }
        func divide(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3<Float>(b.x > 1e-20 ? a.x / b.x : 0, b.y > 1e-20 ? a.y / b.y : 0, b.z > 1e-20 ? a.z / b.z : 0)
        }
        var pull = [SIMD3<Float>](repeating: .zero, count: count)
        for node in 0..<count where !fixed[node] {
            for neighbour in neighbours[node] where fixed[Int(neighbour)] {
                pull[node] += value[Int(neighbour)]
            }
        }
        var x = [SIMD3<Float>](repeating: .zero, count: count)
        var r = pull
        var p = r
        var rr = dot(r, r)
        let start = rr.max()
        guard start > 0 else {
            for node in 0..<count where !fixed[node] {
                value[node] = .zero
            }
            return
        }
        for round in 0..<seamRounds {
            if round % 20 == 0, isCancelled() { break }
            let ap = times(p)
            let alpha = divide(rr, dot(p, ap))
            for node in 0..<count {
                x[node] += alpha * p[node]
                r[node] -= alpha * ap[node]
            }
            let next = dot(r, r)
            if next.max() <= start * seamSolveTolerance { break }
            let beta = divide(next, rr)
            for node in 0..<count {
                p[node] = r[node] + beta * p[node]
            }
            rr = next
        }
        for node in 0..<count where !fixed[node] {
            value[node] = x[node]
        }
    }

    static func outlierFlags(_ colours: [SIMD3<Float>?]) -> [Bool] {
        let logged = colours.map { colour in
            colour.map { SIMD3<Float>(log(min(max($0.x, 0.03), 1)), log(min(max($0.y, 0.03), 1)), log(min(max($0.z, 0.03), 1))) }
        }
        let present = logged.compactMap { $0 }
        guard present.count >= 3 else { return colours.map { _ in false } }
        func median(_ values: [Float]) -> Float {
            let sorted = values.sorted()
            let middle = sorted.count / 2
            return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        }
        let centre = SIMD3<Float>(median(present.map { $0.x }), median(present.map { $0.y }), median(present.map { $0.z }))
        return logged.map { value in
            guard let value else { return false }
            let off = abs(value - centre)
            return max(off.x, max(off.y, off.z)) > outlierDistance
        }
    }

    static func logs(_ value: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(log(value.x), log(value.y), log(value.z))
    }

    static func exps(_ value: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(exp(value.x), exp(value.y), exp(value.z))
    }

    static func liftHeadroom(_ sample: Luminance?, gain: Float) -> Float {
        guard let rgb = sample?.rgb, rgb.count >= 3 else { return 1 }
        let pixels = rgb.count / 3
        var counts = [Int](repeating: 0, count: 256)
        for index in 0..<pixels {
            counts[Int(max(rgb[index * 3], rgb[index * 3 + 1], rgb[index * 3 + 2]))] += 1
        }
        let wanted = min(pixels - 1, Int(Float(pixels) * liftPercentile))
        var seen = 0
        var level = 255
        for value in 0..<256 {
            seen += counts[value]
            if seen > wanted {
                level = value
                break
            }
        }
        let top = Float(level) / 255 * gain
        return min(max(1, liftCeiling / max(top, 0.01)), exp(seamBlendLimit))
    }

    static func ceilingMedian(parts: [PartInput], world: [[SIMD3<Float>]], states: [PartState], cameras: [Camera], samples: [Luminance?], gains: [Float]) -> SIMD3<Float>? {
        var total = 0
        for (part, input) in parts.enumerated() where part < states.count && part < world.count {
            for face in 0..<input.faceCount where states[part].valid[face] && states[part].slots[face] >= 0 && rawClass(input, face) == ceilingClass {
                total += 1
            }
        }
        guard total > 0 else { return nil }
        let step = max(1, total / ceilingColourSamples)
        var seen: [SIMD3<Float>] = []
        var index = 0
        for (part, input) in parts.enumerated() where part < states.count && part < world.count {
            let state = states[part]
            for face in 0..<input.faceCount where state.valid[face] && state.slots[face] >= 0 && rawClass(input, face) == ceilingClass {
                index += 1
                guard (index - 1) % step == 0 else { continue }
                let slot = state.slots[face]
                guard slot < cameras.count, slot < samples.count, let sample = samples[slot] else { continue }
                let (a, b, c) = facePoints(input, world: world[part], face: face)
                guard let value = colour((a + b + c) / 3, cameras[slot], sample) else { continue }
                seen.append(simd_clamp(value * (slot < gains.count ? gains[slot] : 1), SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1)))
            }
        }
        guard !seen.isEmpty else { return nil }
        func middle(_ values: [Float]) -> Float {
            let sorted = values.sorted()
            return sorted[sorted.count / 2]
        }
        return SIMD3<Float>(middle(seen.map(\.x)), middle(seen.map(\.y)), middle(seen.map(\.z)))
    }

    static func foldLift(tints: inout [[SIMD3<Float>]], slots: [[Int]], headroom: [Float]) -> [Float] {
        var lift = [Float](repeating: 1, count: headroom.count)
        for (part, partSlots) in slots.enumerated() where part < tints.count {
            for (face, slot) in partSlots.enumerated() where slot >= 0 && slot < lift.count && face * 3 + 2 < tints[part].count {
                for corner in 0..<3 {
                    lift[slot] = max(lift[slot], tints[part][face * 3 + corner].max())
                }
            }
        }
        for slot in lift.indices {
            lift[slot] = min(lift[slot], max(headroom[slot], 1))
        }
        let one = SIMD3<Float>(repeating: 1)
        for (part, partSlots) in slots.enumerated() where part < tints.count {
            for (face, slot) in partSlots.enumerated() where slot >= 0 && slot < lift.count && face * 3 + 2 < tints[part].count {
                for corner in 0..<3 {
                    tints[part][face * 3 + corner] = simd_min(tints[part][face * 3 + corner] / lift[slot], one)
                }
            }
        }
        return lift
    }

    static func floorMedian(_ colours: [SIMD3<Float>]) -> SIMD3<Float>? {
        guard colours.count >= minFloorFacesForMedian else { return nil }
        func middle(_ values: [Float]) -> Float {
            let sorted = values.sorted()
            return sorted[sorted.count / 2]
        }
        return SIMD3<Float>(middle(colours.map(\.x)), middle(colours.map(\.y)), middle(colours.map(\.z)))
    }

    static func camera(_ frame: MeshFrame) -> Camera {
        let depth = loadDepth(frame)
        let transform = frame.cameraTransform
        return Camera(
            view: transform.inverse,
            position: SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z),
            width: Float(frame.imageWidth),
            height: Float(frame.imageHeight),
            fx: frame.fx,
            fy: frame.fy,
            cx: frame.cx,
            cy: frame.cy,
            depth: depth,
            depthWidth: depth == nil ? 0 : frame.depthWidth,
            depthHeight: depth == nil ? 0 : frame.depthHeight,
            blurPenalty: blurPenalty(LidarHighResPlan.referenceBlurPx(frame.blurPx, imageWidth: Float(frame.imageWidth))),
            confidence: depth == nil ? nil : loadConfidence(frame)
        )
    }

    private static func visibility(corners: [SIMD3<Float>], faceTotal: Int, words: Int, cameras: [Camera], monitor: Monitor, big: Bool) -> ([UInt64], [Int32]) {
        var visible = [UInt64](repeating: 0, count: cameras.count * words)
        var bestCamera = [Int32](repeating: -1, count: faceTotal)
        let chunks = (faceTotal + chunkFaces - 1) / chunkFaces
        visible.withUnsafeMutableBufferPointer { bits in
            bestCamera.withUnsafeMutableBufferPointer { best in
                corners.withUnsafeBufferPointer { points in
                    monitor.beginStage()
                    DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                        guard !monitor.isCancelled else { return }
                        _ = MeshPhotoPacing.rest(isCancelled: { monitor.isCancelled }, big: big, monitor: monitor)
                        guard !monitor.isCancelled else { return }
                        let start = chunk * chunkFaces
                        let end = min(start + chunkFaces, faceTotal)
                        for face in start..<end {
                            if face % 256 == 0, monitor.isCancelled { return }
                            let a = points[face * 3]
                            let b = points[face * 3 + 1]
                            let c = points[face * 3 + 2]
                            var bestScore = Float.greatestFiniteMagnitude
                            for (index, camera) in cameras.enumerated() {
                                guard let value = score(a, b, c, camera) else { continue }
                                bits[index * words + face / 64] |= UInt64(1) << UInt64(face % 64)
                                if value < bestScore {
                                    bestScore = value
                                    best[face] = Int32(index)
                                }
                            }
                        }
                        monitor.tick(of: chunks, from: 0.15, to: 0.7)
                    }
                }
            }
        }
        return (visible, bestCamera)
    }

    private static func isVisible(_ visible: [UInt64], camera: Int, face: Int, words: Int) -> Bool {
        visible[camera * words + face / 64] & (UInt64(1) << UInt64(face % 64)) != 0
    }

    struct Luminance {
        let width: Int
        let height: Int
        let values: [UInt8]
        var rgb: [UInt8]? = nil
    }

    private static func gainPairs(kept: [Int], visible: [UInt64], words: Int, centroids: [SIMD3<Float>], cameras: [Camera], samples: [Luminance?]) -> [(Int, Int, Float)] {
        var pairs: [(Int, Int, Float)] = []
        for a in kept.indices {
            guard let first = samples[a] else { continue }
            for b in kept.indices where b > a {
                guard let second = samples[b] else { continue }
                var shared: [Int] = []
                for word in 0..<words {
                    var bits = visible[kept[a] * words + word] & visible[kept[b] * words + word]
                    while bits != 0 {
                        shared.append(word * 64 + bits.trailingZeroBitCount)
                        bits &= bits - 1
                    }
                }
                guard shared.count >= 200 else { continue }
                let step = max(1, shared.count / 400)
                var ratios: [Float] = []
                for position in stride(from: 0, to: shared.count, by: step) {
                    let point = centroids[shared[position]]
                    guard let la = luminance(point, cameras[kept[a]], first), let lb = luminance(point, cameras[kept[b]], second), la > 0.03, lb > 0.03, la < gainSampleCeiling, lb < gainSampleCeiling else { continue }
                    ratios.append(log(lb / la))
                }
                guard ratios.count >= 100 else { continue }
                ratios.sort()
                pairs.append((a, b, ratios[ratios.count / 2]))
            }
        }
        return pairs
    }

    private static func luminance(_ point: SIMD3<Float>, _ camera: Camera, _ sample: Luminance) -> Float? {
        guard let pixel = project(point, camera) else { return nil }
        let x = min(Int(pixel.x * Float(sample.width) / camera.width), sample.width - 1)
        let y = min(Int(pixel.y * Float(sample.height) / camera.height), sample.height - 1)
        return Float(sample.values[y * sample.width + x]) / 255
    }

    private static func colour(_ point: SIMD3<Float>, _ camera: Camera, _ sample: Luminance) -> SIMD3<Float>? {
        guard let pixel = project(point, camera) else { return nil }
        let x = min(Int(pixel.x * Float(sample.width) / camera.width), sample.width - 1)
        let y = min(Int(pixel.y * Float(sample.height) / camera.height), sample.height - 1)
        let index = y * sample.width + x
        if let rgb = sample.rgb, rgb.count == sample.width * sample.height * 3 {
            return SIMD3<Float>(Float(rgb[index * 3]), Float(rgb[index * 3 + 1]), Float(rgb[index * 3 + 2])) / 255
        }
        return SIMD3<Float>(repeating: Float(sample.values[index]) / 255)
    }

    static func viewTints(_ input: PartInput, world: [SIMD3<Float>], valid: [Bool], slots: [Int], nearby: [Int32], cameras: [Camera], samples: [Luminance?], isCancelled: () -> Bool = { false }) -> [SIMD3<Float>] {
        var shades = [SIMD3<Float>](repeating: SIMD3<Float>(repeating: 1), count: input.faceCount * 3)
        let graph = MeshViewTints.graph(faceCount: input.faceCount, slotSpan: cameras.count + 1, vertex: { Int(faceIndex(input, $0, $1)) }, slot: { face in
            valid[face] && slots[face] >= 0 && slots[face] < cameras.count ? slots[face] : nil
        })
        guard !graph.nodeVertex.isEmpty else { return shades }
        func sampled(_ point: SIMD3<Float>, _ slot: Int) -> SIMD3<Float>? {
            guard slot >= 0, slot < cameras.count, slot < samples.count, let sample = samples[slot] else { return nil }
            return colour(point, cameras[slot], sample)
        }
        let limit = log(maxGain)
        let width = nearby.count / max(1, input.faceCount)
        var ratios = [SIMD3<Float>?](repeating: nil, count: input.faceCount)
        for face in 0..<input.faceCount where graph.cornerNode[face * 3] >= 0 {
            if face % 1024 == 0, isCancelled() { return shades }
            let (a, b, c) = facePoints(input, world: world, face: face)
            let centre = (a + b + c) / 3
            let candidates = (0..<width).map { rank -> SIMD3<Float>? in
                let slot = Int(nearby[face * width + rank])
                return slot >= 0 ? sampled(centre, slot) : nil
            }
            ratios[face] = MeshViewTints.faceRatio(chosen: sampled(centre, slots[face]), candidates: candidates, limit: limit)
        }
        var own = [SIMD3<Float>?](repeating: nil, count: graph.nodeVertex.count)
        var level = [SIMD3<Float>?](repeating: nil, count: graph.nodeVertex.count)
        for node in graph.nodeVertex.indices {
            let point = world[graph.nodeVertex[node]]
            let slot = graph.nodeSlot[node]
            own[node] = sampled(point, slot)
            if slot < samples.count, let sample = samples[slot] {
                level[node] = boxColour(point, cameras[slot], sample, radius: MeshViewTints.levelRadius)
            }
        }
        let offsets = MeshViewTints.offsets(graph, faceRatio: ratios, own: own, level: level, limit: limit, isCancelled: isCancelled)
        guard offsets.count == graph.nodeVertex.count else { return shades }
        for corner in graph.cornerNode.indices where graph.cornerNode[corner] >= 0 {
            shades[corner] = exps(offsets[Int(graph.cornerNode[corner])])
        }
        return shades
    }

    static func softColour(_ point: SIMD3<Float>, _ camera: Camera, _ sample: Luminance) -> SIMD3<Float>? {
        boxColour(point, camera, sample, radius: seamSoftRadius)
    }

    static func boxColour(_ point: SIMD3<Float>, _ camera: Camera, _ sample: Luminance, radius: Int) -> SIMD3<Float>? {
        guard let pixel = project(point, camera) else { return nil }
        let x = min(Int(pixel.x * Float(sample.width) / camera.width), sample.width - 1)
        let y = min(Int(pixel.y * Float(sample.height) / camera.height), sample.height - 1)
        let rgb = sample.rgb.flatMap { $0.count == sample.width * sample.height * 3 ? $0 : nil }
        var sum = SIMD3<Float>(repeating: 0)
        var count: Float = 0
        for row in max(0, y - radius)...min(sample.height - 1, y + radius) {
            for column in max(0, x - radius)...min(sample.width - 1, x + radius) {
                let index = row * sample.width + column
                if let rgb {
                    sum += SIMD3<Float>(Float(rgb[index * 3]), Float(rgb[index * 3 + 1]), Float(rgb[index * 3 + 2]))
                } else {
                    sum += SIMD3<Float>(repeating: Float(sample.values[index]))
                }
                count += 1
            }
        }
        return sum / (count * 255)
    }

    private static func loadLuminance(_ url: URL) -> Luminance? {
        guard let image = thumbnail(url, size: gainSampleSize) else { return nil }
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var values = [UInt8](repeating: 0, count: width * height)
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            let r = pixels[index * 4], g = pixels[index * 4 + 1], b = pixels[index * 4 + 2]
            rgb[index * 3] = r
            rgb[index * 3 + 1] = g
            rgb[index * 3 + 2] = b
            values[index] = UInt8(min(255, (299 * Int(r) + 587 * Int(g) + 114 * Int(b)) / 1000))
        }
        return Luminance(width: width, height: height, values: values, rgb: rgb)
    }

    private static func applyGain(_ gain: Float, to image: CGImage, context: CIContext) -> CGImage {
        guard abs(gain - 1) > 0.02 else { return image }
        let value = CGFloat(gain)
        let input = CIImage(cgImage: image)
        let output = input.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: value, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: value, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: value, w: 0)
        ])
        return context.createCGImage(output, from: input.extent) ?? image
    }

    private static func forEachFace(_ input: PartInput, world: [SIMD3<Float>], _ body: (Int, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) -> Void) {
        guard input.faces.count >= input.faceCount * 12 else { return }
        for face in 0..<input.faceCount {
            let i0 = Int(faceIndex(input, face, 0))
            let i1 = Int(faceIndex(input, face, 1))
            let i2 = Int(faceIndex(input, face, 2))
            if i0 < world.count, i1 < world.count, i2 < world.count {
                body(face, world[i0], world[i1], world[i2])
            } else {
                body(face, invalidPoint, invalidPoint, invalidPoint)
            }
        }
    }

    private static func faceIndex(_ input: PartInput, _ face: Int, _ corner: Int) -> UInt32 {
        let offset = (face * 3 + corner) * 4
        return input.faces.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    static func rawClass(_ input: PartInput, _ face: Int) -> UInt8 {
        guard let classes = input.classes, face < classes.count else { return 0 }
        return classes[classes.startIndex + face]
    }

    private static func faceClass(_ input: PartInput, _ face: Int) -> UInt8 {
        guard let classes = input.classes, face < classes.count else { return 0 }
        let value = classes[classes.startIndex + face]
        return hiddenClasses.contains(value) ? value : 0
    }

    private static func localFloats(_ input: PartInput) -> [Float] {
        guard input.vertexCount > 0, input.vertices.count >= input.vertexCount * 12 else { return [] }
        var floats = [Float](repeating: 0, count: input.vertexCount * 3)
        _ = floats.withUnsafeMutableBytes { input.vertices.copyBytes(to: $0) }
        return floats
    }

    private static func worldVertices(_ input: PartInput) -> [SIMD3<Float>] {
        let floats = localFloats(input)
        var points: [SIMD3<Float>] = []
        points.reserveCapacity(input.vertexCount)
        for i in 0..<(floats.count / 3) {
            let world = input.transform * SIMD4<Float>(floats[i * 3], floats[i * 3 + 1], floats[i * 3 + 2], 1)
            points.append(SIMD3<Float>(world.x, world.y, world.z))
        }
        return points
    }

    private static func thumbnail(_ url: URL, size: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceCreateThumbnailWithTransform: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func loadImage(_ url: URL) -> CGImage? {
        thumbnail(url, size: textureSize)
    }

    private static func loadDepth(_ frame: MeshFrame) -> [UInt16]? {
        guard let url = frame.depthURL, frame.depthWidth > 0, frame.depthHeight > 0 else { return nil }
        let count = frame.depthWidth * frame.depthHeight
        guard let data = FileManager.default.contents(atPath: url.path), data.count >= count * 2 else { return nil }
        var values = [UInt16](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }

    private static func loadConfidence(_ frame: MeshFrame) -> [UInt8]? {
        guard let url = frame.confidenceURL else { return nil }
        return confidenceValues(FileManager.default.contents(atPath: url.path), count: frame.depthWidth * frame.depthHeight)
    }
}
