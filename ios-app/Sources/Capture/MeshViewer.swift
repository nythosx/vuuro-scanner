import SceneKit
import SwiftUI
import os
import UIKit

struct MeshViewer: View {
    let captureURL: URL

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var built: MeshSceneBuilder.Built?
    @State private var mode: Mode = .clay
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var frames: [MeshFrame] = []
    @State private var skippedFrames = 0
    @State private var walkOrder: [Int] = []
    @State private var poseResets: [LidarPoseReset] = []
    @State private var frameError: String?
    @State private var frameIndex: Int?
    @State private var orbitPose: simd_float4x4?
    @State private var showPhoto = false
    @State private var photo: UIImage?
    @State private var photoError: String?
    @State private var texturing = false
    @State private var textured = false
    @State private var textureNote: String?
    @State private var showFilledFloor = false
    @State private var showCeiling = false
    @State private var hasFilledFloor = false
    @State private var photoTextured = false
    @State private var photoNote: String?
    @State private var photoHeatHint: String?
    @State private var photoMonitor: MeshPhotoTexturer.Monitor?
    @State private var photoProgress: Double = 0
    @State private var photoStopping = false
    @State private var photoCooling: TimeInterval?
    @State private var photoRun: UUID?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var photoBuild: MeshPhotoTexturer.Output?
    @State private var photoStages: [MeshPhotoBuildLog.Stage] = []
    @State private var openedAt = Date()
    @State private var sending = false
    @State private var sendingTest = false
    @State private var sendProgress: Double = 0
    @State private var sendNote: String?
    @State private var sendError: String?
    @State private var usableCache: PoseResetRealigner.Outcome?
    @State private var sentModelURL: URL?
    @State private var orbitCamera = DollhouseCamera()
    @State private var wallHider = FacingWallHider()
    @State private var walk = MeshWalkController()
    @State private var walking = false
    @State private var ceilingBeforeWalk = false
    @State private var walkFullScreen = false
    @State private var maskBeforeWalk: UIInterfaceOrientationMask?
    @State private var fillingHoles = false
    @State private var fillProgress: Double = 0
    @State private var holeFillNote: String?
    @State private var waitingFor: String?
    @State private var photoDetails: String?
    @State private var textureDetails: String?
    @State private var showDetails = false
    @State private var photoReleasedNote: String?
    @State private var screenBefore: String?
    @AppStorage(MeshViewer.hintSeenKey) private var hintSeen = false

    enum Mode: String, CaseIterable, Identifiable {
        case clay = "Clay"
        case wireframe = "Mesh"
        case classes = "Classes"
        case texture = "Texture"
        case photo = "Photo"
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            if let built {
                MeshSceneView(
                    scene: built.scene,
                    cameraNode: built.cameraNode,
                    boundsMin: built.boundsMin,
                    boundsMax: built.boundsMax,
                    background: mode == .wireframe ? .black : UIColor(white: 0.93, alpha: 1),
                    interactive: frameIndex == nil && !walking,
                    camera: orbitCamera,
                    wallHider: wallHider,
                    walk: walk
                )
                .ignoresSafeArea(edges: walkFullScreen ? .all : .bottom)
                .overlay(alignment: .topTrailing) {
                    if frameIndex == nil, !isLoading, !walking {
                        Button {
                            orbitCamera.fitAll()
                        } label: {
                            Label("Reset view", systemImage: "arrow.counterclockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.top, hasFilledFloor ? 92 : 52)
                        .accessibilityIdentifier("meshViewer.resetView")
                    }
                }
                .overlay(alignment: .bottom) {
                    if !hintSeen, frameIndex == nil, !isLoading, !walking {
                        firstHint
                    }
                }
            } else {
                Color(white: 0.93).ignoresSafeArea(edges: .bottom)
            }
            if frameIndex != nil, showPhoto {
                photoLayer
            }
            if walking, walkFullScreen {
                walkChrome
            }
            if fillingHoles {
                ProgressView(value: fillProgress) {
                    Text("Filling holes in the mesh from the LiDAR depth")
                } currentValueLabel: {
                    Text("\(Int((fillProgress * 100).rounded()))%")
                        .monospacedDigit()
                }
                .frame(width: 260)
                .accessibilityIdentifier("meshViewer.holeFillProgress")
            } else if let waitingFor {
                ProgressView("Waiting for \(waitingFor) to finish")
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("meshViewer.waitingForBuild")
            } else if isLoading {
                ProgressView("Loading mesh")
            } else if texturing {
                VStack(spacing: 12) {
                    if photoMonitor != nil {
                        ProgressView(value: photoProgress) {
                            Text(photoStopping ? "Stopping the photo texture" : photoCooling != nil ? "Letting the phone cool down. Please wait…" : "Building the photo texture from the keyframe photos")
                        } currentValueLabel: {
                            Text("\(Int((photoProgress * 100).rounded()))%")
                                .monospacedDigit()
                        }
                        .frame(width: 260)
                        .accessibilityIdentifier("meshViewer.photoProgress")
                        if let photoCooling, !photoStopping {
                            Text(Self.coolingText(photoCooling))
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                                .frame(width: 260)
                                .accessibilityIdentifier("meshViewer.photoCooling")
                        } else if let photoHeatHint {
                            Text(photoHeatHint)
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                                .frame(width: 260)
                                .accessibilityIdentifier("meshViewer.photoHeatHint")
                        }
                        Button(photoCooling != nil ? "Back" : "Cancel") { cancelPhotoTexture() }
                            .disabled(photoStopping)
                            .accessibilityIdentifier("meshViewer.cancelPhoto")
                    } else {
                        ProgressView("Coloring the mesh from the photos")
                    }
                }
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if exporting {
                ProgressView("Saving the 3D model")
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if sending {
                ProgressView(value: sendProgress) {
                    Text(sendingTest ? "Sending the test render. The web tour is not changed." : "Sending the Photo model to the web tour")
                } currentValueLabel: {
                    Text("\(Int((sendProgress * 100).rounded()))%")
                        .monospacedDigit()
                }
                .frame(width: 260)
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("meshViewer.sendProgress")
            } else if let loadError {
                messageCard(loadError)
            }
        }
        .safeAreaInset(edge: .top) {
            if !walkFullScreen {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(isLoading || texturing || frameIndex != nil)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(white: 0.11))
                .environment(\.colorScheme, .dark)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 0) {
                        Toggle("Show ceiling", isOn: $showCeiling)
                            .font(.system(size: 15))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(Color(white: 0.11))
                            .accessibilityIdentifier("meshViewer.showCeiling")
                        if hasFilledFloor {
                            Toggle("Show floor filled where the camera did not see", isOn: $showFilledFloor)
                                .font(.system(size: 15))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .background(Color(white: 0.11))
                        }
                    }
                    .environment(\.colorScheme, .dark)
                    .offset(y: hasFilledFloor ? 80 : 40)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if built != nil, !walkFullScreen {
                pathControls
            }
        }
        .toolbar(walkFullScreen ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(walkFullScreen)
        .navigationTitle((built?.triangles ?? 0) > 0 ? "\(LiDARProofView.count(built?.triangles ?? 0)) triangles" : "3D mesh")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    shareModel()
                } label: {
                    Label("Share 3D model", systemImage: "square.and.arrow.up")
                }
                .disabled(built == nil || texturing || exporting)
                .accessibilityIdentifier("meshViewer.share")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    sendToWebTour()
                } label: {
                    Label("Send to web tour", systemImage: "globe")
                }
                .disabled(built == nil || texturing || exporting || sending)
                .accessibilityIdentifier("meshViewer.sendToWeb")
            }
            if !BuildChannel.isStore {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        sendToWebTour(asTest: true)
                    } label: {
                        Label("Send as test render", systemImage: "square.split.2x1")
                    }
                    .disabled(built == nil || texturing || exporting || sending)
                    .accessibilityIdentifier("meshViewer.sendTestRender")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showDetails = true
                } label: {
                    Label("About this 3D view", systemImage: "info.circle")
                }
                .disabled(!hasDetails)
                .accessibilityIdentifier("meshViewer.detailsButton")
            }
        }
        .sheet(isPresented: $showDetails) {
            detailsSheet
        }
        .task(id: hintSeen) {
            guard !hintSeen else { return }
            do {
                try await Task.sleep(nanoseconds: Self.hintSeconds * 1_000_000_000)
            } catch {
                return
            }
            hintSeen = true
        }
        .onChange(of: mode) { old, new in
            if old == .photo, new != .photo {
                releasePhoto()
            }
            if new == .photo {
                photoReleasedNote = nil
            }
            applyMode()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, mode == .photo, !sending, photoTextured || photoBuild != nil || texturing else { return }
            releasePhoto()
            mode = .clay
            photoReleasedNote = Self.photoReleasedText
            DiagnosticsLog.shared.record("Photo model closed when the app went to the background, to free memory", category: .state)
        }
        .onChange(of: showFilledFloor) { _, _ in
            applyMode()
        }
        .onChange(of: showCeiling) { _, _ in
            applyMode()
        }
        .onChange(of: frameIndex) { _, _ in
            moveCamera()
        }
        .task(id: mode) {
            CrashWatch.shared.screen("3D mesh, \(mode.rawValue)")
            if mode == .texture { await colorize() }
            if mode == .photo { await photoTexture() }
        }
        .task(id: photoKey) {
            await loadPhoto()
        }
        .task {
            await load()
        }
        .onAppear {
            if screenBefore == nil {
                screenBefore = MeshViewer.screenToRestore(CrashWatch.shared.currentScreen)
            }
        }
        .onDisappear {
            if walking {
                walk.end()
                walking = false
                walkFullScreen = false
                restoreOrientation()
            }
            if let screenBefore {
                CrashWatch.shared.screen(screenBefore)
            }
        }
    }

    private var walkChrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    leaveWalk()
                } label: {
                    Label("Exit walk", systemImage: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("meshViewer.walkExit")
                Spacer()
                Button {
                    setWalkFullScreen(false)
                } label: {
                    Label("Minimize", systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("meshViewer.walkMinimize")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
            Text(Self.walkHint)
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .allowsHitTesting(false)
        }
    }

    nonisolated static func screenToRestore(_ current: String) -> String? {
        current.hasPrefix("3D mesh") ? nil : current
    }

    private var photoKey: String {
        guard showPhoto, let frameIndex else { return "" }
        return "\(frameIndex)"
    }

    private var photoLayer: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let photo {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else if let photoError {
                    messageCard(photoError)
                } else {
                    ProgressView()
                        .tint(.white)
                }
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    nonisolated static func coolingText(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        let time = String(format: "%d:%02d", whole / 60, whole % 60)
        return String(format: vuuroLocalized("The phone got too hot, so the Photo model is paused until it cools down and then goes on by itself. Waiting %@. Tap Back to stop."), time)
    }

    nonisolated static func photoHeatHint(_ state: ProcessInfo.ThermalState, load: MeshPhotoLoad = .full) -> String {
        if load == .light {
            return vuuroLocalized("The phone is hot, so the Photo model uses fewer photos to go easy on it. Open it again when the phone is cool for the sharpest result.")
        }
        switch state {
        case .fair, .serious, .critical:
            return vuuroLocalized("The phone is already warm. The Photo model builds more slowly to go easy on it, but it still warms the phone, so let it cool for a few minutes before you scan again.")
        case .nominal:
            return vuuroLocalized("Building the Photo model works the phone hard and warms it up. Let it cool for a few minutes before you scan again.")
        @unknown default:
            return vuuroLocalized("Building the Photo model works the phone hard and warms it up. Let it cool for a few minutes before you scan again.")
        }
    }

    static let startViewNote = "Send to web tour opens the web 3D scan from the view you see now."
    static let orbitHint = "Drag to turn, pinch to zoom, two fingers to move. Double tap a spot to go closer, or empty space to reset."

    private var statusText: String? {
        if let sendError { return sendError }
        if let exportError { return exportError }
        if mode == .photo, let photoNote { return photoNote }
        if mode == .texture, let textureNote { return textureNote }
        if let frameError { return frameError }
        if let photoReleasedNote { return photoReleasedNote }
        return sendNote
    }

    private var hasDetails: Bool {
        holeFillNote != nil || photoDetails != nil || textureDetails != nil || skippedFrames > 0 || built != nil
    }

    @ViewBuilder
    private var pathControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if frameIndex == nil, let statusText {
                let parts = MeshViewerStatus.split(statusText)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: parts.later ? "clock" : "info.circle")
                        .foregroundStyle(VuuroColor.accent)
                        .font(.system(size: 17, weight: .semibold))
                    VStack(alignment: .leading, spacing: 2) {
                        if let title = parts.title {
                            Text(title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        Text(parts.body)
                            .font(.system(size: 14))
                            .foregroundStyle(Color(white: 0.84))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("meshViewer.status")
            }
            if let sentModelURL, frameIndex == nil {
                Link(destination: sentModelURL) {
                    Label("Open the 3D scan in the web tour", systemImage: "safari")
                        .font(.system(size: 15, weight: .semibold))
                }
                .accessibilityIdentifier("meshViewer.openWebModel")
            }
            if let frameIndex, !frames.isEmpty, !walkOrder.isEmpty {
                let position = CaptureWalkFrames.position(of: frameIndex, in: walkOrder)
                Text("Frame \(position + 1) of \(walkOrder.count)")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 12) {
                    Button {
                        leavePath()
                    } label: {
                        Label("Back", systemImage: "arrow.left")
                    }
                    Slider(
                        value: Binding(
                            get: { Double(position) },
                            set: { self.frameIndex = walkOrder[min(max(Int($0.rounded()), 0), walkOrder.count - 1)] }
                        ),
                        in: 0...Double(max(walkOrder.count - 1, 1)),
                        step: 1
                    )
                    .disabled(walkOrder.count < 2)
                    Button {
                        self.frameIndex = walkOrder[max(position - 1, 0)]
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(position == 0)
                    Button {
                        self.frameIndex = walkOrder[min(position + 1, walkOrder.count - 1)]
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(position >= walkOrder.count - 1)
                }
                Toggle("Show the photo of this frame", isOn: $showPhoto)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
            } else if walking {
                Text(Self.walkHint)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("meshViewer.walkHint")
                Button {
                    setWalkFullScreen(true)
                } label: {
                    Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("meshViewer.walkFullScreen")
                Button {
                    leaveWalk()
                } label: {
                    Label("Back to the overview", systemImage: "arrow.left")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("meshViewer.leaveWalk")
            } else {
                Button {
                    enterWalk()
                } label: {
                    Label("Walk inside", systemImage: "figure.walk.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isLoading || texturing || sending || sendingTest || exporting)
                .accessibilityIdentifier("meshViewer.enterWalk")
                if !walkOrder.isEmpty {
                    Button {
                        enterPath()
                    } label: {
                        Label("Walk the capture path (\(walkOrder.count) frames)", systemImage: "figure.walk")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(white: 0.11))
        .overlay(alignment: .top) {
            Rectangle().fill(Color(white: 0.22)).frame(height: 1)
        }
        .environment(\.colorScheme, .dark)
    }

    private var detailsSheet: some View {
        NavigationStack {
            List {
                if let holeFillNote {
                    Section("Mesh") {
                        Text(holeFillNote)
                    }
                }
                if mode == .photo, let photoDetails {
                    Section("Photo") {
                        Text(photoDetails)
                        if let built = photoBuild, built.holeFix != PhotoHoleFixSettings.current {
                            Text(vuuroLocalized("The hole fix setting changed. Close the Photo view and open it again to apply it."))
                                .foregroundStyle(VuuroColor.textSecondary)
                                .accessibilityIdentifier("meshViewer.holeFixChanged")
                        }
                    }
                }
                if mode == .texture, let textureDetails {
                    Section("Texture") {
                        Text(textureDetails)
                    }
                }
                if skippedFrames > 0 || walkOrder.count < frames.count {
                    Section("Frames") {
                        if skippedFrames > 0 {
                            Text("\(skippedFrames) frames could not be read")
                        }
                        if walkOrder.count < frames.count {
                            Text("\(frames.count - walkOrder.count) blurry frames skipped in the walk")
                        }
                    }
                }
                Section("How to move") {
                    Text(Self.orbitHint)
                    if photoBuild != nil {
                        Text(Self.startViewNote)
                    }
                }
            }
            .font(.system(size: 15))
            .navigationTitle("About this 3D view")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showDetails = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("meshViewer.details")
    }

    private var firstHint: some View {
        Text(Self.firstHintText)
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(white: 0.11, opacity: 0.82), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
            .onTapGesture { hintSeen = true }
            .accessibilityIdentifier("meshViewer.orbitHint")
    }

    static let firstHintText = "Drag to turn, pinch to zoom, two fingers to move."
    static let hintSeenKey = "meshViewerHintSeen"
    static let hintSeconds: UInt64 = 6

    private func usableFrames(_ built: MeshSceneBuilder.Built) async -> PoseResetRealigner.Outcome {
        if let usableCache { return usableCache }
        let frameList = frames
        let resets = poseResets
        guard !resets.isEmpty else {
            let plain = LidarPoseReset.usable(frameList, resets: resets)
            return PoseResetRealigner.Outcome(frames: plain.frames, dropped: plain.dropped, realigned: 0)
        }
        let inputs = built.parts.map {
            MeshPhotoTexturer.PartInput(vertices: $0.vertices, vertexCount: $0.vertexCount, faces: $0.faces, faceCount: $0.faceCount, classes: $0.classes, transform: $0.transform)
        }
        let outcome = await Task.detached(priority: .userInitiated) {
            PoseResetRealigner.realign(frames: frameList, resets: resets, meshPoints: PoseResetRealigner.meshPoints(inputs))
        }.value
        if outcome.realigned > 0 {
            DiagnosticsLog.shared.record("Position reset: \(outcome.realigned) frames lined up with the mesh again, \(outcome.dropped) still left out", category: .state)
        }
        usableCache = outcome
        return outcome
    }

    private func messageCard(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding()
    }

    static let walkHint = "Tap the floor to walk there. Tap a wall to walk up to it. Drag to look around and pinch to zoom."

    private func enterWalk() {
        guard let built, frameIndex == nil, !walking else { return }
        orbitPose = built.cameraNode.simdTransform
        ceilingBeforeWalk = showCeiling
        walking = true
        showCeiling = true
        applyMode()
        let loaded = DepthMeshFusion.loadBoxes(captureURL: captureURL)
        if loaded.unreadable {
            DiagnosticsLog.shared.record("Mesh viewer: the RoomPlan layout of this capture could not be read, so the walk uses the mesh only", category: .error)
        }
        if !built.layoutTrusted {
            DiagnosticsLog.shared.record("Mesh viewer: the RoomPlan layout could not be lined up with the mesh, so the walk uses the mesh only", category: .state)
        }
        let plan = built.layoutTrusted ? MeshWalkPlan(boxes: loaded.boxes) : MeshWalkPlan()
        let center = SIMD3<Float>(Float(built.center.x), Float(built.center.y), Float(built.center.z))
        guard walk.begin(plan: plan, orbitTarget: orbitCamera.currentPose.target, center: center, boundsMin: built.boundsMin, boundsMax: built.boundsMax) else {
            walking = false
            showCeiling = ceilingBeforeWalk
            applyMode()
            DiagnosticsLog.shared.record("Mesh viewer: walk inside did not start because the 3D view was not ready", category: .error)
            return
        }
        CrashWatch.shared.screen("3D mesh, walk inside")
        DiagnosticsLog.shared.record("Mesh viewer: walk inside started on the \(plan.isEmpty ? "mesh, no RoomPlan layout" : "RoomPlan layout, \(plan.floors.count) floors and \(plan.walls.count) wall pieces")", category: .state)
        setWalkFullScreen(true)
    }

    private func setWalkFullScreen(_ full: Bool) {
        guard walking, walkFullScreen != full else { return }
        walkFullScreen = full
        if full {
            if maskBeforeWalk == nil {
                maskBeforeWalk = OrientationLock.mask
            }
            OrientationLock.set(.allButUpsideDown)
        } else {
            restoreOrientation()
        }
    }

    private func restoreOrientation() {
        guard let mask = maskBeforeWalk else { return }
        maskBeforeWalk = nil
        OrientationLock.set(mask)
    }

    private func leaveWalk() {
        guard let built, walking else { return }
        walk.end()
        walking = false
        walkFullScreen = false
        restoreOrientation()
        showCeiling = ceilingBeforeWalk
        if let orbitPose {
            built.cameraNode.simdTransform = orbitPose
        }
        built.cameraNode.camera?.fieldOfView = MeshSceneBuilder.orbitFieldOfView
        CrashWatch.shared.screen("3D mesh, \(mode.rawValue)")
        applyMode()
    }

    private func enterPath() {
        guard let built, !walking, !frames.isEmpty, let first = walkOrder.first else { return }
        orbitPose = built.cameraNode.simdTransform
        showCeiling = true
        showPhoto = true
        frameIndex = first
        CrashWatch.shared.screen("3D mesh, walk the capture path")
        applyMode()
        moveCamera()
    }

    private func leavePath() {
        guard let built else { return }
        frameIndex = nil
        showPhoto = false
        showCeiling = false
        if let orbitPose {
            built.cameraNode.simdTransform = orbitPose
        }
        built.cameraNode.camera?.fieldOfView = MeshSceneBuilder.orbitFieldOfView
        CrashWatch.shared.screen("3D mesh, \(mode.rawValue)")
        applyMode()
    }

    private func applyMode() {
        guard let built else { return }
        MeshSceneBuilder.apply(mode, showCeiling: showCeiling, showFilledFloor: showFilledFloor, parts: built.parts)
        wallHider.setEnabled(mode == .photo && built.parts.contains { $0.photo != nil })
        wallHider.setShowsAll(walking)
        wallHider.update(camera: built.cameraNode.simdWorldPosition)
    }

    static let modeMinimumMemoryBytes = HeavyBuildGuard.minimumMemoryBytes

    static let textureLowMemoryNote = "3D builds later. Texture did not start now. Close the mesh and open it again."
    static let photoViewName = "View 3D mesh (Photo)"
    static let textureName = "View 3D mesh (Texture)"
    static let sendName = "Send to web tour"
    static let sentForComputerNote = "3D builds later. The phone is busy with the 3D view, so the capture is being sent for a build on a computer. The status bar shows when it is sent."
    static let freedForSendNote = "The Photo view was closed to free memory. Sending the 3D model now."
    static let freeMemoryPollNanoseconds: UInt64 = 250_000_000
    static let freeMemoryPolls = 12
    static let computerModelKeptCode = "computer_model_kept"
    static let alreadySendingNote = "3D builds later. This capture is already being sent. The status bar shows when it is sent."
    static let holeFillName = "View 3D mesh"
    static let photoReleasedText = "The Photo view was closed when the app went to the background, to free memory. Tap Photo to build it again."

    private func freeColors() {
        guard let built, textured else { return }
        for part in built.parts {
            part.textured = nil
        }
        textured = false
        textureDetails = nil
    }

    private func releasePhoto() {
        photoMonitor?.cancel()
        guard let built, photoTextured || photoBuild != nil else { return }
        for part in built.parts {
            part.photo = nil
            part.ceilingNode?.removeFromParentNode()
            part.ceilingNode = nil
        }
        wallHider.clear()
        photoTextured = false
        photoBuild = nil
        photoNote = nil
        photoDetails = nil
    }

    private func waitForLock(_ name: String) async -> UUID? {
        do {
            let id = try await HeavyBuildLock.shared.acquire(name) { holder in
                waitingFor = holder
            }
            waitingFor = nil
            return id
        } catch {
            waitingFor = nil
            return nil
        }
    }

    static func lowMemoryForMode(available: Int) -> Bool {
        available > 0 && available < modeMinimumMemoryBytes
    }

    private func colorize() async {
        guard let built, !textured, !texturing else { return }
        guard !frames.isEmpty else {
            textureNote = "This capture has no frame photos to color the mesh with."
            return
        }
        if CaptureActivity.isRunning {
            textureNote = HeavyBuildGuard.captureRunning(step: "Texture")
            DiagnosticsLog.shared.record("Texture not built: a capture is running", category: .state)
            return
        }
        guard let lockId = await waitForLock(Self.textureName) else { return }
        defer { HeavyBuildLock.shared.release(lockId) }
        if case .hot? = HeavyBuildGuard.current() {
            textureNote = HeavyBuildGuard.refusal(.hot, step: "Texture")
            DiagnosticsLog.shared.record("Texture not built: the phone is hot", category: .state)
            return
        }
        if Self.lowMemoryForMode(available: Int(os_proc_available_memory())) {
            textureNote = Self.textureLowMemoryNote
            DiagnosticsLog.shared.record("Texture not built: the phone is low on memory", category: .error)
            return
        }
        texturing = true
        CrashWatch.shared.beginStep("Texture")
        defer { CrashWatch.shared.endStep("Texture") }
        let inputs = built.parts.map { MeshTexturer.PartInput(vertices: $0.vertices, vertexCount: $0.vertexCount, transform: $0.transform) }
        let usable = await usableFrames(built)
        let frameList = usable.frames
        let work = Task.detached(priority: .userInitiated) {
            MeshTexturer.colorize(parts: inputs, frames: frameList)
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        texturing = false
        switch result {
        case .success(let output):
            for (part, colors) in zip(built.parts, output.colors) where colors.count == part.vertexCount * 12 {
                part.textured = MeshSceneBuilder.texturedGeometry(plain: part.plain, colors: colors, vertexCount: part.vertexCount)
            }
            textured = true
            let percent = output.totalVertices > 0 ? output.coloredVertices * 100 / output.totalVertices : 0
            var note = "Colored from \(Self.photos(output.framesUsed)), \(percent)% of the mesh seen in a photo"
            if usable.realigned > 0 {
                note += ", \(Self.photos(usable.realigned)) from before a position reset lined up with the mesh again and used"
            }
            if usable.dropped > 0 {
                note += ", \(Self.photos(usable.dropped)) left out because the phone lost its position"
                if LidarPoseReset.mostlyLeftOut(dropped: usable.dropped, total: frames.count) { note += ". " + LidarPoseReset.mostlyLeftOutText }
                DiagnosticsLog.shared.record("Texture: \(usable.dropped) frames left out because the phone lost its position", category: .state)
            }
            if output.framesFailed > 0 {
                note += ", \(Self.photos(output.framesFailed)) could not be opened"
            }
            textureDetails = note
            textureNote = nil
            applyMode()
        case .failure(let error):
            if error is CancellationError { return }
            textureNote = "Could not color the mesh: \(error.localizedDescription)"
        }
    }

    private func photoTexture() async {
        guard let built, !photoTextured, !texturing else { return }
        guard !frames.isEmpty else {
            photoNote = "This capture has no frame photos for a photo texture."
            return
        }
        guard let lockId = await waitForLock(Self.photoViewName) else { return }
        defer { HeavyBuildLock.shared.release(lockId) }
        guard mode == .photo, !photoTextured else { return }
        if CaptureActivity.isRunning {
            photoNote = HeavyBuildGuard.captureRunning(step: "The Photo model")
            DiagnosticsLog.shared.record("Photo texture not started: a capture is running", category: .state)
            return
        }
        let thermal = ProcessInfo.processInfo.thermalState
        let load = MeshPhotoLoad.forHeat(thermal)
        if let block = MeshPhotoLoad.blocks(HeavyBuildGuard.current(), thermal: thermal) {
            photoNote = HeavyBuildGuard.refusal(block, step: "The Photo model")
            DiagnosticsLog.shared.record("Photo texture not started: \(block.text)", category: .error)
            return
        }
        photoHeatHint = Self.photoHeatHint(thermal, load: load)
        DiagnosticsLog.shared.record("Photo model started, thermal state \(thermal.rawValue), \(load.name) build with up to \(load.photos) photos, heat note shown", category: .state)
        texturing = true
        let run = UUID()
        photoRun = run
        CrashWatch.shared.beginStep("Photo model")
        defer { CrashWatch.shared.endStep("Photo model") }
        let monitor = MeshPhotoTexturer.Monitor()
        photoMonitor = monitor
        photoProgress = 0
        photoStopping = false
        let started = Date()
        let inputs = built.parts.map {
            MeshPhotoTexturer.PartInput(vertices: $0.vertices, vertexCount: $0.vertexCount, faces: $0.faces, faceCount: $0.faceCount, classes: $0.classes, transform: $0.transform)
        }
        let usable = await usableFrames(built)
        let frameList = usable.frames
        let work = Task.detached(priority: .userInitiated) {
            MeshPhotoTexturer.texture(parts: inputs, frames: frameList, monitor: monitor, load: load)
        }
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                if photoRun == run {
                    photoProgress = monitor.fraction
                    photoCooling = monitor.coolingFor
                }
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                } catch {
                    return
                }
            }
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            monitor.cancel()
            work.cancel()
        }
        poll.cancel()
        guard photoRun == run else {
            DiagnosticsLog.shared.record("Photo model finished stopping in the background after Back was tapped", category: .state)
            logPhotoBuild(.cancelled, started: started, monitor: monitor, stages: monitor.stages, triangles: built.triangles, photosUsed: 0)
            return
        }
        photoRun = nil
        texturing = false
        photoMonitor = nil
        photoStopping = false
        photoCooling = nil
        switch result {
        case .success(let output):
            guard !Task.isCancelled, mode == .photo else {
                logPhotoBuild(.cancelled, started: started, monitor: monitor, stages: monitor.stages, triangles: built.triangles, photosUsed: 0)
                return
            }
            let sceneStarted = Date()
            if usable.dropped > 0 {
                DiagnosticsLog.shared.record("Photo texture: \(usable.dropped) frames left out because the phone lost its position", category: .state)
            }
            var cache: [Int: SCNMaterial] = [:]
            let slabs = FacingWallHide.slabs(from: DepthMeshFusion.loadBoxes(captureURL: captureURL).boxes)
            let glbParts = zip(built.parts, output.parts).map { LidarModelGlb.Part(output: $1, transform: $0.transform) }
            let ceilingLevels = LidarModelGlb.ceilingLevels(glbParts)
            var hidden: [(slabs: [FacingWallHide.Slab], node: SCNNode)] = []
            for (part, partOutput) in zip(built.parts, output.parts) where partOutput.vertexCount > 0 {
                let photo = MeshSceneBuilder.photoGeometry(partOutput, transform: part.transform, slabs: slabs, ceiling: ceilingLevels) { group in
                    let key = (group.slot + 1) * 256 + Int(group.classId)
                    if let cached = cache[key] { return cached }
                    let image: CGImage? = output.images.indices.contains(group.slot) ? output.images[group.slot] : nil
                    let material = MeshSceneBuilder.photoMaterial(classId: group.classId, image: image, whiteBase: group.colourFill)
                    cache[key] = material
                    return material
                }
                part.photo = photo.main
                part.ceilingNode?.removeFromParentNode()
                part.ceilingNode = nil
                if let ceilingGeometry = photo.ceiling {
                    let ceilingNode = SCNNode(geometry: ceilingGeometry)
                    ceilingNode.isHidden = !showCeiling
                    part.node.addChildNode(ceilingNode)
                    part.ceilingNode = ceilingNode
                }
                for wall in photo.walls {
                    let node = SCNNode(geometry: wall.geometry)
                    node.isHidden = true
                    part.node.addChildNode(node)
                    hidden.append((wall.slabs.compactMap { slabs.indices.contains($0) ? slabs[$0] : nil }, node))
                }
            }
            wallHider.set(hidden)
            photoTextured = true
            photoBuild = output
            let seconds = Int(Date().timeIntervalSince(started).rounded())
            photoDetails = Self.photoTextureNote(output, seconds: seconds, dropped: usable.dropped, total: frames.count, realigned: usable.realigned) + " " + Self.holeFixText(output)
            photoNote = nil
            applyMode()
            let stages = monitor.stages + [MeshPhotoBuildLog.Stage(name: "3D scene", seconds: Date().timeIntervalSince(sceneStarted))]
            photoStages = stages
            logPhotoBuild(.done, started: started, monitor: monitor, stages: stages, triangles: output.totalFaces, photosUsed: output.photosUsed, counts: output)
            DiagnosticsLog.shared.record("Photo texture: " + Self.photoCountsText(output), category: .state)
        case .failure(let error):
            if error is CancellationError {
                logPhotoBuild(.cancelled, started: started, monitor: monitor, stages: monitor.stages, triangles: built.triangles, photosUsed: 0)
                return
            }
            photoNote = "Could not build the photo texture: \(error.localizedDescription)"
            logPhotoBuild(.failed, started: started, monitor: monitor, stages: monitor.stages, triangles: built.triangles, photosUsed: 0)
        }
    }

    static func photos(_ count: Int, kind: String = "") -> String {
        "\(count) \(kind.isEmpty ? "" : kind + " ")\(count == 1 ? "photo" : "photos")"
    }

    static func photoTextureNote(_ output: MeshPhotoTexturer.Output, seconds: Int, dropped: Int, total: Int, realigned: Int = 0) -> String {
        let percent = output.totalFaces > 0 ? output.facesInPhoto * 100 / output.totalFaces : 0
        let filledPercent = output.totalFaces > 0 ? output.facesFilled * 100 / output.totalFaces : 0
        var note = "Photo texture from \(photos(output.photosInTexture, kind: "keyframe")) at \(output.photoLongSide > 0 ? output.photoLongSide : MeshPhotoTexturer.textureSize) px with brightness and colour evened out at the seams, \(percent)% of the mesh"
        if output.facesFilled > 0 {
            note += ", \(filledPercent < 1 ? "under 1" : String(filledPercent))% more filled in from a nearby photo whose depth sees the spot"
        }
        note += ", built in \(seconds) s. \(photoCountsText(output))."
        if output.facesInPhoto + output.facesFilled < output.totalFaces {
            note += " Grey parts are not in any photo."
        }
        if output.photosNudged > 0 {
            note += " \(photos(output.photosNudged)) moved a little to sit on the mesh where the phone position had drifted."
        }
        if realigned > 0 {
            note += " \(photos(realigned)) from before a position reset lined up with the mesh again and \(realigned == 1 ? "is" : "are") among the lined up photos."
        }
        if dropped > 0 {
            note += " \(photos(dropped)) \(dropped == 1 ? "was" : "were") left out because the phone lost its position."
        }
        if LidarPoseReset.mostlyLeftOut(dropped: dropped, total: total) {
            note += " " + LidarPoseReset.mostlyLeftOutText
        }
        if output.photosUnreadable > 0 {
            note += " \(photos(output.photosUnreadable)) could not be opened, so \(output.photosUnreadable == 1 ? "its" : "their") parts are grey too."
        }
        return note
    }

    static func holeFixText(_ output: MeshPhotoTexturer.Output) -> String {
        var text = "Hole fix \(output.holeFix.title): \(output.facesLoose) spots took a neighbour photo"
        if output.holeFix.removesSlivers {
            text += ", \(output.facesThin) thin strips left out"
        }
        if output.holeFix.fillsColour {
            text += ", \(output.facesColoured) spots got a colour"
        }
        return text + "."
    }

    static func photoCountsText(_ output: MeshPhotoTexturer.Output) -> String {
        MeshPhotoBuildLog.countsText(linedUp: output.photosLinedUp, checked: output.photosChecked, chosen: output.photosUsed, limit: output.photoLimit, inTexture: output.photosInTexture)
    }

    private func logPhotoBuild(_ outcome: MeshPhotoBuildLog.Outcome, started: Date, monitor: MeshPhotoTexturer.Monitor, stages: [MeshPhotoBuildLog.Stage], triangles: Int, photosUsed: Int, counts: MeshPhotoTexturer.Output? = nil) {
        let entry = MeshPhotoBuildLog.Entry(
            finishedAt: Date(),
            seconds: Date().timeIntervalSince(started),
            outcome: outcome,
            percentDone: Int((monitor.fraction * 100).rounded()),
            debugBuild: MeshPhotoBuildLog.isDebugBuild,
            triangles: triangles,
            photosUsed: photosUsed,
            stages: stages,
            photosLinedUp: counts?.photosLinedUp,
            photosChecked: counts?.photosChecked,
            photoLimit: counts?.photoLimit,
            photosInTexture: counts?.photosInTexture
        )
        if case .failure(let error) = MeshPhotoBuildLog.save(entry, capture: captureURL) {
            DiagnosticsLog.shared.record("Photo texture build time not saved: \(error.localizedDescription)", category: .error)
        }
    }

    private func cancelPhotoTexture() {
        photoMonitor?.cancel()
        DiagnosticsLog.shared.record("Photo model: Back tapped, the viewer is free again while the build stops in the background", category: .state)
        photoRun = nil
        texturing = false
        photoMonitor = nil
        photoStopping = false
        photoCooling = nil
        mode = .clay
    }

    private func shareModel() {
        guard let built, !exporting else { return }
        exporting = true
        exportError = nil
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vuuro-lidar-\(captureURL.lastPathComponent)-\(mode.rawValue.lowercased()).usdz")
        Task { @MainActor in
            await Task.yield()
            defer { exporting = false }
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            } catch {
                exportError = "Could not replace the old 3D model file: \(error.localizedDescription)"
                DiagnosticsLog.shared.record("Mesh viewer: \(exportError ?? "")", category: .error)
                return
            }
            guard built.scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
                exportError = "The 3D model could not be saved as USDZ."
                DiagnosticsLog.shared.record("Mesh viewer: \(exportError ?? "")", category: .error)
                return
            }
            if !ShareSheetPresenter.present(items: [url], failureToast: false) {
                exportError = "The share sheet could not open."
            }
        }
    }

    static func sentNote(bytes: Int, triangles: Int, photos: Int) -> String {
        let megabytes = Double(bytes) / 1_048_576
        return "Sent to the web tour: \(String(format: "%.1f", megabytes)) MB, \(LiDARProofView.count(triangles)) triangles, \(Self.photos(photos)). Open the tour link and tap 3D scan."
    }

    static func testRenderNote(bytes: Int) -> String {
        "Sent as a test render: \(String(format: "%.1f", Double(bytes) / 1_048_576)) MB. The web tour is not changed. Compare it on the admin page under Test renders."
    }

    private func sendToWebTour(asTest: Bool = false) {
        guard let built, !sending else { return }
        sendNote = nil
        sendError = nil
        sentModelURL = nil
        guard let output = photoBuild else {
            sendError = asTest ? "Open Photo first. The test render is the Photo model built by this app." : "Open Photo first and send from there. The web tour gets the Photo model."
            DiagnosticsLog.shared.record("Mesh viewer: \(sendError ?? "")", category: .error)
            return
        }
        let sessionId: String
        do {
            guard let linked = try LidarCaptureLibrary.manifest(at: captureURL).sessionId else {
                sendError = "This LiDAR capture is not linked to a saved scan, so there is no web tour to send it to."
                DiagnosticsLog.shared.record("Mesh viewer: \(sendError ?? "")", category: .error)
                return
            }
            sessionId = linked
        } catch {
            sendError = "Could not read this capture: \(error.localizedDescription)"
            DiagnosticsLog.shared.record("Mesh viewer: \(sendError ?? "")", category: .error)
            return
        }
        guard let token = ScanHistoryStore.shared.all().first(where: { $0.sessionId == sessionId })?.accessToken, !token.isEmpty else {
            sendError = "The access token of this scan is not on this phone, so the 3D model cannot be sent."
            DiagnosticsLog.shared.record("Mesh viewer: \(sendError ?? "")", category: .error)
            return
        }
        let parts = zip(built.parts, output.parts).map { LidarModelGlb.Part(output: $0.1, transform: $0.0.transform) }
        let imageBox = SendImages(output.images)
        let sources = output.photoSources
        let ceilingColour = output.ceilingColour
        let capture = captureURL.lastPathComponent
        let pose = frameIndex == nil && !walking ? built.cameraNode.simdTransform : (orbitPose ?? built.cameraNode.simdTransform)
        let startView = LidarModelGlb.startView(cameraTransform: pose, lookingToward: SIMD3<Float>(Float(built.center.x), Float(built.center.y), Float(built.center.z)))
        let loadedBoxes = DepthMeshFusion.loadBoxes(captureURL: captureURL)
        if loadedBoxes.unreadable {
            DiagnosticsLog.shared.record("Web 3D model: the RoomPlan boxes of this capture could not be read, so it has no room labels", category: .error)
        }
        let rooms = LidarModelGlb.roomMarks(from: loadedBoxes.boxes)
        let testLabel = MeshTestRender.label(build: MeshTestRender.appBuild(), holeFix: output.holeFix)
        let testStats = MeshTestRender.stats(built: built, output: output).merging(MeshTestRender.phoneStats(stages: photoStages, frames: frames.count)) { first, _ in first }
        if CaptureActivity.isRunning {
            sendError = HeavyBuildGuard.captureRunning(step: "Send to web tour")
            DiagnosticsLog.shared.record("Web 3D model not sent: a capture is running", category: .state)
            return
        }
        let start: @MainActor () -> Void = {
            guard let lockId = HeavyBuildLock.shared.tryAcquire(Self.sendName) else {
                sendError = "Wait until \(HeavyBuildLock.shared.holder?.name ?? "the other 3D build") is done, then tap Send again."
                DiagnosticsLog.shared.record("Mesh viewer: \(sendError ?? "")", category: .error)
                return
            }
            sending = true
            sendingTest = asTest
            sendProgress = 0
            CrashWatch.shared.beginStep("Send to web tour")
            Task { @MainActor in
                defer {
                    sending = false
                    sendingTest = false
                    HeavyBuildLock.shared.release(lockId)
                    CrashWatch.shared.endStep("Send to web tour")
                }
                let held = imageBox.images
                let encoded = await Task.detached(priority: .userInitiated) {
                    held.isEmpty
                        ? LidarModelGlb.encode(parts: parts, sources: sources, startView: startView, rooms: rooms, ceilingColour: ceilingColour, removeFragments: true)
                        : LidarModelGlb.encode(parts: parts, images: held, startView: startView, rooms: rooms, ceilingColour: ceilingColour, removeFragments: true)
                }.value
                let model: LidarModelGlb.Encoded
                switch encoded {
                case .success(let value):
                    model = value
                case .failure(let error):
                    sendError = "Could not build the 3D model for the web: \(error.localizedDescription)"
                    DiagnosticsLog.shared.record("Web 3D model not built: \(error.localizedDescription)", category: .error)
                    return
                }
                if asTest {
                    do {
                        let render = try await ScanServiceClient().uploadTestRender(sessionId: sessionId, accessToken: token, renderId: UUID().uuidString.lowercased(), glb: model.data, label: testLabel, stats: testStats, log: MeshTestRender.logText(DiagnosticsLog.shared.entries, since: openedAt), triangles: model.triangles, photos: model.photos, capture: capture) { fraction in
                            sendProgress = fraction
                        }
                        sendNote = Self.testRenderNote(bytes: render.bytes)
                        DiagnosticsLog.shared.record("Test render sent for scan \(sessionId): \(render.renderId), \(render.bytes) bytes, \(model.triangles) triangles", category: .state)
                    } catch is CancellationError {
                        sendError = "Sending the test render was stopped."
                    } catch {
                        sendError = "Could not send the test render: \(error.localizedDescription)"
                        DiagnosticsLog.shared.record("Test render not sent: \(error.localizedDescription)", category: .error)
                    }
                    return
                }
                do {
                    let client = ScanServiceClient()
                    let info = try await client.uploadLidarModel(sessionId: sessionId, accessToken: token, glb: model.data, triangles: model.triangles, photos: model.photos, capture: capture) { fraction in
                        sendProgress = fraction
                    }
                    WebTourModelOwners.set(capture, for: sessionId)
                    sendNote = Self.sentNote(bytes: info.bytes, triangles: model.triangles, photos: model.photos)
                    sentModelURL = client.webTourModelURL(sessionId: sessionId, accessToken: token)
                    DiagnosticsLog.shared.record("Web 3D model sent for scan \(sessionId): \(info.bytes) bytes, \(model.triangles) triangles", category: .state)
                } catch is CancellationError {
                    sendError = "Sending the 3D model was stopped."
                } catch let error as ScanServiceError where error.serverCode == Self.computerModelKeptCode {
                    sendNote = MeshViewerStatus.computerModelKeptNote
                    DiagnosticsLog.shared.record("Web 3D model not sent for scan \(sessionId): the computer walkthrough is kept", category: .state)
                } catch {
                    sendError = "Could not send the 3D model: \(error.localizedDescription)"
                    DiagnosticsLog.shared.record("Web 3D model not sent: \(error.localizedDescription)", category: .error)
                }
            }
        }
        if let block = HeavyBuildGuard.current() {
            guard case .lowMemory = block else {
                refuseSend(block, asTest: asTest)
                return
            }
            releasePhoto()
            freeColors()
            mode = .clay
            if sources.contains(where: { $0 != nil }) {
                imageBox.images = []
            }
            sending = true
            sendNote = Self.freedForSendNote
            DiagnosticsLog.shared.record("Send: the Photo view was closed to free memory (\(block.text))", category: .state)
            Task { @MainActor in
                var polls = 0
                repeat {
                    try? await Task.sleep(nanoseconds: Self.freeMemoryPollNanoseconds)
                    polls += 1
                } while HeavyBuildGuard.current() != nil && polls < Self.freeMemoryPolls
                DiagnosticsLog.shared.record("Send: \(Int(os_proc_available_memory()) / 1_048_576) MB free after closing the Photo view, \(polls) checks", category: .state)
                sending = false
                if let still = HeavyBuildGuard.current() {
                    refuseSend(still, asTest: asTest)
                } else {
                    start()
                }
            }
            return
        }
        start()
    }

    private func refuseSend(_ block: HeavyBuildGuard.Block, asTest: Bool = false) {
        if asTest {
            sendNote = nil
            sendError = HeavyBuildGuard.refusal(block, step: "Send as test render")
            DiagnosticsLog.shared.record("Test render not sent: \(block.text)", category: .error)
            return
        }
        switch block {
        case .lowMemory:
            let started = WebTourAutoPublisher.shared.publish(captureURL: captureURL, planRooms: 0, job: .sendCapture)
            sendNote = started ? Self.sentForComputerNote : Self.alreadySendingNote
            DiagnosticsLog.shared.record("Web 3D model not built on the phone: \(block.text), so the capture is sent for the computer build", category: .state)
        case .hot:
            sendNote = nil
            sendError = HeavyBuildGuard.refusal(block, step: "Send to web tour")
            DiagnosticsLog.shared.record("Web 3D model not sent: \(block.text)", category: .error)
        }
    }

    private func moveCamera() {
        guard let built, let frameIndex, frames.indices.contains(frameIndex) else { return }
        let frame = frames[frameIndex]
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.2
        built.cameraNode.simdTransform = frame.portraitPose
        built.cameraNode.camera?.fieldOfView = frame.verticalFieldOfView
        SCNTransaction.commit()
    }

    private func loadPhoto() async {
        photo = nil
        photoError = nil
        guard showPhoto, let frameIndex, frames.indices.contains(frameIndex) else { return }
        guard let url = frames[frameIndex].imageURL else {
            photoError = "This frame has no photo."
            DiagnosticsLog.shared.record("Mesh viewer: \(photoError ?? "")", category: .error)
            return
        }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<UIImage, Error> in
            do {
                let data = try Data(contentsOf: url)
                guard let cgImage = UIImage(data: data)?.cgImage else {
                    return .failure(PlainError(message: "The photo of this frame could not be decoded."))
                }
                return .success(UIImage(cgImage: cgImage, scale: 1, orientation: .right))
            } catch {
                return .failure(error)
            }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let image):
            photo = image
        case .failure(let error):
            photoError = "Could not open the photo of this frame: \(error.localizedDescription)"
            DiagnosticsLog.shared.record("Mesh viewer: \(photoError ?? "")", category: .error)
        }
    }

    private func fillHolesIfNeeded(_ url: URL) async -> String? {
        let manifest: LidarCaptureManifest
        do {
            manifest = try LidarCaptureLibrary.manifest(at: url)
        } catch {
            DiagnosticsLog.shared.record("Mesh holes not filled, capture.json could not be read: \(error.localizedDescription)", category: .error)
            return "capture.json could not be read"
        }
        guard MeshHoleFill.needsRun(captureURL: url, manifest: manifest) else { return nil }
        guard let lockId = await waitForLock(Self.holeFillName) else { return nil }
        defer { HeavyBuildLock.shared.release(lockId) }
        guard MeshHoleFill.needsRun(captureURL: url, manifest: manifest) else { return nil }
        if let block = HeavyBuildGuard.current() {
            DiagnosticsLog.shared.record("Mesh holes not filled: \(block.text)", category: .error)
            return "\(HeavyBuildGuard.later) Filling the holes was skipped this time. Close and open the mesh again to try."
        }
        fillingHoles = true
        CrashWatch.shared.beginStep("Fill mesh holes")
        defer { CrashWatch.shared.endStep("Fill mesh holes") }
        fillProgress = 0
        let work = Task.detached(priority: .userInitiated) {
            DepthMeshFusion.run(captureURL: url, folder: MeshHoleFill.folder, voxel: DepthMeshFusion.fillVoxel) { value in
                Task { @MainActor in
                    fillProgress = value
                }
            }
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        fillingHoles = false
        switch result {
        case .success(let report):
            DiagnosticsLog.shared.record("Mesh holes: depth mesh of \(LiDARProofView.count(report.faces)) triangles built in \(Int(report.seconds.rounded())) s from \(report.framesUsed) depth frames", category: .state)
            do {
                try MeshHoleFill.markBuilt(captureURL: url)
            } catch {
                DiagnosticsLog.shared.record("Mesh holes: the fill version could not be saved, so it is built again next time: \(error.localizedDescription)", category: .error)
            }
            return nil
        case .failure(let error):
            if error is CancellationError { return nil }
            DiagnosticsLog.shared.record("Mesh holes not filled: \(error.localizedDescription)", category: .error)
            return error.localizedDescription
        }
    }

    static func holeFillText(faces: Int, error: String?, looseFaces: Int = 0, loosePieces: Int = 0) -> String? {
        var parts: [String] = []
        if let error {
            parts.append("Holes in the mesh were not filled from depth: \(error)")
        } else if faces > 0 {
            parts.append("\(LiDARProofView.count(faces)) triangles filled in from the LiDAR depth where the mesh had holes.")
        }
        if looseFaces > 0 {
            parts.append("\(LiDARProofView.count(looseFaces)) triangles in \(loosePieces == 1 ? "1 loose piece" : "\(LiDARProofView.count(loosePieces)) loose pieces") away from the room left out.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func load() async {
        let url = captureURL
        let fillFailure = await fillHolesIfNeeded(url)
        if Task.isCancelled { return }
        let result = await Task.detached(priority: .userInitiated) {
            MeshSceneBuilder.build(captureURL: url)
        }.value
        switch result {
        case .success(let loaded):
            holeFillNote = Self.holeFillText(faces: loaded.holeFillFaces, error: fillFailure ?? loaded.holeFillError, looseFaces: loaded.looseFacesRemoved, loosePieces: loaded.loosePiecesRemoved)
            if loaded.looseFacesRemoved > 0 {
                DiagnosticsLog.shared.record("Mesh: \(loaded.looseFacesRemoved) triangles in \(loaded.loosePiecesRemoved) loose pieces left out", category: .state)
            }
            if let error = loaded.holeFillError {
                DiagnosticsLog.shared.record("Mesh holes: the depth mesh could not be added: \(error)", category: .error)
            } else if loaded.holeFillFaces > 0 {
                DiagnosticsLog.shared.record("Mesh holes: \(loaded.holeFillFaces) triangles filled in from depth", category: .state)
            }
            MeshSceneBuilder.apply(mode, showCeiling: showCeiling, showFilledFloor: showFilledFloor, parts: loaded.parts)
            hasFilledFloor = loaded.parts.contains { part in
                part.plain.materials.contains { $0.name == String(MeshSceneBuilder.filledFloorClass) }
            }
            built = loaded
        case .failure(let error):
            loadError = "Could not load the mesh: \(error.localizedDescription)"
            DiagnosticsLog.shared.record("Mesh viewer: \(loadError ?? "")", category: .error)
        }
        let frameResult = await Task.detached(priority: .userInitiated) {
            MeshFrameIndex.load(captureURL: url)
        }.value
        isLoading = false
        do {
            poseResets = try LidarCaptureLibrary.manifest(at: url).stats.poseResetEvents ?? []
        } catch {
            DiagnosticsLog.shared.record("Mesh viewer could not read capture.json for position resets: \(error.localizedDescription)", category: .error)
        }
        switch frameResult {
        case .success(let loaded):
            frames = loaded.frames.filter { $0.imageURL != nil }
            walkOrder = CaptureWalkFrames.indices(blurPx: frames.map { $0.blurPx })
            skippedFrames = loaded.skipped + loaded.frames.count - frames.count
            if skippedFrames > 0 {
                DiagnosticsLog.shared.record("Mesh viewer: \(skippedFrames) of \(loaded.skipped + loaded.frames.count) capture frames could not be read or have no photo", category: .state)
            }
        case .failure(let error):
            frameError = "Could not read the capture frames: \(error.localizedDescription)"
            DiagnosticsLog.shared.record("Mesh viewer: \(frameError ?? "")", category: .error)
        }
    }
}

struct MeshFrame {
    let index: Int
    let cameraTransform: simd_float4x4
    let verticalFieldOfView: CGFloat
    let imageURL: URL?
    let imageWidth: Int
    let imageHeight: Int
    let fx: Float
    let fy: Float
    let cx: Float
    let cy: Float
    let depthURL: URL?
    let confidenceURL: URL?
    let depthWidth: Int
    let depthHeight: Int
    var motionDegPerS: Float = 0
    var linearMPerS: Float = 0
    var blurPx: Float? = nil
    var timestamp: Double? = nil

    var portraitPose: simd_float4x4 {
        cameraTransform * simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1)))
    }
}

enum MeshFrameIndex {
    static let framesFolder = "frames"

    struct Loaded {
        let frames: [MeshFrame]
        let skipped: Int
    }

    private struct Meta: Decodable {
        let index: Int
        let image: String?
        let imageWidth: Int
        let imageHeight: Int
        let cameraTransform: [Float]
        let intrinsics: [Float]
        let depth: String?
        let confidence: String?
        let depthWidth: Int?
        let depthHeight: Int?
        let motionDegPerS: Float?
        let linearMPerS: Float?
        let blurPx: Float?
        let exposureS: Double?
        let timestamp: Double?

        enum CodingKeys: String, CodingKey {
            case index
            case image
            case imageWidth = "image_width"
            case imageHeight = "image_height"
            case cameraTransform = "camera_transform"
            case intrinsics = "intrinsics_fx_fy_cx_cy"
            case depth
            case confidence
            case depthWidth = "depth_width"
            case depthHeight = "depth_height"
            case motionDegPerS = "motion_deg_per_s"
            case linearMPerS = "motion_m_per_s"
            case blurPx = "blur_px_estimate"
            case exposureS = "exposure_s"
            case timestamp
        }
    }

    static func load(captureURL: URL, folder folderName: String = MeshFrameIndex.framesFolder) -> Result<Loaded, Error> {
        let folder = captureURL.appendingPathComponent(folderName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else {
            return .success(Loaded(frames: [], skipped: 0))
        }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }
            var frames: [MeshFrame] = []
            var skipped = 0
            let decoder = JSONDecoder()
            for name in names {
                do {
                    let data = try Data(contentsOf: folder.appendingPathComponent(name))
                    let meta = try decoder.decode(Meta.self, from: data)
                    guard let frame = frame(from: meta, folder: folder) else {
                        skipped += 1
                        continue
                    }
                    frames.append(frame)
                } catch {
                    skipped += 1
                }
            }
            frames.sort { $0.index < $1.index }
            return .success(Loaded(frames: frames, skipped: skipped))
        } catch {
            return .failure(error)
        }
    }

    private static func frame(from meta: Meta, folder: URL) -> MeshFrame? {
        guard meta.cameraTransform.count == 16,
              meta.cameraTransform.allSatisfy({ $0.isFinite }),
              meta.intrinsics.count == 4,
              meta.intrinsics.allSatisfy({ $0.isFinite }),
              meta.intrinsics[0] > 0,
              meta.intrinsics[1] > 0,
              meta.imageWidth > 0,
              meta.imageHeight > 0 else { return nil }
        let values = meta.cameraTransform
        let transform = simd_float4x4(
            SIMD4<Float>(values[0], values[1], values[2], values[3]),
            SIMD4<Float>(values[4], values[5], values[6], values[7]),
            SIMD4<Float>(values[8], values[9], values[10], values[11]),
            SIMD4<Float>(values[12], values[13], values[14], values[15])
        )
        let halfWidth = Float(meta.imageWidth) / 2
        let fov = 2 * atan(halfWidth / meta.intrinsics[0]) * 180 / Float.pi
        return MeshFrame(
            index: meta.index,
            cameraTransform: transform,
            verticalFieldOfView: CGFloat(fov),
            imageURL: meta.image.flatMap { $0.isEmpty ? nil : folder.appendingPathComponent($0) },
            imageWidth: meta.imageWidth,
            imageHeight: meta.imageHeight,
            fx: meta.intrinsics[0],
            fy: meta.intrinsics[1],
            cx: meta.intrinsics[2],
            cy: meta.intrinsics[3],
            depthURL: meta.depth.map { folder.appendingPathComponent($0) },
            confidenceURL: meta.confidence.map { folder.appendingPathComponent($0) },
            depthWidth: meta.depthWidth ?? 0,
            depthHeight: meta.depthHeight ?? 0,
            motionDegPerS: meta.motionDegPerS ?? 0,
            linearMPerS: meta.linearMPerS.flatMap { $0.isFinite ? $0 : nil } ?? 0,
            blurPx: (meta.exposureS ?? 0) > 0 ? meta.blurPx.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } : nil,
            timestamp: meta.timestamp.flatMap { $0.isFinite ? $0 : nil }
        )
    }
}

struct MeshSceneView: UIViewRepresentable {
    let scene: SCNScene
    let cameraNode: SCNNode
    let boundsMin: SIMD3<Float>
    let boundsMax: SIMD3<Float>
    let background: UIColor
    let interactive: Bool
    var camera: DollhouseCamera? = nil
    var wallHider: FacingWallHider? = nil
    var walk: MeshWalkController? = nil

    final class MeshSCNView: SCNView {
        var onBoundsChange: (() -> Void)?
        private var lastReportedSize: CGSize = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.height > 0, bounds.size != lastReportedSize else { return }
            lastReportedSize = bounds.size
            onBoundsChange?()
        }
    }

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        let camera: DollhouseCamera
        var lastSize: CGSize = .zero
        var walkSize: CGSize = .zero
        var wallHider: FacingWallHider?
        weak var walk: MeshWalkController?

        init(camera: DollhouseCamera?) {
            self.camera = camera ?? DollhouseCamera()
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let wallHider, let point = renderer.pointOfView else { return }
            wallHider.update(camera: point.presentation.simdWorldPosition)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(camera: camera)
    }

    func makeUIView(context: Context) -> MeshSCNView {
        let view = MeshSCNView()
        view.scene = scene
        view.pointOfView = cameraNode
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = true
        let heat = ProcessInfo.processInfo.thermalState
        view.antialiasingMode = MeshViewHeat.antialiasing(heat)
        view.preferredFramesPerSecond = MeshViewHeat.fps(heat)
        view.backgroundColor = background
        context.coordinator.wallHider = wallHider
        view.delegate = context.coordinator
        var framing = DollhouseScene(meshes: [], boundsMin: boundsMin, boundsMax: boundsMax, roomCount: 1, floorSections: [], usedEstimatedHeight: false)
        framing.defaultYaw = MeshSceneBuilder.orbitYaw
        context.coordinator.camera.followsNodePose = true
        context.coordinator.camera.attach(to: view, cameraNode: cameraNode, framing: framing)
        context.coordinator.camera.setGesturesEnabled(interactive, on: view)
        walk?.attach(to: view, cameraNode: cameraNode)
        context.coordinator.walk = walk
        let coordinator = context.coordinator
        view.onBoundsChange = { [weak coordinator] in
            coordinator?.walk?.viewportChanged()
        }
        return view
    }

    func updateUIView(_ view: MeshSCNView, context: Context) {
        view.backgroundColor = background
        let heat = ProcessInfo.processInfo.thermalState
        if view.preferredFramesPerSecond != MeshViewHeat.fps(heat) {
            view.preferredFramesPerSecond = MeshViewHeat.fps(heat)
            view.antialiasingMode = MeshViewHeat.antialiasing(heat)
        }
        if context.coordinator.wallHider !== wallHider {
            context.coordinator.wallHider = wallHider
        }
        if view.pointOfView !== cameraNode {
            view.pointOfView = cameraNode
        }
        context.coordinator.camera.setGesturesEnabled(interactive, on: view)
        walk?.attach(to: view, cameraNode: cameraNode)
        context.coordinator.walk = walk
        let size = view.bounds.size
        if let walk, size != context.coordinator.walkSize {
            context.coordinator.walkSize = size
            walk.viewportChanged()
        }
        if interactive, size != context.coordinator.lastSize {
            context.coordinator.lastSize = size
            context.coordinator.camera.viewportChanged(size)
        }
    }
}

enum MeshSceneBuilder {
    static let classColors: [UInt8: UIColor] = [
        0: UIColor(white: 0.7, alpha: 1),
        1: UIColor(red: 0.62, green: 0.74, blue: 0.86, alpha: 1),
        2: UIColor(red: 0.72, green: 0.56, blue: 0.40, alpha: 1),
        3: UIColor(white: 0.95, alpha: 1),
        4: UIColor(red: 0.95, green: 0.62, blue: 0.25, alpha: 1),
        5: UIColor(red: 0.62, green: 0.45, blue: 0.85, alpha: 1),
        6: UIColor(red: 0.35, green: 0.85, blue: 0.95, alpha: 1),
        7: UIColor(red: 0.40, green: 0.80, blue: 0.45, alpha: 1),
        8: UIColor(red: 0.85, green: 0.45, blue: 0.55, alpha: 1),
        9: UIColor(red: 1.0, green: 0.82, blue: 0.55, alpha: 1)
    ]

    static let ceilingClass: UInt8 = 3
    static let filledFloorClass: UInt8 = 9
    static let orbitFieldOfView: CGFloat = 50
    static let orbitYaw: Float = .pi / 2

    final class MeshPart {
        let node: SCNNode
        let plain: SCNGeometry
        let vertices: Data
        let vertexCount: Int
        let faces: Data
        let faceCount: Int
        let classes: Data?
        let transform: simd_float4x4
        var textured: SCNGeometry?
        var photo: SCNGeometry?
        var ceilingNode: SCNNode?

        init(node: SCNNode, plain: SCNGeometry, vertices: Data, vertexCount: Int, faces: Data, faceCount: Int, classes: Data?, transform: simd_float4x4) {
            self.node = node
            self.plain = plain
            self.vertices = vertices
            self.vertexCount = vertexCount
            self.faces = faces
            self.faceCount = faceCount
            self.classes = classes
            self.transform = transform
        }
    }

    struct Built {
        let scene: SCNScene
        let triangles: Int
        let cameraNode: SCNNode
        let center: SCNVector3
        let boundsMin: SIMD3<Float>
        let boundsMax: SIMD3<Float>
        let parts: [MeshPart]
        var holeFillFaces = 0
        var holeFillError: String?
        var looseFacesRemoved = 0
        var loosePiecesRemoved = 0
        var cleanup = MeshCleanup.Removed()
        var planeFillFaces = 0
        var edgePoints = 0
        var flatPoints = 0
        var cleanupSeconds: Double = 0
        var planeSeconds: Double = 0
        var layoutTrusted = true
    }

    struct AnchorEntry: Decodable {
        let fileStem: String
        let transform: [Float]
        let vertexCount: Int
        let faceCount: Int
        let normalsFormat: String?
        let classesFormat: String?

        enum CodingKeys: String, CodingKey {
            case fileStem = "file_stem"
            case transform
            case vertexCount = "vertex_count"
            case faceCount = "face_count"
            case normalsFormat = "normals_format"
            case classesFormat = "classes_format"
        }
    }

    struct AnchorIndex: Decodable {
        let anchors: [AnchorEntry]
        var source: String?
    }

    static func build(captureURL: URL) -> Result<Built, Error> {
        let fusedReport = MeshHoleFill.primaryReport(captureURL: captureURL)
        let meshURL = captureURL.appendingPathComponent(fusedReport == nil ? "mesh" : MeshHoleFill.folder, isDirectory: true)
        do {
            let index = try JSONDecoder().decode(AnchorIndex.self, from: Data(contentsOf: meshURL.appendingPathComponent("anchors.json")))
            var raw: [MeshRawPart] = []
            for entry in index.anchors {
                guard entry.transform.count == 16, entry.vertexCount > 0, entry.faceCount > 0 else { continue }
                let vertices = try Data(contentsOf: meshURL.appendingPathComponent("\(entry.fileStem).vertices"))
                let faces = try Data(contentsOf: meshURL.appendingPathComponent("\(entry.fileStem).faces"))
                guard vertices.count == entry.vertexCount * 12, faces.count == entry.faceCount * 12 else { continue }
                var normals: Data?
                if entry.normalsFormat != nil {
                    let loaded = try Data(contentsOf: meshURL.appendingPathComponent("\(entry.fileStem).normals"))
                    if loaded.count == vertices.count { normals = loaded }
                }
                var classes: Data?
                if entry.classesFormat != nil {
                    let loaded = try Data(contentsOf: meshURL.appendingPathComponent("\(entry.fileStem).classes"))
                    if loaded.count == entry.faceCount { classes = loaded }
                }
                raw.append(MeshRawPart(vertices: vertices, vertexCount: entry.vertexCount, normals: normals, faces: faces, faceCount: entry.faceCount, classes: classes, transform: matrix(entry.transform)))
            }
            var holeFillFaces = 0
            var holeFillError: String?
            if fusedReport == nil, index.source != DepthMeshFusion.identifier, !raw.isEmpty {
                do {
                    let existing = raw.map { (vertices: $0.vertices, vertexCount: $0.vertexCount, faces: $0.faces, faceCount: $0.faceCount, transform: $0.transform) }
                    if let piece = try MeshHoleFill.load(captureURL: captureURL, existing: existing) {
                        raw.append(MeshRawPart(
                            vertices: piece.vertices.withUnsafeBufferPointer { Data(buffer: $0) },
                            vertexCount: piece.vertexCount,
                            normals: piece.normals.count == piece.vertices.count ? piece.normals.withUnsafeBufferPointer { Data(buffer: $0) } : nil,
                            faces: piece.faces.withUnsafeBufferPointer { Data(buffer: $0) },
                            faceCount: piece.faceCount,
                            classes: Data(piece.classes),
                            transform: matrix_identity_float4x4
                        ))
                        holeFillFaces = piece.faceCount
                    }
                } catch {
                    holeFillError = error.localizedDescription
                }
            }
            let fillIndex = holeFillFaces > 0 ? raw.count - 1 : nil
            var planeFillFaces = 0
            let scanned = index.source != DepthMeshFusion.identifier || fusedReport != nil
            if let fusedReport {
                DiagnosticsLog.shared.record("Photo model: the depth mesh of \(fusedReport.faces) triangles at \(Int((fusedReport.voxelM * 100).rounded())) cm from \(fusedReport.depthOnlyFramesUsed + fusedReport.framesUsed) depth frames is used instead of the scanned mesh, so thin things and object edges follow the LiDAR depth", category: .state)
            }
            let originalBoxes = DepthMeshFusion.loadOriginalBoxes(captureURL: captureURL).boxes
            var alignment = (boxes: originalBoxes, report: RoomBoxAlignment.Report())
            if !originalBoxes.isEmpty {
                var surface = RoomBoxAlignment.Surface()
                for part in raw {
                    let world = MeshCleanup.worldPoints(part)
                    let partFaces = MeshHoleFill.uint32s(part.faces)
                    for face in 0..<(partFaces.count / 3) {
                        let a = Int(partFaces[face * 3])
                        let b = Int(partFaces[face * 3 + 1])
                        let c = Int(partFaces[face * 3 + 2])
                        guard a < world.count, b < world.count, c < world.count else { continue }
                        surface.add(world[a], world[b], world[c])
                    }
                }
                alignment = RoomBoxAlignment.align(originalBoxes, surface: surface)
                if let error = RoomBoxAlignment.store(alignment.report.aligned ? alignment.boxes : nil, captureURL: captureURL) {
                    DiagnosticsLog.shared.record("Room layout: the lined-up RoomPlan layout could not be saved, so the wall hiding and room labels use the original one: \(error.localizedDescription)", category: .error)
                }
                if alignment.report.aligned {
                    DiagnosticsLog.shared.record("Room layout: the RoomPlan layout was \(String(format: "%.2f", alignment.report.misfitBefore ?? 0)) m off the mesh, so it was turned \(String(format: "%.0f", alignment.report.turnedDegrees))° and moved to fit (now \(String(format: "%.2f", alignment.report.misfitAfter ?? 0)) m)", category: .state)
                } else if let before = alignment.report.misfitBefore, before >= RoomBoxAlignment.startMisfit {
                    DiagnosticsLog.shared.record("Room layout: the RoomPlan layout is \(String(format: "%.2f", before)) m off the mesh and could not be lined up, so the clean-up and wall fill do not use it", category: .state)
                }
            }
            let layoutTrusted = RoomBoxAlignment.trusted(alignment.report)
            let roomBoxes = scanned && layoutTrusted ? alignment.boxes : []
            let roofFloors = MeshRoofSlope.floorLevels(raw)
            let centroids = raw.map(MeshLoosePieces.worldCentroids)
            let loose = MeshLoosePieces.keptFaces(centroids: centroids)
            var cleaned = loose.kept
            if fusedReport != nil, roomBoxes.contains(where: { $0.kind == "floor" }) {
                for position in raw.indices where position < cleaned.count {
                    guard let classes = raw[position].classes.map({ [UInt8]($0) }) else { continue }
                    cleaned[position] = cleaned[position].filter { $0 >= classes.count || classes[$0] != DepthMeshFusion.filledFloorClass }
                }
            }
            var cleanupRemoved = MeshCleanup.Removed()
            var edgePointsTotal = 0
            var flatPointsTotal = 0
            var cleanupSeconds: Double = 0
            var planeSeconds: Double = 0
            if scanned {
                let started = Date()
                let room = MeshCleanup.Room(boxes: roomBoxes)
                var removed = MeshCleanup.Removed()
                var edgePoints = 0
                for position in raw.indices where position != fillIndex && position < cleaned.count {
                    let before = cleaned[position]
                    let result = MeshCleanup.keep(raw[position], kept: before, room: room, fused: fusedReport != nil)
                    cleaned[position] = result.kept
                    removed.belowFloor += result.removed.belowFloor
                    removed.outwardWall += result.removed.outwardWall
                    removed.fragments += result.removed.fragments
                    removed.spurs += result.removed.spurs
                    removed.outsideRoom += result.removed.outsideRoom
                    removed.bridged += result.removed.bridged
                    guard result.removed.total > 0 else { continue }
                    let faces = MeshHoleFill.uint32s(raw[position].faces)
                    let world = MeshCleanup.worldPoints(raw[position])
                    let cut = MeshCleanup.cutVertices(faces: faces, before: before, after: result.kept, vertexCount: world.count)
                    let smoothed = MeshCleanup.smoothEdges(world: world, faces: faces, kept: result.kept, movable: cut)
                    if smoothed.moved > 0 {
                        raw[position] = MeshCleanup.withWorldPoints(raw[position], smoothed.world)
                        edgePoints += smoothed.moved
                    }
                }
                let flat = MeshCleanup.snapFlat(raw, kept: cleaned, boxes: roomBoxes, room: room)
                raw = flat.parts
                let walls = MeshCleanup.snapWalls(raw, kept: cleaned, boxes: roomBoxes)
                raw = walls.parts
                cleanupRemoved = removed
                edgePointsTotal = edgePoints
                flatPointsTotal = flat.snapped
                cleanupSeconds = Date().timeIntervalSince(started)
                DiagnosticsLog.shared.record("Mesh cleanup: \(removed.belowFloor) triangles below the floor, \(removed.outwardWall) wall triangles facing out of the room, \(removed.fragments) in pieces under \(fusedReport == nil ? MeshCleanup.pieceMinArea : MeshCleanup.fusedPieceMinArea) m², \(removed.spurs) in thin spurs, \(removed.bridged) in small pieces hanging on a thin strip and \(removed.outsideRoom) outside the room walls left out, \(edgePoints) edge points smoothed, \(flat.snapped) points on \(flat.planes) floors and table tops made flat, \(walls.snapped) points on \(walls.planes) walls made flat, took \(String(format: "%.2f", Date().timeIntervalSince(started))) s", category: .state)
            }
            if scanned, !raw.isEmpty {
                let started = Date()
                var points: [SIMD3<Float>] = []
                for (position, part) in raw.enumerated() {
                    let floats = MeshHoleFill.floats(part.vertices)
                    let faces = MeshHoleFill.uint32s(part.faces)
                    let count = min(part.vertexCount, floats.count / 3)
                    var world: [SIMD3<Float>] = []
                    world.reserveCapacity(count)
                    for vertex in 0..<count {
                        let moved = part.transform * SIMD4<Float>(floats[vertex * 3], floats[vertex * 3 + 1], floats[vertex * 3 + 2], 1)
                        world.append(SIMD3<Float>(moved.x, moved.y, moved.z))
                    }
                    var used = [Bool](repeating: false, count: count)
                    for face in (position < cleaned.count ? cleaned[position] : []) {
                        for corner in 0..<3 where face * 3 + corner < faces.count {
                            let vertex = Int(faces[face * 3 + corner])
                            if vertex < count { used[vertex] = true }
                        }
                    }
                    for vertex in 0..<count where used[vertex] {
                        points.append(world[vertex])
                    }
                }
                let seenViews = roomBoxes.contains { $0.kind == "floor" } ? MeshSeenPast.views(captureURL: captureURL) : []
                let planes = MeshPlaneFill.fill(points: points, boxes: roomBoxes, backing: true, seenPast: seenViews.isEmpty ? nil : { MeshSeenPast.counts($0, views: seenViews) })
                if let piece = planes.piece {
                    raw.append(MeshRawPart(
                        vertices: piece.vertices.withUnsafeBufferPointer { Data(buffer: $0) },
                        vertexCount: piece.vertexCount,
                        normals: piece.normals.count == piece.vertices.count ? piece.normals.withUnsafeBufferPointer { Data(buffer: $0) } : nil,
                        faces: piece.faces.withUnsafeBufferPointer { Data(buffer: $0) },
                        faceCount: piece.faceCount,
                        classes: Data(piece.classes),
                        transform: matrix_identity_float4x4
                    ))
                    cleaned.append(Array(0..<piece.faceCount))
                    planeFillFaces = piece.faceCount
                }
                planeSeconds = Date().timeIntervalSince(started)
                DiagnosticsLog.shared.record("Mesh planes: backing \(planes.floorCells) floor cells and \(planes.wallCells) wall cells on \(planes.walls) walls, \(planes.wallCellsBehindFurniture) wall cells behind furniture, \(planes.wallTopNotchCells) notch cells at wall tops, \(planes.doorCellsSeenSolid) door cells seen solid, \(seenViews.count) depth frames checked, \(planeFillFaces) triangles, took \(String(format: "%.2f", Date().timeIntervalSince(started))) s", category: .state)
            }
            let scene = SCNScene()
            var triangles = 0
            var parts: [MeshPart] = []
            var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            var boxes: [WeightedBox] = []
            var looseFaces = 0
            for (position, (whole, kept)) in zip(raw, cleaned).enumerated() {
                looseFaces += whole.faceCount - (position < loose.kept.count ? loose.kept[position].count : kept.count)
                if position == fillIndex { holeFillFaces = kept.count }
                guard !kept.isEmpty else { continue }
                var part = MeshLoosePieces.compact(whole, kept: kept)
                if let roofFloors {
                    part = MeshRoofSlope.reclassified(part, floors: roofFloors).part
                }
                var sources = [SCNGeometrySource(data: part.vertices, semantic: .vertex, vectorCount: part.vertexCount, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)]
                if let normals = part.normals, normals.count == part.vertices.count {
                    sources.append(SCNGeometrySource(data: normals, semantic: .normal, vectorCount: part.vertexCount, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
                }
                let (elements, materials) = elementsByClass(faces: part.faces, faceCount: part.faceCount, classes: part.classes)
                let geometry = SCNGeometry(sources: sources, elements: elements)
                geometry.materials = materials
                let node = SCNNode(geometry: geometry)
                node.simdTransform = part.transform
                scene.rootNode.addChildNode(node)
                parts.append(MeshPart(node: node, plain: geometry, vertices: part.vertices, vertexCount: part.vertexCount, faces: part.faces, faceCount: part.faceCount, classes: part.classes, transform: part.transform))
                triangles += part.faceCount
                let (boxMin, boxMax) = node.boundingBox
                var boxLower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
                var boxUpper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
                for corner in corners(SIMD3<Float>(boxMin), SIMD3<Float>(boxMax)) {
                    let world = part.transform * SIMD4<Float>(corner, 1)
                    let point = SIMD3<Float>(world.x, world.y, world.z)
                    boxLower = simd_min(boxLower, point)
                    boxUpper = simd_max(boxUpper, point)
                }
                lower = simd_min(lower, boxLower)
                upper = simd_max(upper, boxUpper)
                boxes.append(WeightedBox(lower: boxLower, upper: boxUpper, weight: part.faceCount))
            }
            guard triangles > 0 else {
                return .failure(PlainError(message: "The capture has no mesh triangles."))
            }
            let fullSize = max(simd_length(upper - lower), 1)
            (lower, upper) = trimmedBounds(boxes) ?? (lower, upper)
            let center = (lower + upper) / 2
            let size = max(simd_length(upper - lower), 1)
            let camera = SCNCamera()
            camera.fieldOfView = orbitFieldOfView
            camera.zNear = 0.02
            camera.zFar = Double(max(size, fullSize) * 10)
            let cameraNode = SCNNode()
            cameraNode.camera = camera
            cameraNode.simdPosition = center + SIMD3<Float>(0, size * 0.8, size * 0.7)
            cameraNode.simdLook(at: center, up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
            scene.rootNode.addChildNode(cameraNode)
            return .success(Built(scene: scene, triangles: triangles, cameraNode: cameraNode, center: SCNVector3(center), boundsMin: lower, boundsMax: upper, parts: parts, holeFillFaces: holeFillFaces, holeFillError: holeFillError, looseFacesRemoved: looseFaces, loosePiecesRemoved: loose.removedPieces, cleanup: cleanupRemoved, planeFillFaces: planeFillFaces, edgePoints: edgePointsTotal, flatPoints: flatPointsTotal, cleanupSeconds: cleanupSeconds, planeSeconds: planeSeconds, layoutTrusted: layoutTrusted))
        } catch {
            return .failure(error)
        }
    }

    static func apply(_ mode: MeshViewer.Mode, showCeiling: Bool, showFilledFloor: Bool, parts: [MeshPart]) {
        for part in parts {
            let geometry: SCNGeometry
            switch mode {
            case .texture: geometry = part.textured ?? part.plain
            case .photo: geometry = part.photo ?? part.plain
            default: geometry = part.plain
            }
            if part.node.geometry !== geometry {
                part.node.geometry = geometry
            }
            let ceilingHidden = !(showCeiling && mode == .photo)
            if let ceilingNode = part.ceilingNode, ceilingNode.isHidden != ceilingHidden {
                ceilingNode.isHidden = ceilingHidden
            }
            let colored = mode == .texture && part.textured != nil
            for material in part.plain.materials {
                let classId = UInt8(material.name ?? "") ?? 0
                let hidden = (!showCeiling && classId == ceilingClass && mode != .wireframe) || (!showFilledFloor && classId == filledFloorClass)
                material.colorBufferWriteMask = hidden ? [] : .all
                material.writesToDepthBuffer = !hidden
                material.lightingModel = colored ? .constant : .lambert
                switch mode {
                case .clay:
                    material.fillMode = .fill
                    material.diffuse.contents = UIColor(white: 0.82, alpha: 1)
                case .wireframe:
                    material.fillMode = .lines
                    material.diffuse.contents = UIColor(red: 0.45, green: 0.45, blue: 1, alpha: 1)
                case .classes:
                    material.fillMode = .fill
                    material.diffuse.contents = classColors[classId] ?? UIColor.gray
                case .texture:
                    material.fillMode = .fill
                    material.diffuse.contents = colored ? UIColor.white : UIColor(white: 0.82, alpha: 1)
                case .photo:
                    material.fillMode = .fill
                    material.diffuse.contents = UIColor(white: 0.82, alpha: 1)
                }
            }
            for material in (part.photo?.materials ?? []) + part.node.childNodes.flatMap({ $0.geometry?.materials ?? [] }) {
                let classId = UInt8(material.name ?? "") ?? 0
                let hidden = (!showCeiling && classId == ceilingClass) || (!showFilledFloor && classId == filledFloorClass)
                material.colorBufferWriteMask = hidden ? [] : .all
                material.writesToDepthBuffer = !hidden
            }
        }
    }

    struct PhotoGeometry {
        let main: SCNGeometry
        let walls: [(slabs: [Int], geometry: SCNGeometry)]
        let ceiling: SCNGeometry?
    }

    static func photoGeometry(_ output: MeshPhotoTexturer.PartOutput, transform: simd_float4x4 = matrix_identity_float4x4, slabs: [FacingWallHide.Slab] = [], ceiling: CeilingLine.Levels? = nil, material: (MeshPhotoTexturer.Group) -> SCNMaterial) -> PhotoGeometry {
        let vertex = SCNGeometrySource(data: output.positions, semantic: .vertex, vectorCount: output.vertexCount, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let uv = SCNGeometrySource(data: output.uvs, semantic: .texcoord, vectorCount: output.vertexCount, usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8)
        var sources = [vertex, uv]
        if output.colors.count == output.vertexCount * 12 {
            sources.append(SCNGeometrySource(data: output.colors, semantic: .color, vectorCount: output.vertexCount, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
        }
        let groups = output.groups.filter { $0.count >= 3 }
        let materials = groups.map(material)
        let split: FacingWallHide.Split
        if slabs.isEmpty && ceiling == nil {
            split = FacingWallHide.Split(main: groups.map { group in (group.start..<(group.start + group.count)).map { UInt32($0) } }, slabs: [:])
        } else {
            var positions = [Float](repeating: 0, count: output.positions.count / 4)
            _ = positions.withUnsafeMutableBytes { output.positions.copyBytes(to: $0) }
            split = FacingWallHide.split(positions: positions, groups: groups, vertexCount: output.vertexCount, transform: transform, slabs: slabs, ceiling: ceiling)
        }
        let main = FacingWallHide.geometry(sources: sources, lists: split.main, materials: materials) ?? {
            let empty = SCNGeometry(sources: sources, elements: [])
            empty.materials = []
            return empty
        }()
        let walls = split.slabs.keys.sorted { $0.lexicographicallyPrecedes($1) }.compactMap { key -> (slabs: [Int], geometry: SCNGeometry)? in
            guard let lists = split.slabs[key], let geometry = FacingWallHide.geometry(sources: sources, lists: lists, materials: materials) else { return nil }
            return (key, geometry)
        }
        let ceilingGeometry = FacingWallHide.geometry(sources: sources, lists: split.ceiling, materials: materials)
        return PhotoGeometry(main: main, walls: walls, ceiling: ceilingGeometry)
    }

    static func photoMaterial(classId: UInt8, image: CGImage?, whiteBase: Bool = false) -> SCNMaterial {
        let material = SCNMaterial()
        material.name = String(classId)
        material.isDoubleSided = false
        material.cullMode = .back
        material.lightingModel = .constant
        material.diffuse.contents = image.map { UIImage(cgImage: $0) } ?? UIColor(white: whiteBase ? 1 : 0.6, alpha: 1)
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        return material
    }

    static func texturedGeometry(plain: SCNGeometry, colors: Data, vertexCount: Int) -> SCNGeometry {
        let colorSource = SCNGeometrySource(data: colors, semantic: .color, vectorCount: vertexCount, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let geometry = SCNGeometry(sources: plain.sources + [colorSource], elements: plain.elements)
        geometry.materials = plain.materials
        return geometry
    }

    private static func elementsByClass(faces: Data, faceCount: Int, classes: Data?) -> ([SCNGeometryElement], [SCNMaterial]) {
        guard let classes else {
            return ([SCNGeometryElement(data: faces, primitiveType: .triangles, primitiveCount: faceCount, bytesPerIndex: 4)], [material(classId: 0)])
        }
        var buckets: [UInt8: Data] = [:]
        faces.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for face in 0..<faceCount {
                let classId = classes[classes.startIndex + face]
                let slice = UnsafeRawBufferPointer(rebasing: raw[(face * 12)..<(face * 12 + 12)])
                buckets[classId, default: Data()].append(contentsOf: slice)
            }
        }
        let ordered = buckets.keys.sorted()
        let elements = ordered.map { key -> SCNGeometryElement in
            let data = buckets[key] ?? Data()
            return SCNGeometryElement(data: data, primitiveType: .triangles, primitiveCount: data.count / 12, bytesPerIndex: 4)
        }
        return (elements, ordered.map(material(classId:)))
    }

    private static func material(classId: UInt8) -> SCNMaterial {
        let material = SCNMaterial()
        material.name = String(classId)
        material.isDoubleSided = true
        material.lightingModel = .lambert
        return material
    }

    struct WeightedBox {
        let lower: SIMD3<Float>
        let upper: SIMD3<Float>
        let weight: Int
    }

    static let keepShare: Float = 0.9
    static let keepMarginM: Float = 2

    static func trimmedBounds(_ boxes: [WeightedBox]) -> (SIMD3<Float>, SIMD3<Float>)? {
        let usable = boxes.filter { $0.weight > 0 }
        let total = Float(usable.reduce(0) { $0 + $1.weight })
        guard total > 0 else { return nil }
        let centers = usable.map { ($0.lower + $0.upper) / 2 }
        var middle = SIMD3<Float>.zero
        for axis in 0..<3 {
            middle[axis] = weightedValue(zip(centers, usable).map { ($0.0[axis], $0.1.weight) }, share: 0.5, total: total)
        }
        let distances = centers.map { simd_distance($0, middle) }
        let reach = weightedValue(zip(distances, usable).map { ($0.0, $0.1.weight) }, share: keepShare, total: total)
        let limit = max(reach * 2, reach + keepMarginM)
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (box, distance) in zip(usable, distances) where distance <= limit {
            lower = simd_min(lower, box.lower)
            upper = simd_max(upper, box.upper)
        }
        guard (0..<3).allSatisfy({ upper[$0] >= lower[$0] }) else { return nil }
        return (lower, upper)
    }

    private static func weightedValue(_ entries: [(Float, Int)], share: Float, total: Float) -> Float {
        var passed: Float = 0
        let ordered = entries.sorted { $0.0 < $1.0 }
        for (value, weight) in ordered {
            passed += Float(weight)
            if passed >= total * share { return value }
        }
        return ordered.last?.0 ?? 0
    }

    private static func corners(_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> [SIMD3<Float>] {
        [
            SIMD3(low.x, low.y, low.z), SIMD3(high.x, low.y, low.z),
            SIMD3(low.x, high.y, low.z), SIMD3(high.x, high.y, low.z),
            SIMD3(low.x, low.y, high.z), SIMD3(high.x, low.y, high.z),
            SIMD3(low.x, high.y, high.z), SIMD3(high.x, high.y, high.z)
        ]
    }

    private static func matrix(_ values: [Float]) -> simd_float4x4 {
        simd_float4x4(
            SIMD4<Float>(values[0], values[1], values[2], values[3]),
            SIMD4<Float>(values[4], values[5], values[6], values[7]),
            SIMD4<Float>(values[8], values[9], values[10], values[11]),
            SIMD4<Float>(values[12], values[13], values[14], values[15])
        )
    }
}

enum MeshViewerStatus {
    static let computerModelKept = "Web tour keeps the computer's 3D."
    static let computerModelKeptNote = computerModelKept + " This scan's walkthrough was already built on the computer from all its photos, which is sharper than the model built on the phone, so the phone's model was not sent. Nothing needs to be done."

    static func split(_ text: String) -> (title: String?, body: String, later: Bool) {
        for (prefix, later) in [(HeavyBuildGuard.later, true), (computerModelKept, false)] where text.hasPrefix(prefix) {
            let rest = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            let title = prefix.hasSuffix(".") ? String(prefix.dropLast()) : prefix
            return (title, rest.isEmpty ? text : rest, later)
        }
        return (nil, text, false)
    }
}

private final class SendImages {
    var images: [CGImage?]

    init(_ images: [CGImage?]) {
        self.images = images
    }
}
